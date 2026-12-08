-- SAN-194: an installment stores only facts (pending | paid | annulled). "Vencida" and "pagada por adelantado" are
-- computed when read, by stable SQL helpers (and one TS module that mirrors them):
--   vencida    = pending and due_date < today in Buenos Aires        (installment_is_overdue)
--   adelantada = paid and its last confirmed payment_date < due_date (installment_is_advance)
-- One internal helper (installment_recompute_status) derives pending/paid from the confirmed applications, and every
-- writer calls it: settlement_close and payment_apply_correction no longer set installments.status by hand.
-- Also: payments.status = 'draft' <=> payments.settlement_id is null (a rejected draft is annulled without a settlement).
--
-- Order matters: drop the old CHECK and the index -> backfill the legacy rows (overdue -> pending, paid_advance -> paid)
-- -> add the new CHECK and the index. Every function below starts from its latest definition (SAN-189 versions of
-- settlement_close and payment_apply_correction, which write the ledger through ledger_insert_entry).

-- 1. Drop the old CHECK and index, backfill with the transition guard off (the matrix has no overdue/paid_advance), add
-- the new CHECK and index. One DO block: the whole step is atomic, whatever the migration runner does per statement.
do $$
begin
  alter table public.installments drop constraint installments_status_check;
  drop index public.installments_open_due_idx;

  alter table public.installments disable trigger installments_guard_update;
  update public.installments set status = 'pending' where status = 'overdue';
  update public.installments set status = 'paid' where status = 'paid_advance';
  -- Fire the deferred constraint triggers the updates queued: ALTER TABLE refuses to run with pending trigger events.
  set constraints all immediate;
  alter table public.installments enable trigger installments_guard_update;

  alter table public.installments add constraint installments_status_check
    check (status in ('pending', 'paid', 'annulled'));
  create index installments_open_due_idx on public.installments (due_date) where status = 'pending';
end $$;

-- 2. Read helpers (stable: they depend on today in Buenos Aires and on payments).
create function public.installment_is_overdue(p_status text, p_due_date date)
returns boolean language sql stable set search_path = '' as $$
  select p_status = 'pending' and p_due_date < (now() at time zone 'America/Argentina/Buenos_Aires')::date
$$;
comment on function public.installment_is_overdue(text, date) is
  'SAN-194: "vencida" = pending and due_date before today (Buenos Aires). The only definition: readers call this.';

-- The date of the last confirmed payment applied to an installment (null without one). Internal: it reads payments, so
-- it only runs inside the SECURITY DEFINER readers.
create function public.installment_last_payment_date(p_installment_id uuid)
returns date language sql stable security definer set search_path = '' as $$
  select max(p.payment_date) from public.payment_installments pi
  join public.payments p on p.id = pi.payment_id
  where pi.installment_id = p_installment_id and p.status = 'confirmed'
$$;
revoke all on function public.installment_last_payment_date(uuid) from public, anon, authenticated, service_role;
comment on function public.installment_last_payment_date(uuid) is
  'SAN-194: payment_date of the last confirmed payment applied to the installment. Internal.';

create function public.installment_is_advance(p_status text, p_due_date date, p_last_payment_date date)
returns boolean language sql immutable set search_path = '' as $$
  select p_status = 'paid' and p_last_payment_date is not null and p_last_payment_date < p_due_date
$$;
comment on function public.installment_is_advance(text, date, date) is
  'SAN-194: "pagada por adelantado" = paid and its last confirmed payment is dated before due_date. The only definition.';

-- What a screen shows: the stored status, or its computed refinement (overdue, paid_advance).
create function public.installment_display_status(p_status text, p_due_date date, p_last_payment_date date)
returns text language sql stable set search_path = '' as $$
  select case
    when public.installment_is_overdue(p_status, p_due_date) then 'overdue'
    when public.installment_is_advance(p_status, p_due_date, p_last_payment_date) then 'paid_advance'
    else p_status
  end
$$;
comment on function public.installment_display_status(text, date, date) is
  'SAN-194: pending | overdue | paid | paid_advance | annulled, derived from the stored status. Never stored.';

