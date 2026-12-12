-- SAN-209: collector cash is received money. See docs/received-money-design.md 4.4.
-- The permission and admin/treasurer grants already exist in 20270146000000.
-- registered_at already has its server default, immutable guard and collector_cash CHECK (147).
-- Santi (#236): once the payment's settlement is closed, only admin overrides a cash eligibility date.
insert into public.permissions (code, description) values
  ('movement.override_eligibility_date_closed', 'Override the draw eligibility date of cash in a closed settlement.');
insert into public.role_permissions (role_id, permission_id)
select r.id, p.id from public.roles r join public.permissions p on p.code = 'movement.override_eligibility_date_closed'
where r.name = 'admin';
alter table public.received_movements add column collector_note text
  check (collector_note = btrim(collector_note) and char_length(collector_note) between 1 and 500);

-- Open/conflicting claims have no proposed allocation; matched claims reserve via their allocation.
create function public.portal_installment_claimed(p_installment_id uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce(sum((x->>'amount')::numeric),0)
  from public.movement_claims c cross join lateral jsonb_array_elements(c.installments) x
  join public.sales s on s.id=c.sale_id
  where (x->>'installment_id')::uuid=p_installment_id and c.status in ('open','conflict')
    and s.status in ('active','pending')
$$;
revoke all on function public.portal_installment_claimed(uuid) from public,anon,authenticated,service_role;

-- One own-scope reservation reader for installment summaries and the collection form.
-- false excludes pending_in_settlement: callers already subtract it in pending_amount.
create function public.portal_installment_pending(p_installment_id uuid, p_include_settlement boolean default true) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce((select sum(pi.amount_applied) from public.payment_installments pi
    join public.payments p on p.id=pi.payment_id where pi.installment_id=i.id
      and (p.status='draft' or (p_include_settlement and p.status='pending_in_settlement'))),0)
    + coalesce((select sum(a.amount) from public.movement_allocations a
      join public.received_movements m on m.id=a.movement_id
      where a.installment_id=i.id and a.status='proposed' and a.payment_id is null
        and m.collector_id=s.collector_id),0)
    + public.portal_installment_claimed(i.id)
  from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
  join public.sales s on s.id=pp.sale_id
  where i.id=p_installment_id and s.status in ('active','pending') and public.is_own_collector(s.collector_id)
$$;
revoke all on function public.portal_installment_pending(uuid,boolean) from public,anon,authenticated,service_role;

-- Latest database definition from 20270142000000_installment_status_facts_only.sql.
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
  v_items jsonb := '[]'::jsonb;
  v_result jsonb;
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
  -- Portal reservations of one sale are serialized (cash and transfer alike), so the remaining-balance check below
  -- sees every committed claim and proposal. Taken before any row lock; nobody takes it while holding rows.
  -- Direct movement_claim_submit callers outside the portal are not covered here (follow-up for the S1-9 owner).
  perform pg_advisory_xact_lock(hashtextextended('portal_sale_reserve:' || p_sale_id::text, 0));
  if p_amount is null or p_amount <= 0 or p_amount = 'NaN' or p_amount <> round(p_amount, 2)
    or p_amount >= 10000000000 or p_payment_method is null or p_payment_method not in ('cash', 'transfer') then
    raise exception 'invalid payment amount or method' using errcode = 'invalid_parameter_value';
  end if;
  -- Own sale only; a foreign or unknown sale answers exactly the same (not found).
  select * into v_sale from public.sales where id=p_sale_id and collector_id=v_collector;
  if found and p_payment_method='cash' then
    perform 1 from public.campaigns where id=v_sale.campaign_id for share;
    -- KEY SHARE still waits for movement_confirm/sale review (FOR UPDATE), but not for the no-key snapshot
    -- update in settlement_close, which already holds the installments this submission locks next.
    perform 1 from public.bonds where id=v_sale.bond_id for key share;
  end if;
  if p_payment_method='cash' then
    select * into v_sale from public.sales where id=p_sale_id and collector_id=v_collector for share;
  end if;
  if v_sale.id is null then
    raise exception 'sale % not found', p_sale_id using errcode = 'no_data_found';
  end if;
  if v_sale.status <> 'active' and not (p_allow_pending and v_sale.status = 'pending') then
    raise exception 'sale must be active' using errcode = 'invalid_parameter_value';
  end if;
  select status into v_campaign_status from public.campaigns where id = v_sale.campaign_id;
  if v_campaign_status is distinct from 'active' then
    raise exception 'campaign must be active' using errcode = 'invalid_parameter_value';
  end if;
  if jsonb_typeof(p_applications) is distinct from 'array' or jsonb_array_length(p_applications) = 0 then
    raise exception 'applications are required' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) <> count(distinct value->>'installment_id') from jsonb_array_elements(p_applications)) then
    raise exception 'duplicate installment' using errcode='22023';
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
  -- Cash uses the common internal ingest (155), retaining its event and audit trail.
  if p_payment_method='cash' then
    v_result := public.movement_ingest('collector_cash',gen_random_uuid()::text,p_amount,'ARS',
      coalesce(p_payment_date,v_today)::timestamp at time zone 'America/Argentina/Buenos_Aires',
      'date_only','in',null,null,null,null,
      jsonb_build_object('sale_id',p_sale_id,'applications',p_applications),
      '{}'::jsonb,'declared','cash',v_collector,v_actor,p_request_id);
    v_id := (v_result->>'movement_id')::uuid;
    update public.received_movements set collector_note=v_note where id=v_id;
  end if;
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
    -- Confirm locks campaign -> bond -> sale -> installments. Take KEY SHARE on the bond
    -- before the sale above, so submit never holds sale SHARE while confirm waits on it.
    if p_payment_method='cash' then
      perform 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
        where i.id=v_installment and pp.sale_id=p_sale_id and pp.status='active' for update of i;
    else
      perform 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
        where i.id=v_installment and pp.sale_id=p_sale_id and pp.status='active';
    end if;
    if not found then raise exception 'installment must belong to the payment sale active plan' using errcode='23514'; end if;
    if v_applied > public.movement_installment_open(v_installment) - public.portal_installment_claimed(v_installment) then
      raise exception 'payment applications exceed installment amount' using errcode='23514';
    end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('installment_id',v_installment,'amount',v_applied));
    if p_payment_method='cash' then
      insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by)
      select v_id,'installment',p_sale_id,i.id,i.payment_plan_id,v_applied,'proposed','manual',v_actor
      from public.installments i where i.id=v_installment;
    end if;
    v_sum := v_sum + v_applied;
  end loop;
  if v_sum <> p_amount then
    raise exception 'payment applications must equal the payment amount' using errcode = 'invalid_parameter_value';
  end if;
  if p_payment_method='transfer' then
    -- S1-9 accepts a date/amount claim without an operation number.
    v_result := public.movement_claim_submit(p_sale_id,v_items,null,p_amount,
      coalesce(p_payment_date,v_today)::timestamp at time zone 'America/Argentina/Buenos_Aires',coalesce(p_request_id,gen_random_uuid()::text));
    v_id := (v_result->>'claim_id')::uuid;
  end if;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'payment.collector_submit', case when p_payment_method='cash' then 'received_movement' else 'movement_claim' end, v_id::text,
    jsonb_build_object('sale_id', p_sale_id, 'collector_id', v_collector, 'amount', p_amount,
                       'collector_note', v_note, 'method', p_payment_method, 'status', case when p_payment_method='cash' then 'identified' else v_result->>'status' end, 'payment_date', coalesce(p_payment_date, v_today)), p_request_id);
  return v_id;
