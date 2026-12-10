-- SAN-204: movement payments can be confirmed before settlement.
alter table public.payments
  add column received_movement_id uuid references public.received_movements on delete restrict,
  add column paid_at timestamptz,
  add column confirmed_at timestamptz,
  add column confirmed_by uuid references public.profiles on delete restrict,
  add column rendered_at timestamptz,
  add column counts_from_date date,
  add column counts_from_date_overridden boolean not null default false,
  add constraint payments_paid_at_date_consistent check (paid_at is null or payment_date = (paid_at at time zone 'America/Argentina/Buenos_Aires')::date),
  add constraint payments_confirmation_pair check ((confirmed_at is null) = (confirmed_by is null));
create unique index payments_movement_sale_live_key on public.payments(received_movement_id,sale_id)
  where received_movement_id is not null and status not in ('annulled','adjusted');
alter table public.payments drop constraint payments_draft_settlement_consistent;
alter table public.payments add constraint payments_draft_settlement_consistent check (
  case when status = 'draft' then settlement_id is null else settlement_id is not null or status = 'annulled' or received_movement_id is not null end
);

create or replace function public.payments_guard_insert() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.replaces_payment_id is not null then
    if current_setting('app.payment_correction',true) is distinct from new.replaces_payment_id::text
      or new.status <> 'confirmed' or not exists (
        select 1 from public.payments p where p.id=new.replaces_payment_id and p.status='adjusted'
          and (p.campaign_id,p.collector_id,p.settlement_id,p.amount,p.payment_date,p.received_movement_id,p.paid_at,p.confirmed_at,p.confirmed_by)
            is not distinct from
              (new.campaign_id,new.collector_id,new.settlement_id,new.amount,new.payment_date,new.received_movement_id,new.paid_at,new.confirmed_at,new.confirmed_by)
      ) then
      raise exception 'replacement payments require an audited correction' using errcode='check_violation';
    end if;
    return new;
  end if;
  perform public.payments_check_settlement(new.settlement_id,new.collector_id);
  if new.status = 'confirmed' and new.settlement_id is null and new.received_movement_id is not null
    and new.confirmed_at is not null and new.confirmed_by is not null
    and current_setting('app.movement_confirm',true) = 'on' then
    return new;
  end if;
  if new.status not in ('draft','pending_in_settlement') then
    raise exception 'a new payment must start draft or pending_in_settlement' using errcode='check_violation';
  end if;
  if (new.status='pending_in_settlement') is distinct from (new.settlement_id is not null) then
    raise exception 'pending payment settlement is inconsistent' using errcode='check_violation';
  end if;
  return new;
end $$;