-- 3. The only writer of installments.status (the guard guards: pg_proc test in 089).
create function public.installment_recompute_status(p_installment_id uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  v_installment public.installments;
  v_applied numeric;
  v_status text;
begin
  select * into v_installment from public.installments where id = p_installment_id for update;
  if not found then
    raise exception 'installment % not found', p_installment_id using errcode = 'no_data_found';
  end if;
  -- An annulled installment keeps its status.
  if v_installment.status = 'annulled' then return 'annulled'; end if;
  -- Only CONFIRMED payments count: a payment waiting in an open settlement changes the status at the close.
  select coalesce(sum(pi.amount_applied), 0) into v_applied
  from public.payment_installments pi join public.payments p on p.id = pi.payment_id
  where pi.installment_id = p_installment_id and p.status = 'confirmed';
  v_status := case when v_applied >= v_installment.amount then 'paid' else 'pending' end;
  if v_status is distinct from v_installment.status then
    update public.installments set status = v_status where id = p_installment_id;
  end if;
  return v_status;
end $$;
revoke all on function public.installment_recompute_status(uuid) from public, anon, authenticated, service_role;
comment on function public.installment_recompute_status(uuid) is
  'SAN-194: the only function that writes installments.status. pending/paid from the confirmed applications; annulled stays. Internal: callers hold the locks and audit.';

-- 4. The transition guard without overdue/paid_advance (a correction may send a paid installment back to pending).
create or replace function public.installments_guard_update() returns trigger language plpgsql set search_path = '' as $$
declare v_correction boolean;
begin
  if (new.id,new.payment_plan_id,new.installment_number,new.due_date,new.amount)
    is distinct from (old.id,old.payment_plan_id,old.installment_number,old.due_date,old.amount) then
    raise exception 'only the status of an installment can change' using errcode='restrict_violation';
  end if;
  v_correction:=exists (
    select 1 from public.payment_installments pi join public.payments p on p.id=pi.payment_id
    where pi.installment_id=old.id and
      (p.id::text=current_setting('app.payment_correction',true)
       or p.replaces_payment_id::text=current_setting('app.payment_correction',true))
  );
  if new.status is distinct from old.status and not (
    (old.status='pending' and new.status='paid')
    or (old.status='paid' and new.status='annulled')
    or (v_correction and old.status='paid' and new.status='pending')
  ) then
    raise exception 'installment status cannot go from % to %',old.status,new.status using errcode='check_violation';
  end if;
  new.updated_at:=now(); return new;
end $$;

-- 5. portal_own_installments gains the stored status and the overdue flag (new columns: drop and recreate, same grants).
drop function public.portal_own_installments(uuid[]);
create function public.portal_own_installments(p_sale_ids uuid[] default null)
returns table(sale_id uuid, installment_id uuid, installment_number integer, due_date date, amount numeric, status text,
  confirmed_amount numeric, pending_amount numeric, balance numeric, stored_status text, is_overdue boolean)
language sql stable security definer set search_path = '' as $$
  select s.id, i.id, i.installment_number, i.due_date, i.amount,
         public.installment_display_status(i.status, i.due_date, a.last_paid),
         coalesce(a.confirmed, 0), coalesce(a.pending, 0),
         case when i.status in ('paid', 'annulled') then 0
              else greatest(i.amount - coalesce(a.confirmed, 0) - coalesce(a.pending, 0), 0) end,
         i.status, public.installment_is_overdue(i.status, i.due_date)
  from public.sales s
  join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active'
  join public.installments i on i.payment_plan_id = pp.id
  left join lateral (
    select sum(pi.amount_applied) filter (where p.status = 'confirmed') as confirmed,
           sum(pi.amount_applied) filter (where p.status = 'pending_in_settlement') as pending,
           max(p.payment_date) filter (where p.status = 'confirmed') as last_paid
    from public.payment_installments pi
    join public.payments p on p.id = pi.payment_id
    where pi.installment_id = i.id
  ) a on true
  where s.status = 'active' and public.is_own_collector(s.collector_id) and (p_sale_ids is null or s.id = any(p_sale_ids));
$$;
revoke all on function public.portal_own_installments(uuid[]) from public, anon, authenticated, service_role;

-- 6. Readers and writers, from their latest definition.
CREATE OR REPLACE FUNCTION public.bond_financial_status_from_installments(p_bond_id uuid)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  v_status text;
begin
  -- No active sale retains the existing snapshot; a marked sale is uncollectible; paid-only plans
  -- are fully paid. An overdue installment (pending and past due, SAN-194) wins; otherwise plans due through today are up to date.
  select case
    when not exists (select 1 from public.sales s where s.bond_id = b.id and s.status = 'active') then b.financial_status_snapshot
    when exists (select 1 from public.sales s where s.bond_id = b.id and s.status = 'active' and s.uncollectible_at is not null) then 'uncollectible'
    when not exists (select 1 from public.sales s join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active' join public.installments i on i.payment_plan_id = pp.id where s.bond_id = b.id and s.status = 'active' and i.status = 'paid') then 'no_payments'
    when not exists (select 1 from public.sales s join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active' join public.installments i on i.payment_plan_id = pp.id where s.bond_id = b.id and s.status = 'active' and i.status <> 'paid') then 'fully_paid'
    when exists (select 1 from public.sales s join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active' join public.installments i on i.payment_plan_id = pp.id where s.bond_id = b.id and s.status = 'active' and public.installment_is_overdue(i.status, i.due_date)) then 'overdue'
    when not exists (select 1 from public.sales s join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active' join public.installments i on i.payment_plan_id = pp.id where s.bond_id = b.id and s.status = 'active' and i.due_date <= v_today and i.status <> 'paid') then 'up_to_date'
    else 'partial_payments'
  end into v_status
  from public.bonds b
  where b.id = p_bond_id;
  return v_status;
end $function$;

CREATE OR REPLACE FUNCTION public.payment_apply_correction(p_type text, p_payment_id uuid, p_new_method text, p_new_sale_id uuid, p_applications jsonb, p_reason text, p_request_id text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.settlement_require_actor('payment.annul');
  v_reason text := nullif(btrim(p_reason),'');
  v_old public.payments; v_new public.payments; v_set public.settlements; v_sale public.sales;
  v_apps jsonb; v_ids uuid[]; v_id uuid; v_result uuid; v_sum numeric:=0; v_amount numeric;
  v_old_comm numeric; v_movements jsonb:='[]';
  v_flag text := current_setting('app.payment_correction',true);
  x jsonb; r record; v_previous jsonb; v_memo text; v_target uuid;
begin
  if v_reason is null or char_length(v_reason)>1000 then
    raise exception 'a trimmed reason of at most 1000 characters is required' using errcode='invalid_parameter_value';
  end if;
  if p_type not in ('annul','correct_method','reassociate_transfer') or p_type is null then
    raise exception 'invalid correction type' using errcode='invalid_parameter_value';
  end if;
  select * into v_old from public.payments where id=p_payment_id;
  if not found then raise exception 'payment not found' using errcode='no_data_found'; end if;
  -- Settlement -> payment -> ALL old/new installments ordered by id -> ledger lock.
  select * into v_set from public.settlements where id=v_old.settlement_id for update;
  select * into v_old from public.payments where id=p_payment_id for update;
  if not (v_old.status='confirmed' or
    (p_type='annul' and v_old.status='pending_in_settlement' and v_set.status='open')) then
    raise exception 'payment is not eligible for this correction' using errcode='object_not_in_prerequisite_state';
  end if;
  if p_type='correct_method' and (p_new_method is null or p_new_method not in ('cash','transfer') or p_new_method=v_old.payment_method) then
    raise exception 'a different valid payment method is required' using errcode='invalid_parameter_value';
  end if;
  if p_type='reassociate_transfer' then
    if v_old.payment_method<>'transfer' or p_new_sale_id is null or p_new_sale_id=v_old.sale_id then
      raise exception 'reassociation requires a transfer and a different sale' using errcode='invalid_parameter_value';
    end if;
    select * into v_sale from public.sales where id=p_new_sale_id for share;
    if not found then raise exception 'sale not found' using errcode='no_data_found'; end if;
    if v_sale.status<>'active' or (v_sale.campaign_id,v_sale.collector_id) is distinct from (v_old.campaign_id,v_old.collector_id) then
      raise exception 'sale must be active and have the same campaign and collector' using errcode='invalid_parameter_value';
    end if;
    v_apps:=p_applications;
  else
    select * into v_sale from public.sales where id=v_old.sale_id;
    select jsonb_agg(jsonb_build_object('installment_id',installment_id,'amount_applied',amount_applied))
      into v_apps from public.payment_installments where payment_id=p_payment_id;
  end if;
  if v_apps is null or jsonb_typeof(v_apps)<>'array' then
    raise exception 'applications must be a nonempty array' using errcode='invalid_parameter_value';
  end if;
  if jsonb_array_length(v_apps)=0 then
    raise exception 'applications must be a nonempty array' using errcode='invalid_parameter_value';
  end if;
  for x in select value from jsonb_array_elements(v_apps) loop
    begin v_id:=(x->>'installment_id')::uuid; v_amount:=(x->>'amount_applied')::numeric;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'invalid payment application' using errcode='invalid_parameter_value';
    end;
    if v_id is null or v_amount is null or v_amount<=0 or v_amount='NaN'
      or v_amount>=10000000000 or v_amount<>round(v_amount,2) or v_id=any(coalesce(v_ids,'{}')) then
      raise exception 'invalid or duplicate payment application' using errcode='invalid_parameter_value';
    end if;
    v_ids:=array_append(v_ids,v_id); v_sum:=v_sum+v_amount;
  end loop;
  if v_sum<>v_old.amount then
    raise exception 'applications must equal payment amount' using errcode='invalid_parameter_value';
  end if;
  perform i.id from public.installments i where i.id=any(v_ids) or i.id in (
    select installment_id from public.payment_installments where payment_id=p_payment_id
  ) order by i.id for update;
  -- Validate destination against ALL live reservations, not just confirmed coverage.
  if p_type='reassociate_transfer' then
    for x in select value from jsonb_array_elements(v_apps) loop
      if not exists (
        select 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
        where i.id=(x->>'installment_id')::uuid and pp.sale_id=v_sale.id and pp.status='active'
          and i.status<>'annulled' and (x->>'amount_applied')::numeric<=i.amount-coalesce((
            select sum(pi.amount_applied) from public.payment_installments pi
            join public.payments p on p.id=pi.payment_id where pi.installment_id=i.id
              and p.status not in ('annulled','adjusted')
          ),0)
      ) then raise exception 'invalid destination installment or insufficient remaining amount' using errcode='invalid_parameter_value'; end if;
    end loop;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(v_old.campaign_id::text||v_old.collector_id::text,68));
  v_old_comm:=public.payment_correction_commission(p_payment_id);
  v_previous:=jsonb_build_object('payment',to_jsonb(v_old),'applications',(
    select jsonb_agg(to_jsonb(pi)) from public.payment_installments pi where payment_id=p_payment_id));
  perform set_config('app.payment_correction',p_payment_id::text,true);
  if p_type='annul' then
    update public.payments set status='annulled',annulled_by=v_actor,annulled_at=now(),annulment_reason=v_reason
      where id=p_payment_id returning * into v_new;
    v_result:=p_payment_id;
  else
    update public.payments set status='adjusted' where id=p_payment_id;
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,replaces_payment_id)
      values(v_old.campaign_id,v_sale.id,v_old.collector_id,
        case when p_type='correct_method' then v_old.buyer_id else v_sale.buyer_id end,v_old.settlement_id,v_old.amount,
        case when p_type='correct_method' then p_new_method else 'transfer' end,
        v_old.payment_date,'confirmed',v_actor,p_payment_id) returning * into v_new;
    v_result:=v_new.id;
    insert into public.payment_installments(payment_id,installment_id,amount_applied)
      select v_result,(value->>'installment_id')::uuid,(value->>'amount_applied')::numeric
      from jsonb_array_elements(v_apps) order by value->>'installment_id';
  end if;
  -- Method changes preserve coverage and installment statuses exactly.
  if p_type<>'correct_method' and v_old.status='confirmed' then
    for r in select i.id from public.installments i where i.id=any(v_ids) or i.id in (
      select installment_id from public.payment_installments where payment_id=p_payment_id
    ) order by i.id loop
      -- SAN-194: the one helper decides pending/paid from the confirmed applications (the correction flag lets paid go back).
      perform public.installment_recompute_status(r.id);
    end loop;
    update public.bonds b set financial_status_snapshot=public.bond_financial_status_from_installments(b.id)
      where b.id in (select bond_id from public.sales where id in (v_old.sale_id,v_sale.id));
  end if;
  perform set_config('app.payment_correction',coalesce(v_flag,''),true);
  -- Every compensating row uses annulment, including replacement commission credits.
  -- No principal cash/transfer ledger entries (SAN-68); zero commission writes no row.
  for r in
    select p_payment_id payment_id,'collector_debit' direction,v_old_comm amount,'commission_generated' original_type
      where v_old.status='confirmed' and p_type in ('annul','reassociate_transfer')
    union all select p_payment_id,'collector_credit',v_old_comm,'commission_settled'
      where v_old.status='confirmed' and v_old.payment_method='cash' and p_type in ('annul','correct_method')
    union all select v_result,'collector_debit',v_old_comm,null::text
      where p_type='correct_method' and p_new_method='cash'
    union all select v_result,'collector_credit',public.payment_correction_commission(v_result),null::text
      where p_type='reassociate_transfer'
  loop
    if r.amount>0 then
      v_id := public.ledger_insert_entry(
        p_campaign_id => v_old.campaign_id, p_collector_id => v_old.collector_id, p_entry_type => 'annulment',
        p_direction => r.direction, p_amount => r.amount, p_created_by => v_actor,
        p_settlement_id => v_old.settlement_id, p_payment_id => r.payment_id, p_reason => v_reason,
        p_original_entry_id => public.ledger_compensation_target(v_old.settlement_id,v_old.collector_id,r.original_type,r.amount));
      v_movements:=v_movements||jsonb_build_array(v_id);
    end if;
  end loop;
  -- SAN-107: a method change on a closed settlement moves the amount between its reference entries,
  -- so they keep adding up to total_cash / total_transfer.
  if p_type='correct_method' and v_set.status in ('closed','corrected') then
    v_memo:=case when v_old.payment_method='cash' then 'cash_settled' else 'transfer_received_by_firefighters' end;
    -- The helper derives affects_balance from the entry this annulment offsets, so a reference annulment
    -- must name its memo: without it the entry would count in the balance.
    v_target:=public.ledger_compensation_target(v_old.settlement_id,v_old.collector_id,v_memo,v_old.amount);
    if v_target is null then
      raise exception 'a reference annulment must name the reference entry it compensates' using errcode='check_violation';
    end if;
    v_id := public.ledger_insert_entry(
      p_campaign_id => v_old.campaign_id, p_collector_id => v_old.collector_id, p_entry_type => 'annulment',
      p_direction => 'collector_debit', p_amount => v_old.amount, p_created_by => v_actor,
      p_settlement_id => v_old.settlement_id, p_payment_id => p_payment_id, p_reason => v_reason,
      p_original_entry_id => v_target);
    v_movements:=v_movements||jsonb_build_array(v_id);
    v_id := public.ledger_insert_entry(
      p_campaign_id => v_old.campaign_id, p_collector_id => v_old.collector_id,
      p_entry_type => case when p_new_method='cash' then 'cash_settled' else 'transfer_received_by_firefighters' end,
      p_direction => 'collector_credit', p_amount => v_old.amount, p_created_by => v_actor,
      p_settlement_id => v_old.settlement_id, p_payment_id => v_result, p_reason => v_reason);
    v_movements:=v_movements||jsonb_build_array(v_id);
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,'payment.'||p_type,'payment',p_payment_id::text,v_previous,
      jsonb_build_object('correction_type',p_type,'affected_entity',jsonb_build_object('type','payment','id',p_payment_id),
        'related_entity',jsonb_build_object('type',case when p_type='annul' then 'settlement' else 'payment' end,
          'id',case when p_type='annul' then v_old.settlement_id else v_result end),
        'reason',v_reason,'user',v_actor,'date',now(),'previous_value',v_previous,
        'new_value',jsonb_build_object('original_status',case when p_type='annul' then 'annulled' else 'adjusted' end,
          'payment',to_jsonb(v_new),'applications',v_apps),'generated_compensatory_movements',v_movements),
      v_reason,p_request_id);
  return v_result;
end $function$;

CREATE OR REPLACE FUNCTION public.settlement_close(p_settlement_id uuid, p_request_id text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.settlement_require_actor('settlement.close');
  v_set public.settlements;
  v_tot record;
  r record;
  v_unprocessed bigint;
begin
  select * into v_set from public.settlements where id = p_settlement_id for update;
  if not found then raise exception 'settlement % not found', p_settlement_id using errcode = 'no_data_found'; end if;
  if v_set.status <> 'open' then raise exception 'settlement must be open' using errcode = 'object_not_in_prerequisite_state'; end if;
  if not exists (select 1 from public.payments where settlement_id = p_settlement_id and status = 'pending_in_settlement') then
    raise exception 'settlement has no pending payments' using errcode = 'object_not_in_prerequisite_state';
  end if;
  perform p.id from public.payments p
    where p.settlement_id = p_settlement_id and p.status = 'pending_in_settlement'
    order by p.id for update;
  perform i.id from public.installments i
    join public.payment_installments pi on pi.installment_id = i.id
    join public.payments p on p.id = pi.payment_id
    where p.settlement_id = p_settlement_id order by i.id for update of i;
  perform pg_advisory_xact_lock(hashtextextended(v_set.campaign_id::text || v_set.collector_id::text, 68));
  -- SAN-156: a collector-submitted draft of THIS collector in THIS campaign blocks the close until the operator
  -- includes it in a settlement or rejects it. Other collectors/campaigns never block. The check runs after the
  -- settlement, payment and installment locks and the collector advisory lock (lock order unchanged). A draft that
  -- commits after this check is not lost or half-applied: it stays a draft (not part of this settlement) and
  -- blocks the collector's next close instead.
  select count(*) into v_unprocessed from public.payments p
    where p.campaign_id = v_set.campaign_id and p.collector_id = v_set.collector_id
      and p.status = 'draft' and p.submitted_by_collector;
  if v_unprocessed > 0 then
    raise exception 'settlement has % unprocessed collector payments', v_unprocessed
      using errcode = 'FF156', detail = v_unprocessed::text,
        hint = 'include each submitted payment in the settlement or reject it before closing';
  end if;
  select * into v_tot from public.settlement_totals(p_settlement_id);
  update public.payments set status = 'confirmed' where settlement_id = p_settlement_id and status = 'pending_in_settlement';
  -- SAN-194: the one helper derives pending/paid from the now confirmed applications (partial payments stay pending).
  for r in select distinct i.id from public.installments i
    join public.payment_installments pi on pi.installment_id = i.id join public.payments p on p.id = pi.payment_id
    where p.settlement_id = p_settlement_id order by i.id loop
    perform public.installment_recompute_status(r.id);
  end loop;
  update public.bonds b set financial_status_snapshot = public.bond_financial_status_from_installments(b.id)
  where id in (select s.bond_id from public.sales s join public.payments p on p.sale_id = s.id
    where p.settlement_id = p_settlement_id and s.status = 'active');
  update public.settlements set total_cash = v_tot.total_cash, total_transfer = v_tot.total_transfer,
    total_amount = v_tot.total_amount, commission_amount = v_tot.commission_amount,
    commission_paid_amount = v_tot.commission_paid_amount, net_to_firefighters = v_tot.net_to_firefighters,
    collector_balance_at_close = v_tot.collector_credit_balance,
    status = 'closed', closed_at = now(), closed_by = v_actor where id = p_settlement_id;
  if v_tot.commission_amount > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'commission_generated',
      p_direction => 'collector_credit', p_amount => v_tot.commission_amount, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  if v_tot.commission_paid_amount > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'commission_settled',
      p_direction => 'collector_debit', p_amount => v_tot.commission_paid_amount, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  -- Reference entries: what the collector handed in and what reached Firefighters by transfer.
  if v_tot.total_cash > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'cash_settled',
      p_direction => 'collector_credit', p_amount => v_tot.total_cash, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  if v_tot.total_transfer > 0 then
    perform public.ledger_insert_entry(
      p_campaign_id => v_set.campaign_id, p_collector_id => v_set.collector_id, p_entry_type => 'transfer_received_by_firefighters',
      p_direction => 'collector_credit', p_amount => v_tot.total_transfer, p_created_by => v_actor, p_settlement_id => p_settlement_id);
  end if;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'settlement.close', 'settlement', p_settlement_id::text,
    jsonb_build_object('status', 'closed', 'total_amount', v_tot.total_amount), p_request_id);
end $function$;

CREATE OR REPLACE FUNCTION public.portal_payment_submit_internal(p_sale_id uuid, p_amount numeric, p_payment_method text, p_applications jsonb, p_payment_date date DEFAULT NULL::date, p_request_id text DEFAULT NULL::text, p_note text DEFAULT NULL::text, p_allow_pending boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.current_profile_id();
  v_collector uuid;
  v_sale public.sales;
  v_campaign_status text;
  v_id uuid;
  v_sum numeric := 0;
  v_today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  v_installment uuid;
  v_applied numeric;
  v_existing uuid;
  v_note text := nullif(btrim(p_note), '');
  x jsonb;
begin
  if v_actor is null or not public.has_permission('payment.create_own') then
    raise exception 'permission denied: payment.create_own is required' using errcode = 'insufficient_privilege';
  end if;
  select c.id into v_collector from public.collectors c
    where c.user_profile_id = v_actor and c.status = 'active';
  if v_collector is null then
    raise exception 'permission denied: no active collector for this profile' using errcode = 'insufficient_privilege';
  end if;
  -- Idempotency by request id: a double click returns the payment already created (serialized per request id).
  if p_request_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('portal_payment_submit:' || p_request_id, 0));
    select a.entity_id::uuid into v_existing from public.audit_log a
      where a.action = 'payment.collector_submit' and a.request_id = p_request_id and a.actor_user_id = v_actor
      order by a.created_at limit 1;
    if v_existing is not null then return v_existing; end if;
  end if;
  if p_amount is null or p_amount <= 0 or p_amount = 'NaN' or p_amount <> round(p_amount, 2)
    or p_amount >= 10000000000 or p_payment_method is null or p_payment_method not in ('cash', 'transfer') then
    raise exception 'invalid payment amount or method' using errcode = 'invalid_parameter_value';
  end if;
  -- Own sale only; a foreign or unknown sale answers exactly the same (not found).
  select * into v_sale from public.sales where id = p_sale_id and collector_id = v_collector for share;
  if not found then
    raise exception 'sale % not found', p_sale_id using errcode = 'no_data_found';
  end if;
  if v_sale.status <> 'active' and not (p_allow_pending and v_sale.status = 'pending') then
    raise exception 'sale must be active' using errcode = 'invalid_parameter_value';
  end if;
  select status into v_campaign_status from public.campaigns where id = v_sale.campaign_id;
  if v_campaign_status is distinct from 'active' then
    raise exception 'campaign must be active' using errcode = 'invalid_parameter_value';
  end if;
  if jsonb_typeof(p_applications) <> 'array' or jsonb_array_length(p_applications) = 0 then
    raise exception 'applications are required' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(coalesce(v_note, '')) > 500 then
    raise exception 'note is too long' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_date > v_today then
    raise exception 'payment date cannot be in the future' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_date < (v_sale.sold_at at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'payment date cannot be before the sale date' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.payments (
    campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date,
    status, created_by, submitted_by_collector, collector_note
  ) values (
    v_sale.campaign_id, p_sale_id, v_collector, v_sale.buyer_id, null, p_amount, p_payment_method,
    coalesce(p_payment_date, v_today), 'draft', v_actor, true, v_note
  ) returning id into v_id;
  -- Stable installment order so concurrent submissions cannot deadlock; the guard locks each installment and
  -- counts every non-annulled payment (drafts included), so the remaining balance is never exceeded.
  for x in select value from jsonb_array_elements(p_applications) order by value ->> 'installment_id' loop
    begin
      v_installment := (x ->> 'installment_id')::uuid;
      v_applied := (x ->> 'amount_applied')::numeric;
    exception when others then
      raise exception 'invalid payment application' using errcode = 'invalid_parameter_value';
    end;
    if v_applied is null or v_applied <= 0 or v_applied <> round(v_applied, 2) then
      raise exception 'application amount must be positive' using errcode = 'invalid_parameter_value';
    end if;
    if not exists (select 1 from public.installments where id = v_installment and status = 'pending') then
      raise exception 'installment is not collectable' using errcode = 'invalid_parameter_value';
    end if;
    insert into public.payment_installments (payment_id, installment_id, amount_applied)
    values (v_id, v_installment, v_applied);
    v_sum := v_sum + v_applied;
  end loop;
  if v_sum <> p_amount then
    raise exception 'payment applications must equal the payment amount' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'payment.collector_submit', 'payment', v_id::text,
    jsonb_build_object('sale_id', p_sale_id, 'collector_id', v_collector, 'amount', p_amount,
                       'method', p_payment_method, 'status', 'draft', 'payment_date', coalesce(p_payment_date, v_today)), p_request_id);
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.report_collector_monthly(p_campaign_id uuid, p_month date, p_collector_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(collector_id uuid, collector_name text, assigned_bonds bigint, sold_bonds bigint, sold_value text, pending_installments bigint, pending_amount text, overdue_installments bigint, overdue_amount text, payments_count bigint, payments_total text, payments_cash text, payments_transfer text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_from date;
  v_to date;
begin
  perform public.report_require_operational(p_campaign_id);
  if p_month is null then
    raise exception 'month is required' using errcode = 'invalid_parameter_value';
  end if;
  v_from := date_trunc('month', p_month)::date;
  v_to := (v_from + interval '1 month - 1 day')::date;
  return query
  with assigned as (
    select b.current_collector_id as cid, count(*) as n
    from public.bonds b
    where b.campaign_id = p_campaign_id and b.commercial_status = 'delivered_to_collector'
      and b.current_collector_id is not null
    group by 1
  ), sold as (
    select s.collector_id as cid, count(*) as n, coalesce(sum(s.total_amount), 0) as total
    from public.sales s
    where s.campaign_id = p_campaign_id and s.status = 'active'
      and (s.sold_at at time zone 'America/Argentina/Buenos_Aires')::date between v_from and v_to
    group by 1
  ), inst as (
    select s.collector_id as cid,
      count(*) filter (where not public.installment_is_overdue(i.status, i.due_date)) as pending_n,
      coalesce(sum(i.amount) filter (where not public.installment_is_overdue(i.status, i.due_date)), 0) as pending_total,
      count(*) filter (where public.installment_is_overdue(i.status, i.due_date)) as overdue_n,
      coalesce(sum(i.amount) filter (where public.installment_is_overdue(i.status, i.due_date)), 0) as overdue_total
    from public.installments i
    join public.payment_plans pp on pp.id = i.payment_plan_id and pp.status = 'active'
    join public.sales s on s.id = pp.sale_id and s.status = 'active' and s.campaign_id = p_campaign_id
    where i.status = 'pending' and i.due_date between v_from and v_to
    group by 1
  ), pay as (
    select p.collector_id as cid, count(*) as n, coalesce(sum(p.amount), 0) as total,
      coalesce(sum(p.amount) filter (where p.payment_method = 'cash'), 0) as cash,
      coalesce(sum(p.amount) filter (where p.payment_method = 'transfer'), 0) as transfer
    from public.payments p
    where p.campaign_id = p_campaign_id and p.status not in ('draft', 'annulled')
      and p.payment_date between v_from and v_to
    group by 1
  ), ids as (
    select cid from assigned union select cid from sold union select cid from inst union select cid from pay
  )
  select ids.cid, c.display_name,
    coalesce(a.n, 0), coalesce(so.n, 0), coalesce(so.total, 0)::numeric(14,2)::text,
    coalesce(i.pending_n, 0), coalesce(i.pending_total, 0)::numeric(14,2)::text,
    coalesce(i.overdue_n, 0), coalesce(i.overdue_total, 0)::numeric(14,2)::text,
    coalesce(pa.n, 0), coalesce(pa.total, 0)::numeric(14,2)::text, coalesce(pa.cash, 0)::numeric(14,2)::text, coalesce(pa.transfer, 0)::numeric(14,2)::text
  from ids
  join public.collectors c on c.id = ids.cid
  left join assigned a on a.cid = ids.cid
  left join sold so on so.cid = ids.cid
  left join inst i on i.cid = ids.cid
  left join pay pa on pa.cid = ids.cid
  where p_collector_id is null or ids.cid = p_collector_id
  order by c.display_name, ids.cid;
end $function$;

CREATE OR REPLACE FUNCTION public.report_installments(p_campaign_id uuid, p_collector_id uuid DEFAULT NULL::uuid, p_kind text DEFAULT NULL::text, p_from date DEFAULT NULL::date, p_to date DEFAULT NULL::date)
 RETURNS TABLE(collector_id uuid, collector_name text, bucket text, installment_count bigint, amount text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
begin
  perform public.report_require_operational(p_campaign_id);
  return query
  select s.collector_id, c.display_name, x.bucket, count(*), coalesce(sum(i.amount), 0)::numeric(14,2)::text
  from public.installments i
  join public.payment_plans pp on pp.id = i.payment_plan_id and pp.status = 'active'
  join public.sales s on s.id = pp.sale_id and s.status = 'active' and s.campaign_id = p_campaign_id
  join public.bonds b on b.id = s.bond_id
  join public.collectors c on c.id = s.collector_id
  cross join lateral (
    select case
      when public.installment_is_advance(i.status, i.due_date, case when i.status = 'paid' then public.installment_last_payment_date(i.id) end) then 'advance'
      when i.status = 'paid' then 'paid'
      when public.installment_is_overdue(i.status, i.due_date) then 'overdue'
      else 'pending'
    end as bucket
  ) x
  where i.status <> 'annulled'
    and (p_collector_id is null or s.collector_id = p_collector_id)
    and (p_kind is null or b.kind = p_kind)
    and (p_from is null or i.due_date >= p_from)
    and (p_to is null or i.due_date <= p_to)
  group by s.collector_id, c.display_name, x.bucket
  order by c.display_name, s.collector_id, x.bucket;
end $function$;

CREATE OR REPLACE FUNCTION public.report_overdue_sales(p_campaign_id uuid, p_collector_id uuid DEFAULT NULL::uuid, p_limit integer DEFAULT NULL::integer, p_offset integer DEFAULT 0)
 RETURNS TABLE(sale_id uuid, bond_id uuid, bond_label text, collector_id uuid, collector_name text, overdue_count bigint, overdue_amount text, oldest_due_date date, threshold integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_campaign public.campaigns;
begin
  perform public.report_require_operational(p_campaign_id);
  select * into v_campaign from public.campaigns where id = p_campaign_id;
  return query
  select s.id, s.bond_id, coalesce((select string_agg(public.bond_format_number(n.number_value, v_campaign.number_digits), ', '
      order by n.number_value) from public.bond_numbers n
      where n.bond_id = s.bond_id and n.number_kind = 'base' and n.released_at is null), '—'), s.collector_id,
    c.display_name, count(*), sum(i.amount)::numeric(14,2)::text, min(i.due_date),
    v_campaign.overdue_warning_threshold
  from public.sales s
  join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active'
  join public.installments i on i.payment_plan_id = pp.id
  join public.collectors c on c.id = s.collector_id
  where s.campaign_id = p_campaign_id and s.status = 'active' and s.uncollectible_at is null
    and public.installment_is_overdue(i.status, i.due_date)
    and (p_collector_id is null or s.collector_id = p_collector_id)
  group by s.id, s.bond_id, s.collector_id, c.display_name
  having count(*) >= v_campaign.overdue_warning_threshold
  order by count(*) desc, min(i.due_date), s.id
  -- Paged like the financial reports: PostgREST caps a response at 1000 rows.
  limit p_limit offset greatest(coalesce(p_offset, 0), 0);
end $function$;

CREATE OR REPLACE FUNCTION public.portal_my_sales(p_campaign_id uuid DEFAULT NULL::uuid, p_limit integer DEFAULT 20, p_offset integer DEFAULT 0)
 RETURNS TABLE(sale_id uuid, campaign_id uuid, campaign_name text, number_digits integer, bond_numbers integer[], buyer_id uuid, buyer_name text, buyer_phone text, sale_status text, payment_mode text, total_amount numeric, paid_amount numeric, pending_amount numeric, balance numeric, overdue_count integer, next_due_date date, financial_status text, sold_at timestamp with time zone, total_count bigint)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform public.portal_require_sale_view_own();
  return query
  with mine as (
    select s.*, count(*) over () as n
    from public.sales s
    where public.is_own_collector(s.collector_id) and (p_campaign_id is null or s.campaign_id = p_campaign_id)
    order by s.sold_at desc, s.id
    limit greatest(least(coalesce(p_limit, 20), 100), 1) offset greatest(coalesce(p_offset, 0), 0)
  ), totals as (
    -- one pass over the installments of the page's sales only
    select oi.sale_id, sum(oi.confirmed_amount) as confirmed, sum(oi.pending_amount) as pending,
           sum(oi.balance) as balance, count(*) filter (where oi.is_overdue) as overdue,
           min(oi.due_date) filter (where oi.stored_status = 'pending') as next_due
    from public.portal_own_installments(coalesce((select array_agg(m.id) from mine m), '{}'::uuid[])) oi
    group by oi.sale_id
  )
  select m.id, m.campaign_id, c.name, c.number_digits,
         coalesce((select array_agg(bn.number_value order by bn.number_value) from public.bond_numbers bn
                   where bn.bond_id = m.bond_id and bn.number_kind = 'base'), '{}'::integer[]),
         b.id,
         coalesce(b.business_name, nullif(btrim(coalesce(b.first_name, '') || ' ' || coalesce(b.last_name, '')), '')),
         b.phone, m.status, m.payment_mode, m.total_amount,
         coalesce(t.confirmed, 0), coalesce(t.pending, 0), coalesce(t.balance, 0),
         coalesce(t.overdue, 0)::integer, t.next_due,
         case when m.status <> 'active' then null else bo.financial_status_snapshot end,
         m.sold_at, m.n
  from mine m
  join public.campaigns c on c.id = m.campaign_id
  join public.buyers b on b.id = m.buyer_id
  join public.bonds bo on bo.id = m.bond_id
  left join totals t on t.sale_id = m.id
  order by m.sold_at desc, m.id;
end $function$;

CREATE OR REPLACE FUNCTION public.portal_my_campaign_due_installments(p_campaign_id uuid, p_days integer DEFAULT 7, p_limit integer DEFAULT 20, p_offset integer DEFAULT 0)
 RETURNS TABLE(sale_id uuid, campaign_id uuid, campaign_name text, number_digits integer, bond_numbers integer[], buyer_id uuid, buyer_name text, buyer_phone text, installment_id uuid, installment_number integer, due_date date, amount numeric, status text, pending_amount numeric, balance numeric, total_count bigint, buyer_address text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform public.portal_require_sale_view_own();
  return query
  with due as (
    select oi.*, count(*) over () as n
    from public.portal_own_installments() oi
    join public.sales s on s.id = oi.sale_id and s.status = 'active'
      and (p_campaign_id is null or s.campaign_id = p_campaign_id)
    where oi.stored_status = 'pending' and oi.balance > 0
      and oi.due_date <= (now() at time zone 'America/Argentina/Buenos_Aires')::date + greatest(least(coalesce(p_days, 7), 90), 0)
    order by oi.due_date, oi.installment_id
    limit greatest(least(coalesce(p_limit, 20), 100), 1) offset greatest(coalesce(p_offset, 0), 0)
  )
  select s.id, s.campaign_id, c.name, c.number_digits,
         coalesce((select array_agg(bn.number_value order by bn.number_value) from public.bond_numbers bn
                   where bn.bond_id = s.bond_id and bn.number_kind = 'base'), '{}'::integer[]),
         b.id,
         coalesce(b.business_name, nullif(btrim(coalesce(b.first_name, '') || ' ' || coalesce(b.last_name, '')), '')),
         b.phone, d.installment_id, d.installment_number, d.due_date, d.amount, d.status, d.pending_amount, d.balance, d.n, b.address
  from due d
  join public.sales s on s.id = d.sale_id
  join public.campaigns c on c.id = s.campaign_id
  join public.buyers b on b.id = s.buyer_id
  order by d.due_date, d.installment_id;
end $function$;

-- 7. payments: a draft has no settlement, and nothing else is without one except a rejected draft (annulled before
-- it was ever in a settlement). A payment that was in a settlement keeps it when it is annulled or adjusted.
do $$
declare v_bad bigint;
begin
  select count(*) into v_bad from public.payments
  where not (case when status = 'draft' then settlement_id is null
                  else settlement_id is not null or status = 'annulled' end);
  if v_bad > 0 then
    raise exception 'SAN-194: % payment(s) break the draft/settlement rule (a draft with a settlement, or a non-draft, non-annulled payment without one); fix them before this migration', v_bad
      using errcode = 'check_violation';
  end if;
end $$;
alter table public.payments add constraint payments_draft_settlement_consistent check (
  case when status = 'draft' then settlement_id is null
       else settlement_id is not null or status = 'annulled' end);
comment on constraint payments_draft_settlement_consistent on public.payments is
  'SAN-194: status = draft <=> settlement_id is null, except a rejected draft (annulled, never in a settlement).';
