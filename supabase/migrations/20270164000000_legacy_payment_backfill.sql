-- SAN-218 (S1-17): existing payments move to the received-money register (design 8.7, Decision Q6).
--  1. movement_backfill_payment (internal): one `legacy` movement per confirmed payment without one, with one
--     applied allocation per payment_installments row, then payments.received_movement_id and paid_at. Amounts,
--     status, dates, installments, draws and the ledger are untouched.
--  2. movement_backfill_legacy: runs it for every confirmed payment of a campaign that is not closed or annulled.
--     Idempotent. The migration runs it once; it stays callable for the dual-run cycle (settlements closed the
--     legacy way confirm `pending_in_settlement` payments that then need their movement).
--  3. movement_legacy_reconcile: per open campaign, the check that blocks the cutover.
--  4. movement_settings.legacy_payments_enabled + movement_legacy_cutover: the feature flag. With it off,
--     settlement_add_payment (the legacy «Registrar pago» of a settlement) refuses. Turning it off requires a
--     clean reconciliation; turning it back on (rollback) is always allowed. Both audited.
-- Collector drafts are not converted (8.7 point 3, second option): they block the cutover until they are
-- processed the usual way (included or rejected in their settlement).

alter table public.movement_settings
  add column legacy_payments_enabled boolean not null default true,
  add column legacy_cutover_at timestamptz,
  add column legacy_cutover_by uuid references public.profiles on delete restrict;

-- 1. One payment. Lock order: settlement (share) -> payment (update); the new movement is invisible to others.
create function public.movement_backfill_payment(p_payment_id uuid, p_actor uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare p public.payments; v_settlement uuid; v_movement uuid; c text;
begin
  select settlement_id into v_settlement from public.payments where id = p_payment_id;
  if v_settlement is not null then
    perform 1 from public.settlements where id = v_settlement for share;
  end if;
  select * into p from public.payments where id = p_payment_id for update;
  if not found or p.status <> 'confirmed' or p.received_movement_id is not null then return null; end if;
  select status into c from public.campaigns where id = p.campaign_id;
  if c in ('closed','annulled') then return null; end if;
  if (select coalesce(sum(amount_applied),0) from public.payment_installments where payment_id = p.id) <> p.amount then
    raise exception 'SAN-218: payment % applications do not add up to its amount', p.id using errcode = '23514';
  end if;
  -- Declares this write for the guards (SAN-221 recognises the backfill by this flag, like app.movement_confirm).
  perform set_config('app.legacy_backfill',p.id::text,true);
  insert into public.received_movements(campaign_id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,
    verification,custody,created_by)
  values(p.campaign_id,'legacy','legacy:'||p.id,p.payment_method,p.amount,
    p.payment_date::timestamp at time zone 'America/Argentina/Buenos_Aires','date_only','unverified','bomberos',p_actor)
  returning id into v_movement;
  -- The payment is linked first: an applied allocation is accepted only for a payment of its movement (SAN-221).
  update public.payments set received_movement_id = v_movement,
      paid_at = coalesce(paid_at, payment_date::timestamp at time zone 'America/Argentina/Buenos_Aires')
    where id = p.id;
  insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,
    identified_by,payment_id)
  select v_movement,'installment',p.sale_id,i.id,i.payment_plan_id,pi.amount_applied,'applied','manual',p_actor,p.id
    from public.payment_installments pi join public.installments i on i.id = pi.installment_id
    where pi.payment_id = p.id order by i.id;
  perform set_config('app.legacy_backfill','',true);
  return v_movement;
end $$;
revoke all on function public.movement_backfill_payment(uuid,uuid) from public,anon,authenticated,service_role;

-- 2. Every eligible payment, oldest first. Returns how many movements it created.
create function public.movement_backfill_legacy_internal(p_actor uuid) returns integer
language plpgsql security definer set search_path = '' as $$
declare r record; n integer := 0;
begin
  for r in select p.id from public.payments p join public.campaigns c on c.id = p.campaign_id
    where p.status = 'confirmed' and p.received_movement_id is null and c.status not in ('closed','annulled')
    order by p.created_at, p.id
  loop
    if public.movement_backfill_payment(r.id, p_actor) is not null then n := n + 1; end if;
  end loop;
  return n;
end $$;
revoke all on function public.movement_backfill_legacy_internal(uuid) from public,anon,authenticated,service_role;

create function public.movement_backfill_legacy(p_request_id text) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); n integer;
begin
  if not coalesce(public.has_permission('movement.settings'),false) then
    raise exception 'permission denied: movement.settings is required' using errcode='42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or char_length(p_request_id) > 1000 then
    raise exception 'request id is required' using errcode='22023';
  end if;
  n := public.movement_backfill_legacy_internal(v_actor);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
    values(v_actor,'movement.legacy_backfill','movement_settings','true',jsonb_build_object('movements',n),p_request_id);
  return n;