CREATE OR REPLACE FUNCTION public.payments_guard_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if (new.id, new.campaign_id, new.sale_id, new.collector_id, new.buyer_id, new.amount, new.payment_method,
      new.payment_date, new.created_by, new.created_at) is distinct from
     (old.id, old.campaign_id, old.sale_id, old.collector_id, old.buyer_id, old.amount, old.payment_method,
      old.payment_date, old.created_by, old.created_at) then
    raise exception 'payment amount, method, date and parties are immutable' using errcode = 'restrict_violation';
  end if;
  if (old.received_movement_id is not null and new.received_movement_id is distinct from old.received_movement_id)
    or (old.paid_at is not null and new.paid_at is distinct from old.paid_at)
    or (old.confirmed_at is not null and new.confirmed_at is distinct from old.confirmed_at)
    or (old.confirmed_by is not null and new.confirmed_by is distinct from old.confirmed_by)
    or (old.rendered_at is not null and new.rendered_at is distinct from old.rendered_at) then
    raise exception 'payment movement facts are immutable once set' using errcode = 'restrict_violation';
  end if;
  if (new.counts_from_date,new.counts_from_date_overridden) is distinct from
     (old.counts_from_date,old.counts_from_date_overridden)
     and current_setting('app.eligibility_override',true) is distinct from 'on' then
    raise exception 'eligibility date requires an override' using errcode = 'restrict_violation';
  end if;
  if new.status is distinct from old.status and not (
    (old.status = 'draft' and new.status = 'pending_in_settlement') or
    -- rejecting a collector submission is the only draft -> annulled path (least privilege)
    (old.status = 'draft' and new.status = 'annulled' and old.submitted_by_collector) or
    (old.status = 'pending_in_settlement' and new.status in ('confirmed', 'annulled')) or
    (old.status = 'confirmed' and new.status in ('annulled', 'adjusted'))
  ) then raise exception 'payment status cannot go from % to %', old.status, new.status using errcode = 'check_violation'; end if;
  if new.status in ('draft', 'pending_in_settlement')
     and (new.status = 'pending_in_settlement') is distinct from (new.settlement_id is not null) then
    raise exception 'pending payment settlement is inconsistent' using errcode = 'check_violation';
  end if;
  if old.status <> 'draft' and new.settlement_id is distinct from old.settlement_id
    and not (old.status = 'confirmed' and new.status = 'confirmed' and old.received_movement_id is not null
      and ((old.settlement_id is null and new.settlement_id is not null)
        or (old.settlement_id is not null and new.settlement_id is null and exists
          (select 1 from public.settlements s where s.id = old.settlement_id and s.status = 'open' for share)))) then
    raise exception 'payment settlement is immutable after draft' using errcode = 'restrict_violation';
  end if;
  if new.status = 'annulled' and old.status = 'draft' and new.settlement_id is not null then
    raise exception 'a rejected draft has no settlement' using errcode = 'check_violation';
  end if;
  if new.status = 'pending_in_settlement' or new.settlement_id is distinct from old.settlement_id then
    perform public.payments_check_settlement(new.settlement_id, new.collector_id);
  end if;
  return new;
end; $function$;

create or replace function public.payment_installments_guard_insert() returns trigger
language plpgsql set search_path = '' as $$
declare v_payment public.payments; v_plan uuid; v_amount numeric; v_applied numeric;
begin
  select * into v_payment from public.payments where id=new.payment_id for update;
  if v_payment.status not in ('draft','pending_in_settlement') and not (
    v_payment.status='confirmed' and v_payment.replaces_payment_id is not null
    and current_setting('app.payment_correction',true) is not distinct from v_payment.replaces_payment_id::text
  ) and not (v_payment.status='confirmed' and v_payment.received_movement_id is not null
    and current_setting('app.movement_confirm',true) is not distinct from 'on') then
    raise exception 'payment applications require a draft or pending payment' using errcode='check_violation';
  end if;
  select coalesce(sum(amount_applied),0) into v_applied from public.payment_installments where payment_id=new.payment_id;
  if v_applied+new.amount_applied>v_payment.amount then
    raise exception 'payment applications exceed the payment amount' using errcode='check_violation';
  end if;
  select payment_plan_id,amount into v_plan,v_amount from public.installments where id=new.installment_id for update;
  if v_payment.sale_id is null or v_plan is null or not exists (
    select 1 from public.payment_plans where id=v_plan and sale_id=v_payment.sale_id and status='active'
  ) then raise exception 'installment must belong to the payment sale active plan' using errcode='check_violation'; end if;
  -- Adjusted applications, like annulled applications, are history, not coverage.
  select coalesce(sum(pi.amount_applied),0) into v_applied
    from public.payment_installments pi join public.payments p on p.id=pi.payment_id
    where pi.installment_id=new.installment_id and p.status not in ('annulled','adjusted');
  select v_applied + coalesce(sum(a.amount),0) into v_applied
    from public.movement_allocations a
    where a.installment_id=new.installment_id and a.status='proposed' and a.payment_id is null
      and a.movement_id is distinct from v_payment.received_movement_id;
  if v_applied+new.amount_applied>v_amount then
    raise exception 'payment applications exceed installment amount' using errcode='check_violation';
  end if;
  return new;
end $$;