end $function$
;

-- Latest database definition from 20270142000000_installment_status_facts_only.sql.
CREATE OR REPLACE FUNCTION public.portal_own_installments(p_sale_ids uuid[] DEFAULT NULL::uuid[])
 RETURNS TABLE(sale_id uuid, installment_id uuid, installment_number integer, due_date date, amount numeric, status text, confirmed_amount numeric, pending_amount numeric, balance numeric, stored_status text, is_overdue boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
           public.portal_installment_pending(i.id) as pending,
           max(p.payment_date) filter (where p.status = 'confirmed') as last_paid
    from public.payment_installments pi
    join public.payments p on p.id = pi.payment_id
    where pi.installment_id = i.id
  ) a on true
  where s.status = 'active' and public.is_own_collector(s.collector_id) and (p_sale_ids is null or s.id = any(p_sale_ids));
$function$
;

-- Latest database definition from 20270119000000_collector_payment_submit.sql.
CREATE OR REPLACE FUNCTION public.portal_my_sale_reserved(p_sale_id uuid)
 RETURNS TABLE(installment_id uuid, submitted_amount numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform public.portal_require_sale_view_own();
  return query
  select i.id, public.portal_installment_pending(i.id,false)
  from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
  join public.sales s on s.id=pp.sale_id
  where s.id=p_sale_id and s.status in ('active','pending') and pp.status='active'
    and public.is_own_collector(s.collector_id) and public.portal_installment_pending(i.id,false)>0
  order by i.id;
end $function$
;

create function public.portal_cash_status(p_movement_id uuid, p_sale_id uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case when m.status in ('not_applicable','returned','reverted') then 'annulled'
    when exists (select 1 from public.payments p where p.received_movement_id=m.id and p.sale_id=p_sale_id
      and p.status='confirmed' and p.settlement_id is not null and p.rendered_at is null) then 'pending_in_settlement'
    when exists (select 1 from public.payments p where p.received_movement_id=m.id and p.sale_id=p_sale_id
      and p.status='confirmed') then 'confirmed' else 'draft' end
  from public.received_movements m where m.id=p_movement_id
$$;
revoke all on function public.portal_cash_status(uuid,uuid) from public,anon,authenticated,service_role;

-- Latest database definition from 20270119000000_collector_payment_submit.sql.
CREATE OR REPLACE FUNCTION public.portal_my_sale_submissions(p_sale_id uuid)
 RETURNS TABLE(payment_id uuid, payment_date date, amount numeric, payment_method text, status text, rejection_reason text, note text, created_at timestamp with time zone, installment_numbers integer[])
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform public.portal_require_sale_view_own();
  return query
  select q.* from (
  select p.id, p.payment_date, p.amount, p.payment_method, p.status, p.annulment_reason, p.collector_note, p.created_at,
         coalesce((select array_agg(i.installment_number order by i.installment_number)
                   from public.payment_installments pi join public.installments i on i.id = pi.installment_id
                   where pi.payment_id = p.id), '{}'::integer[])
  from public.payments p
  join public.sales s on s.id = p.sale_id
  where p.sale_id = p_sale_id and public.is_own_collector(s.collector_id) and p.submitted_by_collector
  union all
  select coalesce((select p.id from public.payments p where p.received_movement_id=m.id and p.sale_id=p_sale_id and p.status='confirmed' order by p.id limit 1),m.id),(m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date,
    coalesce(sum(a.amount) filter (where a.status in ('proposed','applied')),m.gross_amount),m.method,public.portal_cash_status(m.id,p_sale_id),
    (select d.reason from public.movement_allocations d where d.movement_id=m.id
      and d.kind='not_applicable' and d.status in ('proposed','applied') order by d.identified_at,d.id limit 1),
    m.collector_note,m.created_at,coalesce(
      array_agg(distinct i.installment_number order by i.installment_number) filter (where a.status in ('proposed','applied')),
      array_agg(distinct i.installment_number order by i.installment_number))
  from public.received_movements m join public.movement_allocations a on a.movement_id=m.id and a.kind='installment'
  join public.installments i on i.id=a.installment_id join public.sales s on s.id=a.sale_id
  where s.id=p_sale_id and public.is_own_collector(s.collector_id) and m.source='collector_cash'
    and m.collector_id=s.collector_id
  group by m.id
  -- Released rows never add up (a release and a new allocation would count twice). With nothing live on this sale,
  -- the declaration stays listed only while it is not live on another sale (reassigned money shows there).
  having bool_or(a.status in ('proposed','applied')) or not exists (select 1 from public.movement_allocations o
    where o.movement_id=m.id and o.kind='installment' and o.status in ('proposed','applied') and o.sale_id<>p_sale_id)
  union all
  select c.id,(c.claimed_paid_at at time zone 'America/Argentina/Buenos_Aires')::date,
    c.claimed_amount,'transfer',case when c.status in ('withdrawn','expired') then 'annulled'
      when c.status='matched' and exists (select 1 from public.payments p where p.received_movement_id=c.movement_id
        and p.sale_id=c.sale_id and p.status='confirmed') then 'confirmed' else 'draft' end,
    c.status_reason,(select al.new_value->>'collector_note' from public.audit_log al
      where al.entity_type='movement_claim' and al.entity_id=c.id::text and al.action='payment.collector_submit'
      order by al.created_at,al.id limit 1),c.created_at,
    array(select i.installment_number from jsonb_array_elements(c.installments) x
      join public.installments i on i.id=(x->>'installment_id')::uuid order by i.installment_number)
  from public.movement_claims c where c.sale_id=p_sale_id and public.is_own_collector(c.collector_id)
  ) q order by q.created_at desc,q.id;
end $function$
;

-- Latest database definition from 20270153000000_settlement_confirmed_payments.sql.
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
  if not exists (select 1 from public.payments where settlement_id = p_settlement_id and status in ('pending_in_settlement', 'confirmed')) then
    raise exception 'settlement has no attached payments' using errcode = 'object_not_in_prerequisite_state';
  end if;
  perform p.id from public.payments p
    where p.settlement_id = p_settlement_id and p.status in ('pending_in_settlement', 'confirmed')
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
  v_unprocessed := v_unprocessed + (select count(*) from public.received_movements m
    where m.campaign_id=v_set.campaign_id and m.collector_id=v_set.collector_id
      and m.source='collector_cash' and (m.status in ('unidentified','identified')
        or (m.status='partially_applied' and exists (select 1 from public.movement_allocations a where a.movement_id=m.id
          and a.kind='installment' and a.status='proposed'))));
  -- A cash declaration blocks until it is confirmed or disposed, also after its only proposal was released
  -- (unidentified). A partially applied movement without proposals is a later tranche (S1-7) and does not block.
  if v_unprocessed > 0 then
    raise exception 'settlement has % unprocessed collector payments', v_unprocessed
      using errcode = 'FF156', detail = v_unprocessed::text,
        hint = 'include each submitted payment in the settlement or reject it before closing';
  end if;
  select * into v_tot from public.settlement_totals(p_settlement_id);
  update public.payments set status = 'confirmed', rendered_at = now()
    where settlement_id = p_settlement_id and status = 'pending_in_settlement';
  update public.payments set rendered_at = now()
    where settlement_id = p_settlement_id and status = 'confirmed' and rendered_at is null;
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
end $function$
;

-- Latest database definition from 20270128000000_settlement_close_blocks_unprocessed_drafts.sql.
CREATE OR REPLACE FUNCTION public.dashboard_submitted_payments(p_campaign_id uuid)
 RETURNS TABLE(collector_id uuid, collector_name text, payment_count bigint, total_amount numeric, open_settlement_id uuid)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform public.report_require_operational(p_campaign_id);
  return query
  select p.collector_id, c.display_name, count(*), sum(p.amount),
    (select s.id from public.settlements s
      where s.campaign_id = p_campaign_id and s.collector_id = p.collector_id and s.status = 'open'
      order by s.opened_at, s.id limit 1)
  from (
    select p.collector_id,p.amount from public.payments p
      where p.campaign_id=p_campaign_id and p.status='draft' and p.submitted_by_collector
    union all
    -- The same unresolved cash declarations that block settlement_close (FF156); amount = what is still open.
    select m.collector_id,m.gross_amount-coalesce((select sum(a.amount) from public.movement_allocations a
        where a.movement_id=m.id and (a.status='applied' or (a.kind<>'installment' and a.status='proposed'))),0)
      from public.received_movements m
      where m.campaign_id=p_campaign_id and m.source='collector_cash'
        and (m.status in ('unidentified','identified') or (m.status='partially_applied' and exists (
          select 1 from public.movement_allocations a where a.movement_id=m.id and a.kind='installment' and a.status='proposed')))
  ) p
  join public.collectors c on c.id = p.collector_id
  group by p.collector_id, c.display_name
  order by c.display_name, p.collector_id;
end $function$
;

-- Latest database definition of movement_dispose from 20270149000000_movement_allocations_rpc.sql, split in two:
-- the internal body has no permission check, so rejecting a pending sale (sale.create) can discard its declared
-- cash without movement.reject (Santi, #236). The public RPC keeps requiring movement.reject.
create function public.movement_dispose_internal(p_movement_id uuid, p_kind text, p_amount numeric, p_reason text, p_refund_reference text, p_request_id text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare m public.received_movements; a public.movement_allocations; v_actor uuid := public.current_profile_id();
  v_reason text := nullif(btrim(p_reason),''); v_ref text := nullif(btrim(p_refund_reference),''); v_amount numeric; v_allocation uuid; v_existing uuid;
begin
  if p_kind is null or p_kind not in ('return','not_applicable') or v_reason is null or length(v_reason)>1000
     or length(v_ref)>1000 or (p_kind='return' and v_ref is null)
     or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid disposition' using errcode='22023';
  end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  if m.source='collector_cash' and p_kind='not_applicable' then
    select entity_id::uuid into v_existing from public.audit_log
      where action='movement.not_applicable' and request_id=p_request_id and actor_user_id=v_actor
        and new_value->>'movement_id'=p_movement_id::text order by created_at,id limit 1;
    if found then return v_existing; end if;
    if m.status in ('not_applicable','returned','reverted') then
      raise exception 'cash declaration has already been processed' using errcode='55000';
    end if;
    if exists (select 1 from public.movement_allocations where movement_id=m.id and status='applied') then
      raise exception 'confirmed cash requires an audited correction' using errcode='55000';
    end if;
    if p_amount is not null and p_amount<>m.gross_amount then
      raise exception 'declared cash rejection must dispose the whole amount' using errcode='22023';
    end if;
    perform 1 from public.installments where id in (select installment_id from public.movement_allocations
      where movement_id=m.id and kind='installment' and status='proposed') order by id for update;
    for v_allocation in select id from public.movement_allocations
      where movement_id=m.id and kind='installment' and status='proposed' order by installment_id,id loop
      perform public.movement_allocation_release(v_allocation,v_reason,p_request_id);
    end loop;
  end if;
  if m.needs_review or m.status='reverted' then raise exception 'movement cannot be disposed' using errcode='22023'; end if;
  select coalesce(p_amount,m.gross_amount-coalesce(sum(amount) filter(where status in ('proposed','applied')),0)) into v_amount
    from public.movement_allocations where movement_id=p_movement_id;
  if v_amount is null or v_amount <= 0 or v_amount = 'NaN'::numeric or v_amount >= 10000000000 or v_amount <> round(v_amount,2) then
    raise exception 'invalid amount' using errcode='22023';
  end if;
  insert into public.movement_allocations(movement_id,kind,amount,status,method,identified_by,reason,refund_reference)
    values(p_movement_id,p_kind,v_amount,'proposed','manual',v_actor,v_reason,v_ref) returning * into a;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,reason,request_id)
    values(v_actor,case when p_kind='return' then 'movement.return' else 'movement.not_applicable' end,'movement_allocation',a.id::text,to_jsonb(a),v_reason,p_request_id);
  return a.id;
end $function$
;
revoke all on function public.movement_dispose_internal(uuid,text,numeric,text,text,text) from public,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.movement_dispose(p_movement_id uuid, p_kind text, p_amount numeric, p_reason text, p_refund_reference text, p_request_id text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not coalesce(public.has_permission('movement.reject'),false) then raise exception 'permission denied: movement.reject is required' using errcode='42501'; end if;
  return public.movement_dispose_internal(p_movement_id,p_kind,p_amount,p_reason,p_refund_reference,p_request_id);
end $function$
;

-- Latest database definition from 20270134000000_portal_sale_submit.sql.
CREATE OR REPLACE FUNCTION public.sale_review_internal(p_sale_id uuid, p_reject boolean, p_reason text, p_request_id text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := public.bond_require_actor('sale.create');
  v_sale public.sales;
  v_bond public.bonds;
  v_movement uuid;
  v_claim public.movement_claims;
  v_reason text := nullif(btrim(p_reason),'');
begin
  select * into v_sale from public.sales where id=p_sale_id;
  if not found then raise exception 'sale not found' using errcode='no_data_found'; end if;
  if p_reject then
    -- Match movement_confirm's movement -> campaign -> bond -> sale order, and the claim flows' movement -> claim
    -- order: lock the cash movements and the movements of matched/conflict claims first, then the sale's claims.
    perform 1 from public.received_movements m where (m.source='collector_cash' and exists (
      select 1 from public.movement_allocations a where a.movement_id=m.id and a.sale_id=p_sale_id
        and a.kind='installment' and a.status='proposed'))
      or m.id in (select c.movement_id from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict'))
      order by m.id for update;
    perform 1 from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('open','matched','conflict') order by c.id for update;
    -- A claim matched between the read above and its lock: its movement is locked now (claims can no longer change).
    perform 1 from public.received_movements m
      where m.id in (select c.movement_id from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict'))
      order by m.id for update;
  end if;
  perform 1 from public.campaigns where id=v_sale.campaign_id for share;
  select * into v_bond from public.bonds where id=v_sale.bond_id for update;
  select * into v_sale from public.sales where id=p_sale_id for update;
  if v_sale.status <> 'pending' then raise exception 'sale must be pending' using errcode='object_not_in_prerequisite_state'; end if;
  if p_reject and (v_reason is null or char_length(v_reason)>1000) then
    raise exception 'a rejection reason (up to 1000 characters) is required' using errcode='invalid_parameter_value';
  end if;
  if not p_reject and not exists (select 1 from public.campaigns where id=v_sale.campaign_id and status='active') then
    raise exception 'campaign must be active' using errcode='object_not_in_prerequisite_state';
  end if;
  if v_bond.commercial_status<>'delivered_to_collector' or v_bond.current_collector_id<>v_sale.collector_id then
    raise exception 'bond reservation is inconsistent' using errcode='object_not_in_prerequisite_state';
  end if;
  perform set_config('app.sale_review',p_sale_id::text,true);
  update public.sales set status=case when p_reject then 'rejected' else 'active' end,
    rejection_reason=case when p_reject then v_reason else null end, reviewed_by=v_actor,reviewed_at=now()
    where id=p_sale_id;
  if p_reject then
    -- No collection may have left draft while the sale was pending: attach confirms atomically.
    if exists (select 1 from public.payments where sale_id=p_sale_id and status not in ('draft','annulled')) then
      raise exception 'pending sale has a non-draft payment' using errcode='object_not_in_prerequisite_state';
    end if;
    with rejected as (
      update public.payments set status='annulled',annulled_by=v_actor,annulled_at=now(),annulment_reason=v_reason
      where sale_id=p_sale_id and status='draft' and submitted_by_collector returning *
    ) insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
      select v_actor,'payment.collector_reject','payment',id::text,jsonb_build_object('status','draft'),
        jsonb_build_object('status','annulled','sale_id',p_sale_id,'campaign_id',campaign_id),v_reason,p_request_id from rejected;
    for v_movement in select m.id from public.received_movements m where m.source='collector_cash'
      and exists (select 1 from public.movement_allocations a where a.movement_id=m.id and a.sale_id=p_sale_id
        and a.kind='installment' and a.status='proposed') order by m.id loop
      perform public.movement_dispose_internal(v_movement,'not_applicable',null,v_reason,null,p_request_id);
    end loop;
    -- Initial transfer claims close with the rejected sale; they never create a payment here.
    for v_movement in select c.id from public.movement_claims c where c.sale_id=p_sale_id and c.status='open' order by c.id loop
      perform public.movement_claim_expire(v_movement,v_reason,p_request_id);
    end loop;
    -- A claim already matched (or in conflict) is withdrawn like movement_claim_withdraw does: its proposals are released
    -- and the bank movement goes back to unidentified for re-identification. The money is real; it is never disposed.
    for v_claim in select * from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict') order by c.id loop
      update public.movement_allocations set status='released',released_by=v_actor,released_at=now(),release_reason=v_reason
        where movement_id=v_claim.movement_id and sale_id=p_sale_id and status='proposed' and payment_id is null
          and method in ('collector_claim','collector_claim_window');
      update public.movement_claims set status='withdrawn',status_reason=v_reason,closed_by=v_actor,closed_at=now() where id=v_claim.id;
      insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
        values(v_actor,'movement_claim.withdraw','movement_claim',v_claim.id::text,to_jsonb(v_claim),
          (select to_jsonb(x) from public.movement_claims x where x.id=v_claim.id),v_reason,p_request_id);
    end loop;
    -- Keeping the immutable schedule as history is safe: every debt report requires an active sale.
    update public.payment_plans set status='annulled' where sale_id=p_sale_id and status='active';
  else
    update public.bonds set commercial_status='sold',current_buyer_id=v_sale.buyer_id,financial_status_snapshot='no_payments'
      where id=v_sale.bond_id;
    insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
      values(v_actor,'sale.collector_confirm','bond',v_sale.bond_id::text,to_jsonb(v_bond),
        jsonb_build_object('commercial_status','sold','current_buyer_id',v_sale.buyer_id,'campaign_id',v_sale.campaign_id),p_request_id);
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,case when p_reject then 'sale.collector_reject' else 'sale.collector_confirm' end,'sale',p_sale_id::text,
      to_jsonb(v_sale),jsonb_build_object('status',case when p_reject then 'rejected' else 'active' end,
        'campaign_id',v_sale.campaign_id,'reviewed_by',v_actor),case when p_reject then v_reason else null end,p_request_id);
end $function$
;

-- Latest database definition from 20270134000000_portal_sale_submit.sql. The global order is movement -> payments:
-- lock the sale's cash movements and claim movements (as sale_review_internal does) before its payments.
CREATE OR REPLACE FUNCTION public.sale_reject_collector_submission(p_sale_id uuid, p_reason text, p_request_id text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  perform public.bond_require_actor('sale.create');
  perform 1 from public.received_movements m where (m.source='collector_cash' and exists (
    select 1 from public.movement_allocations a where a.movement_id=m.id and a.sale_id=p_sale_id
      and a.kind='installment' and a.status='proposed'))
    or m.id in (select c.movement_id from public.movement_claims c where c.sale_id=p_sale_id and c.status in ('matched','conflict'))
    order by m.id for update;
  perform id from public.payments where sale_id=p_sale_id order by id for update;
  perform public.sale_review_internal(p_sale_id,true,p_reason,p_request_id);
end $function$
;

create function public.payment_override_eligibility_date(p_payment_id uuid,p_new_date date,p_reason text,p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id(); p public.payments; m public.received_movements;
  v_reason text := nullif(btrim(p_reason),''); v_old date; v_flag text; v_result jsonb;
  d public.draws; r public.draw_rosters; v_stale uuid[] := '{}'; v_settlement uuid; v_settlement_status text;
begin
  if not coalesce(public.has_permission('movement.override_eligibility_date'),false) then
    raise exception 'permission denied: movement.override_eligibility_date is required' using errcode='42501';
  end if;
  if v_reason is null or char_length(v_reason)>1000 or p_new_date is null
    or nullif(btrim(p_request_id),'') is null or p_request_id<>btrim(p_request_id) or char_length(p_request_id)>1000 then
    raise exception 'invalid reason, date or request id' using errcode='22023';
  end if;
  -- Settlement -> payment order: share-lock the payment's settlement first, so it cannot close meanwhile.
  select settlement_id into v_settlement from public.payments where id=p_payment_id;
  if v_settlement is not null then
    select status into v_settlement_status from public.settlements where id=v_settlement for share;
  end if;
  select * into p from public.payments where id=p_payment_id for update;
  if not found then raise exception 'payment not found' using errcode='P0002'; end if;
  if p.settlement_id is distinct from v_settlement then
    raise exception 'payment settlement changed, retry' using errcode='40001';
  end if;
  select new_value into v_result from public.audit_log where action='payment.override_eligibility_date'
    and entity_id=p_payment_id::text and request_id=p_request_id order by created_at,id limit 1;
  if found then return v_result; end if;
  select * into m from public.received_movements where id=p.received_movement_id;
  if m.id is null or m.source<>'collector_cash' or p.payment_method<>'cash' or p.status<>'confirmed' then
    raise exception 'only confirmed collector cash has an eligibility override' using errcode='55000';
  end if;
  -- Santi (#236): while the settlement is open the current permission applies; once closed, only admin.
  if v_settlement_status in ('closed','corrected')
    and not coalesce(public.has_permission('movement.override_eligibility_date_closed'),false) then
    raise exception 'permission denied: only an admin can override cash in a closed settlement' using errcode='42501';
  end if;
  if p_new_date<p.payment_date or p_new_date>(m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date then
    raise exception 'eligibility date must be between declaration and registration' using errcode='22023';
  end if;
  v_old := coalesce(p.counts_from_date,p.payment_date);
  -- Payment -> draws -> rosters. SHARE excludes concurrent generation and freezing.
  -- A cutoff at the earlier day changes inclusion; a cutoff at the later day does not.
  for d in select * from public.draws where campaign_id=p.campaign_id
    and (payment_cutoff_at at time zone 'America/Argentina/Buenos_Aires')::date >= least(v_old,p_new_date)
    and (payment_cutoff_at at time zone 'America/Argentina/Buenos_Aires')::date < greatest(v_old,p_new_date)
    order by id for share loop
    for r in select * from public.draw_rosters where draw_id=d.id and status in ('generated','frozen') order by id for share loop
      if r.status='frozen' then
        raise exception 'an affected draw has a frozen roster' using errcode='55000';
      end if;
      v_stale := array_append(v_stale,d.id);
    end loop;
  end loop;
  v_flag := current_setting('app.eligibility_override',true);
  perform set_config('app.eligibility_override','on',true);
  update public.payments set counts_from_date=p_new_date,counts_from_date_overridden=true where id=p.id;
  perform set_config('app.eligibility_override',coalesce(v_flag,''),true);
  v_result := jsonb_build_object('payment_id',p.id,'campaign_id',p.campaign_id,'counts_from_date',p_new_date,
    'counts_from_date_overridden',true,'stale_draw_ids',to_jsonb(v_stale));
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,'payment.override_eligibility_date','payment',p.id::text,
      jsonb_build_object('counts_from_date',v_old,'counts_from_date_overridden',p.counts_from_date_overridden),
      v_result,v_reason,p_request_id);
  if cardinality(v_stale)>0 then
    raise warning 'SAN-182: regenerate affected draw rosters' using detail=v_stale::text;
  end if;
  return v_result;
end $$;
revoke all on function public.payment_override_eligibility_date(uuid,date,text,text) from public,anon,authenticated,service_role;
grant execute on function public.payment_override_eligibility_date(uuid,date,text,text) to authenticated;

create function public.payment_eligibility_date_changes(p_campaign_id uuid default null)
returns table(change_id uuid,payment_id uuid,campaign_id uuid,bond_numbers integer[],number_digits integer,
  collector_id uuid,collector_name text,old_date date,new_date date,reason text,actor_id uuid,actor_name text,changed_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view'),false) then
    raise exception 'permission denied: movement.view is required' using errcode='42501';
  end if;
  return query select a.id,p.id,p.campaign_id,
    array(select bn.number_value from public.bond_numbers bn where bn.bond_id=s.bond_id and bn.number_kind='base' order by bn.number_value),
    ca.number_digits,c.id,c.display_name,(a.old_value->>'counts_from_date')::date,
    (a.new_value->>'counts_from_date')::date,a.reason,a.actor_user_id,pr.full_name,a.created_at
  from public.audit_log a join public.payments p on p.id::text=a.entity_id
  join public.sales s on s.id=p.sale_id join public.campaigns ca on ca.id=p.campaign_id
  join public.collectors c on c.id=p.collector_id left join public.profiles pr on pr.id=a.actor_user_id
  where a.action='payment.override_eligibility_date' and a.entity_type='payment'
    and (p_campaign_id is null or p.campaign_id=p_campaign_id)
  order by a.created_at desc,a.id;
end $$;
revoke all on function public.payment_eligibility_date_changes(uuid) from public,anon,authenticated,service_role;
grant execute on function public.payment_eligibility_date_changes(uuid) to authenticated;

create function public.movement_cash_overdue_days() returns integer language sql immutable set search_path = '' as $$ select 30 $$;
revoke all on function public.movement_cash_overdue_days() from public,anon,authenticated,service_role;

-- Shared data shape, no payer or buyer data. One movement row includes all its bond numbers.
create function public.movement_cash_custody_rows()
returns table(movement_id uuid,campaign_id uuid,collector_id uuid,collector_name text,amount numeric,
  declared_date date,registered_at timestamptz,days_held integer,status text,bond_numbers integer[],number_digits integer,overdue boolean)
language sql stable security definer set search_path = '' as $$
  select m.id,m.campaign_id,m.collector_id,c.display_name,m.gross_amount,
    (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date,m.registered_at,
    (now() at time zone 'America/Argentina/Buenos_Aires')::date-(m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date,
    case when exists(select 1 from public.movement_allocations a where a.movement_id=m.id and a.status='applied') then 'Confirmado' else 'Enviado' end,
    array(select distinct bn.number_value from public.movement_allocations a
      join public.sales s on s.id=a.sale_id join public.bond_numbers bn on bn.bond_id=s.bond_id and bn.number_kind='base'
      where a.movement_id=m.id and a.kind='installment' and a.status in ('proposed','applied') order by bn.number_value),ca.number_digits,
    (now() at time zone 'America/Argentina/Buenos_Aires')::date-(m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date > public.movement_cash_overdue_days()
  from public.received_movements m join public.collectors c on c.id=m.collector_id
  join public.campaigns ca on ca.id=m.campaign_id
  where m.custody='collector' and m.status not in ('reverted','not_applicable','returned')
$$;
revoke all on function public.movement_cash_custody_rows() from public,anon,authenticated,service_role;

create function public.portal_my_cash_in_custody()
returns table(movement_id uuid,campaign_id uuid,amount numeric,declared_date date,registered_at timestamptz,
  days_held integer,status text,bond_numbers integer[],number_digits integer,overdue boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view_own'),false) then
    raise exception 'permission denied: movement.view_own is required' using errcode='42501';
  end if;
  return query select c.movement_id,c.campaign_id,c.amount,c.declared_date,c.registered_at,c.days_held,c.status,c.bond_numbers,c.number_digits,c.overdue
  from public.movement_cash_custody_rows() c where public.is_own_collector(c.collector_id)
  order by c.registered_at,c.movement_id;
end $$;
revoke all on function public.portal_my_cash_in_custody() from public,anon,authenticated,service_role;
grant execute on function public.portal_my_cash_in_custody() to authenticated;

create function public.movement_cash_in_custody(p_campaign_id uuid default null,p_collector_id uuid default null)
returns table(movement_id uuid,campaign_id uuid,collector_id uuid,collector_name text,amount numeric,declared_date date,
  registered_at timestamptz,days_held integer,status text,bond_numbers integer[],number_digits integer,overdue boolean)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('movement.view'),false) then
    raise exception 'permission denied: movement.view is required' using errcode='42501';
  end if;
  return query select c.* from public.movement_cash_custody_rows() c
  where (p_campaign_id is null or c.campaign_id=p_campaign_id) and (p_collector_id is null or c.collector_id=p_collector_id)
  order by c.registered_at,c.movement_id;
end $$;
revoke all on function public.movement_cash_in_custody(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.movement_cash_in_custody(uuid,uuid) to authenticated;

-- Replacements retain their exact previous ACLs; spell them out for review.
revoke all on function public.portal_payment_submit_internal(uuid,numeric,text,jsonb,date,text,text,boolean),
  public.portal_own_installments(uuid[]),public.sale_review_internal(uuid,boolean,text,text)
  from public,anon,authenticated,service_role;
revoke all on function public.portal_my_sale_reserved(uuid),public.portal_my_sale_submissions(uuid),
  public.dashboard_submitted_payments(uuid),public.settlement_close(uuid,text),public.movement_dispose(uuid,text,numeric,text,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.portal_my_sale_reserved(uuid),public.portal_my_sale_submissions(uuid),
  public.dashboard_submitted_payments(uuid),public.settlement_close(uuid,text),public.movement_dispose(uuid,text,numeric,text,text,text)
  to authenticated;