end $$;
revoke all on function public.movement_backfill_legacy(text) from public,anon,authenticated,service_role;
grant execute on function public.movement_backfill_legacy(text) to authenticated;

-- 3. Reconciliation, per campaign that is not closed or annulled. ok = nothing blocks the cutover:
--    every confirmed payment has a movement whose applied allocations to it add up to its amount; no payment is
--    still pending in a settlement (it would be confirmed later without a movement); no collector draft waits.
create function public.movement_legacy_reconcile_internal()
returns table(campaign_id uuid, campaign_name text, confirmed_payments bigint, confirmed_amount numeric,
  applied_amount numeric, without_movement bigint, mismatched bigint, pending_in_settlement bigint,
  collector_drafts bigint, ok boolean)
language sql stable security definer set search_path = '' as $$
  with per_payment as (
    select p.campaign_id,p.status,p.amount,p.received_movement_id,p.submitted_by_collector,
      coalesce((select sum(a.amount) from public.movement_allocations a
        where a.payment_id = p.id and a.status = 'applied'),0) as applied
    from public.payments p
  ), agg as (
    select c.id,c.name,
      count(x.*) filter (where x.status = 'confirmed') as confirmed_payments,
      coalesce(sum(x.amount) filter (where x.status = 'confirmed'),0) as confirmed_amount,
      coalesce(sum(x.applied) filter (where x.status = 'confirmed'),0) as applied_amount,
      count(x.*) filter (where x.status = 'confirmed' and x.received_movement_id is null) as without_movement,
      count(x.*) filter (where x.status = 'confirmed' and x.received_movement_id is not null and x.applied <> x.amount) as mismatched,
      count(x.*) filter (where x.status = 'pending_in_settlement') as pending_in_settlement,
      count(x.*) filter (where x.status = 'draft' and x.submitted_by_collector) as collector_drafts
    from public.campaigns c left join per_payment x on x.campaign_id = c.id
    where c.status not in ('closed','annulled')
    group by c.id,c.name
  )
  select id,name,confirmed_payments,confirmed_amount,applied_amount,without_movement,mismatched,pending_in_settlement,
    collector_drafts,
    without_movement = 0 and mismatched = 0 and pending_in_settlement = 0 and collector_drafts = 0
      and confirmed_amount = applied_amount
  from agg order by name,id
$$;
revoke all on function public.movement_legacy_reconcile_internal() from public,anon,authenticated,service_role;

create function public.movement_legacy_reconcile()
returns table(campaign_id uuid, campaign_name text, confirmed_payments bigint, confirmed_amount numeric,
  applied_amount numeric, without_movement bigint, mismatched bigint, pending_in_settlement bigint,
  collector_drafts bigint, ok boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.settings'),false) then
    raise exception 'permission denied: movement.settings is required' using errcode='42501';
  end if;
  return query select * from public.movement_legacy_reconcile_internal();
end $$;
revoke all on function public.movement_legacy_reconcile() from public,anon,authenticated,service_role;
grant execute on function public.movement_legacy_reconcile() to authenticated;

-- 4. The switch. Off (cutover) requires a clean reconciliation; on (rollback) is always allowed. Locks the settings
-- row first: settlement_add_payment share-locks it, so the reconciliation sees every committed legacy payment.
create function public.movement_legacy_cutover(p_enabled boolean, p_reason text, p_request_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); s public.movement_settings; v_reason text := nullif(btrim(p_reason),'');
  v_blocked bigint; v_result jsonb;
begin
  if not coalesce(public.has_permission('movement.settings'),false) then
    raise exception 'permission denied: movement.settings is required' using errcode='42501';
  end if;
  if p_enabled is null or v_reason is null or char_length(v_reason) > 1000
    or nullif(btrim(p_request_id),'') is null or char_length(p_request_id) > 1000 then
    raise exception 'invalid state, reason or request id' using errcode='22023';
  end if;
  select * into s from public.movement_settings for update;
  select new_value into v_result from public.audit_log
    where action = 'movement.legacy_cutover' and request_id = p_request_id order by created_at,id limit 1;
  if found then return v_result; end if;
  if s.legacy_payments_enabled = p_enabled then
    raise exception 'legacy payments are already %', case when p_enabled then 'enabled' else 'disabled' end
      using errcode='55000';
  end if;
  if not p_enabled then
    select count(*) into v_blocked from public.movement_legacy_reconcile_internal() r where not r.ok;
    if v_blocked > 0 then
      raise exception 'SAN-218: % campaign(s) do not reconcile; the cutover is blocked', v_blocked using errcode='55000';
    end if;
  end if;
  update public.movement_settings set legacy_payments_enabled = p_enabled,
      legacy_cutover_at = case when p_enabled then null else now() end,
      legacy_cutover_by = case when p_enabled then null else v_actor end,
      updated_by = v_actor;
  v_result := jsonb_build_object('legacy_payments_enabled',p_enabled);
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,'movement.legacy_cutover','movement_settings','true',
      jsonb_build_object('legacy_payments_enabled',s.legacy_payments_enabled),v_result,v_reason,p_request_id);
  return v_result;
