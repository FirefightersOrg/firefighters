-- SAN-221 (part 1): guards suggested in the reviews of #226 to #231. None closes a reachable bug today: they are
-- extra defences.
--  1. ingestion_events: source, source_ref, received_at and payload_hash are immutable (the payload itself can still
--     be scrubbed by payer_purge).
--  2. movement_allocations: inserts start suggested or proposed (applied only from an audited correction or the
--     legacy backfill); released rows are frozen; nothing new on a reverted movement; payment_id only on installments.
--  3. payments: received_movement_id, paid_at and confirmed_at/by are born in movement_confirm (or copied by a
--     correction), and go from null to a value only in the legacy backfill. No insert is born overridden.

-- 1.
create function public.ingestion_events_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.id,new.source,new.source_ref,new.received_at,new.payload_hash)
     is distinct from (old.id,old.source,old.source_ref,old.received_at,old.payload_hash) then
    raise exception 'ingestion event facts are immutable' using errcode = '23001';
  end if;
  return new;
end $$;
revoke all on function public.ingestion_events_guard() from public,anon,authenticated,service_role;
create trigger ingestion_events_guard before update on public.ingestion_events
  for each row execute function public.ingestion_events_guard();

-- 2. (latest: 20270147000000)
create or replace function public.movement_allocations_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare m public.received_movements; v_sum numeric; v_campaign uuid;
begin
  -- SAN-221: a new allocation starts suggested or proposed; movement_confirm applies proposals by updating them.
  -- An applied row is born only for a payment of this movement and sale that is a correction's replacement (those
  -- are created only inside an audited correction, see payments_guard_insert) or the one the legacy backfill names.
  if tg_op = 'INSERT' and new.status not in ('suggested','proposed') and not (new.status = 'applied' and exists (
      select 1 from public.payments p where p.id = new.payment_id and p.status = 'confirmed'
        and p.received_movement_id = new.movement_id and p.sale_id = new.sale_id
        and (p.replaces_payment_id is not null
          or current_setting('app.legacy_backfill',true) = p.id::text))) then
    raise exception 'a new allocation must be suggested or proposed' using errcode = '23514';
  end if;
  -- SAN-221: a released allocation is history.
  if tg_op = 'UPDATE' and old.status = 'released' then
    raise exception 'released allocations are frozen' using errcode = '23001';
  end if;
  if tg_op = 'UPDATE' then
    if (new.id,new.movement_id,new.kind,new.sale_id,new.installment_id,new.payment_plan_id,new.amount) is distinct from
       (old.id,old.movement_id,old.kind,old.sale_id,old.installment_id,old.payment_plan_id,old.amount) then
      raise exception 'allocation facts are immutable' using errcode = '23001';
    end if;
    if new.status <> old.status and not ((old.status = 'suggested' and new.status in ('proposed','released')) or (old.status = 'proposed' and new.status in ('applied','released')) or (old.status = 'applied' and new.status = 'released')) then
      raise exception 'invalid allocation transition' using errcode = '23514';
    end if;
  end if;
  select * into strict m from public.received_movements where id = new.movement_id for update;
  -- SAN-221: nothing new is reserved or applied on a reverted movement (releasing stays allowed).
  if m.reversed_at is not null and new.status in ('suggested','proposed','applied')
    and (tg_op = 'INSERT' or new.status is distinct from old.status) then
    raise exception 'movement is reverted' using errcode = '55000';
  end if;
  select coalesce(sum(amount),0) into v_sum from public.movement_allocations
    where movement_id = new.movement_id and id <> new.id and status in ('proposed','applied');
  if new.status in ('proposed','applied') then v_sum := v_sum + new.amount; end if;
  if v_sum > m.gross_amount then raise exception 'allocation exceeds movement' using errcode = '23514'; end if;
  if new.kind = 'installment' and new.status in ('proposed','applied') then
    select campaign_id into v_campaign from public.sales where id = new.sale_id;
    if m.campaign_id is null then update public.received_movements set campaign_id = v_campaign where id = m.id;
    elsif m.campaign_id <> v_campaign then raise exception 'allocation campaign mismatch' using errcode = '23514'; end if;
  end if;
  return new;
end $function$;
alter table public.movement_allocations
  add constraint movement_allocations_payment_only_installment check (payment_id is null or kind = 'installment');

-- 3. (latest: 20270158000000 / 20270150000000)
create or replace function public.payments_guard_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
    -- SAN-221: the override is a later audited change, never a birth state.
    if new.counts_from_date_overridden then
      raise exception 'the eligibility date override is not set on insert' using errcode='check_violation';
    end if;
    return new;
  end if;
  -- SAN-221: outside movement_confirm a payment is born without movement facts.
  if new.received_movement_id is not null or new.paid_at is not null or new.confirmed_at is not null
    or new.confirmed_by is not null or new.counts_from_date is not null or new.counts_from_date_overridden then
    raise exception 'movement facts are set only by movement_confirm' using errcode='check_violation';
  end if;
  if new.status not in ('draft','pending_in_settlement') then
    raise exception 'a new payment must start draft or pending_in_settlement' using errcode='check_violation';
  end if;
  if (new.status='pending_in_settlement') is distinct from (new.settlement_id is not null) then
    raise exception 'pending payment settlement is inconsistent' using errcode='check_violation';
  end if;
  return new;
end $function$;
create or replace function public.payments_guard_update()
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
  -- SAN-221: the movement facts go from null to a value only in the legacy backfill (SAN-218), which names the
  -- payment; movement_confirm and corrections set them on insert.
  if ((old.received_movement_id is null and new.received_movement_id is not null)
      or (old.paid_at is null and new.paid_at is not null)
      or (old.confirmed_at is null and new.confirmed_at is not null)
      or (old.confirmed_by is null and new.confirmed_by is not null))
    and current_setting('app.legacy_backfill',true) is distinct from old.id::text then
    raise exception 'payment movement facts are set only by movement_confirm' using errcode = 'restrict_violation';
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