end $$;
revoke all on function public.movement_legacy_cutover(boolean,text,text) from public,anon,authenticated,service_role;
grant execute on function public.movement_legacy_cutover(boolean,text,text) to authenticated;

-- settlement_add_payment (latest: 20270130000000) refuses once the legacy path is off. Nothing else changes.
create or replace function public.settlement_add_payment(p_settlement_id uuid, p_sale_id uuid, p_amount numeric, p_payment_method text, p_applications jsonb, p_payment_date date DEFAULT NULL::date, p_request_id text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.settlement_require_actor('payment.create');
  v_set public.settlements;
  v_sale public.sales;
  v_id uuid;
  v_sum numeric := 0;
  v_today date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
  x jsonb;
  v_installment uuid;
  v_applied numeric;
  v_legacy boolean;
begin
  -- SAN-218: the legacy path closes at the cutover. Share-locking the settings row serializes with
  -- movement_legacy_cutover, so no legacy payment can slip in after its reconciliation passed.
  select s.legacy_payments_enabled into v_legacy from public.movement_settings s for share;
  if not v_legacy then
    raise exception 'legacy payments are disabled: register the money as a received movement'
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  select * into v_set from public.settlements where id = p_settlement_id for update;
  if not found then
    raise exception 'settlement % not found', p_settlement_id using errcode = 'no_data_found';
  end if;
  if v_set.status <> 'open' then
    raise exception 'settlement must be open' using errcode = 'object_not_in_prerequisite_state';
  end if;
  if p_amount is null or p_amount <= 0 or p_amount = 'NaN'
    or p_payment_method not in ('cash', 'transfer') then
    raise exception 'invalid payment amount or method' using errcode = 'invalid_parameter_value';
  end if;
  select * into v_sale from public.sales where id = p_sale_id for share;
  if not found then
    raise exception 'sale % not found', p_sale_id using errcode = 'no_data_found';
  end if;
  if v_sale.campaign_id <> v_set.campaign_id
    or v_sale.collector_id <> v_set.collector_id
    or v_sale.status <> 'active' then
    raise exception 'sale must be active and belong to the settlement collector and campaign'
      using errcode = 'invalid_parameter_value';
  end if;
  if jsonb_typeof(p_applications) <> 'array' or jsonb_array_length(p_applications) = 0 then
    raise exception 'applications are required' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_date > v_today then
    raise exception 'payment date cannot be in the future' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_date < (v_sale.sold_at at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'payment date cannot be before the sale date' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.payments (
    campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount,
    payment_method, payment_date, status, created_by
  )
  values (
    v_set.campaign_id, p_sale_id, v_set.collector_id, v_sale.buyer_id, p_settlement_id,
    p_amount, p_payment_method, coalesce(p_payment_date, v_today), 'pending_in_settlement', v_actor
  )
  returning id into v_id;
  -- Lock installments in a stable order (by id) so concurrent adds cannot deadlock.
  for x in select value from jsonb_array_elements(p_applications) order by value ->> 'installment_id' loop
    begin
      v_installment := (x ->> 'installment_id')::uuid;
      v_applied := (x ->> 'amount_applied')::numeric;
    exception when others then
      raise exception 'invalid payment application' using errcode = 'invalid_parameter_value';
    end;
    if v_applied is null or v_applied <= 0 then
      raise exception 'application amount must be positive' using errcode = 'invalid_parameter_value';
    end if;
    insert into public.payment_installments (payment_id, installment_id, amount_applied)
    values (v_id, v_installment, v_applied);
    v_sum := v_sum + v_applied;
  end loop;
  if v_sum <> p_amount then
    raise exception 'payment applications must equal the payment amount'
      using errcode = 'invalid_parameter_value';
  end if;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'payment.add', 'payment', v_id::text,
    jsonb_build_object('settlement_id', p_settlement_id, 'amount', p_amount, 'method', p_payment_method, 'payment_date', coalesce(p_payment_date, v_today)), p_request_id);
  return v_id;
end $function$;
revoke all on function public.settlement_add_payment(uuid,uuid,numeric,text,jsonb,date,text) from public,anon,service_role;
grant execute on function public.settlement_add_payment(uuid,uuid,numeric,text,jsonb,date,text) to authenticated;

-- The backfill of the data present at deploy. Audited as one system row.
do $$
declare n integer := public.movement_backfill_legacy_internal(null);
begin
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,reason)
    values(null,'movement.legacy_backfill','movement_settings','true',jsonb_build_object('movements',n),
      'SAN-218 migration 20270164000000');
end $$;
