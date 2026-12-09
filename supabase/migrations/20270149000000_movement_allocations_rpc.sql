-- SAN-206: release proposals and clear ingestion conflicts.
create function public.movement_allocation_release(p_allocation_id uuid, p_reason text, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id();
  v_movement uuid;
  v_old public.movement_allocations;
  v_new public.movement_allocations;
  v_reason text := nullif(btrim(p_reason), '');
begin
  if not coalesce(public.has_permission('movement.identify'), false) then
    raise exception 'permission denied: movement.identify is required' using errcode = '42501';
  end if;
  if v_reason is null or length(v_reason) > 1000 or nullif(btrim(p_request_id), '') is null
     or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid reason or request id' using errcode = '22023';
  end if;
  select movement_id into v_movement from public.movement_allocations where id = p_allocation_id;
  if v_movement is null then raise exception 'allocation not found' using errcode = 'P0002'; end if;
  perform 1 from public.received_movements where id = v_movement for update;
  select * into strict v_old from public.movement_allocations where id = p_allocation_id;
  if v_old.status not in ('suggested', 'proposed') then
    raise exception 'allocation cannot be released' using errcode = '22023';
  end if;
  -- Returns and not-applicable dispositions are treasury decisions: undoing one needs movement.reject.
  if v_old.kind <> 'installment' and not coalesce(public.has_permission('movement.reject'), false) then
    raise exception 'permission denied: movement.reject is required' using errcode = '42501';
  end if;
  if v_old.installment_id is not null then
    perform 1 from public.installments where id = v_old.installment_id for update;
  end if;
  update public.movement_allocations set status = 'released', released_by = v_actor,
    released_at = now(), release_reason = v_reason where id = p_allocation_id returning * into v_new;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values(v_actor,'movement.release','movement_allocation',p_allocation_id::text,to_jsonb(v_old),to_jsonb(v_new),v_reason,p_request_id);
end $$;

create function public.movement_review_clear(p_movement_id uuid, p_reason text, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.current_profile_id();
  v_old public.received_movements;
  v_new public.received_movements;
  v_reason text := nullif(btrim(p_reason), '');
begin
  if not coalesce(public.has_permission('movement.identify'), false) then
    raise exception 'permission denied: movement.identify is required' using errcode = '42501';
  end if;
  if v_reason is null or length(v_reason) > 1000 or nullif(btrim(p_request_id), '') is null
     or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid reason or request id' using errcode = '22023';
  end if;
  select * into v_old from public.received_movements where id = p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode = 'P0002'; end if;
  if not v_old.needs_review then raise exception 'movement does not require review' using errcode = '22023'; end if;
  update public.received_movements set needs_review = false, review_reason = null
    where id = p_movement_id returning * into v_new;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values(v_actor,'movement.review_clear','received_movement',p_movement_id::text,to_jsonb(v_old),to_jsonb(v_new),v_reason,p_request_id);
end $$;
revoke all on function public.movement_allocation_release(uuid,text,text), public.movement_review_clear(uuid,text,text) from public, anon, authenticated, service_role;
grant execute on function public.movement_allocation_release(uuid,text,text), public.movement_review_clear(uuid,text,text) to authenticated;

-- Called only while the installment is locked by the caller.
create function public.movement_installment_open(p_installment_id uuid) returns numeric
language sql security definer set search_path = '' stable as $$
  select i.amount
    - coalesce((select sum(pi.amount_applied) from public.payment_installments pi
        join public.payments p on p.id = pi.payment_id
        where pi.installment_id = i.id and p.status not in ('annulled','adjusted')),0)
    - coalesce((select sum(a.amount) from public.movement_allocations a
        where a.installment_id = i.id and a.status = 'proposed' and a.payment_id is null),0)
  from public.installments i where i.id = p_installment_id
$$;
revoke all on function public.movement_installment_open(uuid) from public, anon, authenticated, service_role;

create function public.movement_allocate(p_movement_id uuid, p_sale_id uuid, p_items jsonb, p_request_id text)
returns void language plpgsql security definer set search_path = '' as $$
declare
  m public.received_movements; s public.sales; i public.installments; item jsonb;
  v_actor uuid := public.current_profile_id(); v_amount numeric; v_id uuid; v_rows jsonb := '[]'::jsonb; a public.movement_allocations;
begin
  if not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: movement.identify is required' using errcode = '42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000
     or jsonb_typeof(p_items) is distinct from 'array' then
    raise exception 'invalid request' using errcode = '22023';
  end if;
  if jsonb_array_length(p_items) = 0 then raise exception 'items required' using errcode = '22023'; end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
  if m.needs_review or m.status in ('confirmed','not_applicable','returned','reverted') then
    raise exception 'movement cannot be allocated' using errcode='22023';
  end if;
  select * into s from public.sales where id=p_sale_id;
  if not found or s.status not in ('active','pending') then raise exception 'invalid sale' using errcode='22023'; end if;
  -- Validate before casts and lock all referenced installments in UUID order.
  for item in select value from jsonb_array_elements(p_items) loop
    begin
      if jsonb_typeof(item) <> 'object' or jsonb_typeof(item->'installment_id') <> 'string'
        or jsonb_typeof(item->'amount') <> 'number' then raise exception 'invalid item'; end if;
      v_id := (item->>'installment_id')::uuid; v_amount := (item->>'amount')::numeric;
      if v_id is null or v_amount is null or v_amount <= 0 or v_amount >= 10000000000
         or v_amount <> round(v_amount,2) then raise exception 'invalid item'; end if;
    exception when others then raise exception 'invalid item' using errcode='22023'; end;
  end loop;
  if (select count(*) <> count(distinct (value->>'installment_id')::uuid) from jsonb_array_elements(p_items)) then
    raise exception 'duplicate installment' using errcode='22023';
  end if;
  perform 1 from public.installments where id in (select (value->>'installment_id')::uuid from jsonb_array_elements(p_items)) order by id for update;
  for item in select value from jsonb_array_elements(p_items) loop
    v_id := (item->>'installment_id')::uuid; v_amount := (item->>'amount')::numeric;
    select ins.* into i from public.installments ins join public.payment_plans pp on pp.id=ins.payment_plan_id
      where ins.id=v_id and pp.sale_id=p_sale_id and ins.status <> 'annulled';
    if not found or v_amount > public.movement_installment_open(v_id) then
      raise exception 'invalid installment or amount exceeds open balance' using errcode='22023';
    end if;
    insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by)
    values(p_movement_id,'installment',p_sale_id,v_id,i.payment_plan_id,v_amount,'proposed','manual',v_actor) returning * into a;
    v_rows := v_rows || jsonb_build_array(to_jsonb(a));
  end loop;
  update public.received_movements set collector_id=s.collector_id where id=p_movement_id and collector_id is null;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
  values(v_actor,'movement.allocate','received_movement',p_movement_id::text,jsonb_build_object('allocations',v_rows),p_request_id);
end $$;

create function public.movement_dispose(p_movement_id uuid,p_kind text,p_amount numeric,p_reason text,p_refund_reference text,p_request_id text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare m public.received_movements; a public.movement_allocations; v_actor uuid := public.current_profile_id();
  v_reason text := nullif(btrim(p_reason),''); v_ref text := nullif(btrim(p_refund_reference),''); v_amount numeric;
begin
  if not coalesce(public.has_permission('movement.reject'),false) then raise exception 'permission denied: movement.reject is required' using errcode='42501'; end if;
  if p_kind is null or p_kind not in ('return','not_applicable') or v_reason is null or length(v_reason)>1000
     or length(v_ref)>1000 or (p_kind='return' and v_ref is null)
     or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id)>1000 then
    raise exception 'invalid disposition' using errcode='22023';
  end if;
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found then raise exception 'movement not found' using errcode='P0002'; end if;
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
end $$;
revoke all on function public.movement_allocate(uuid,uuid,jsonb,text), public.movement_dispose(uuid,text,numeric,text,text,text) from public, anon, authenticated, service_role;
grant execute on function public.movement_allocate(uuid,uuid,jsonb,text), public.movement_dispose(uuid,text,numeric,text,text,text) to authenticated;

create function public.movement_identify_deterministic(p_movement_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare m public.received_movements; v_sale uuid; v_collector uuid; v_count int; v_ids uuid[]; v_id uuid; v_plan uuid; v_balance numeric;
begin
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found or m.needs_review or m.concept is null then return; end if;
  -- Lock all potentially matching installments in one global order before measuring balances.
  perform 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
    join public.sales s on s.id=pp.sale_id join public.campaigns c on c.id=s.campaign_id
    where c.status='active' and s.status in ('active','pending') and i.status <> 'annulled'
      and exists (select 1 from public.bond_numbers bn where bn.bond_id=s.bond_id and bn.released_at is null
        and exists (select 1 from regexp_matches(m.concept,'[0-9]+','g') r
          where coalesce(nullif(ltrim(r[1],'0'),''),'0')=bn.number_value::text))
    order by i.id for update of i;
  select count(*), (array_agg(id order by id))[1] into v_count,v_sale from (
    select distinct s.id from public.sales s join public.campaigns c on c.id=s.campaign_id
    join public.payment_plans pp on pp.sale_id=s.id join public.installments i on i.payment_plan_id=pp.id
    where c.status='active' and s.status in ('active','pending') and i.status <> 'annulled'
      and public.movement_installment_open(i.id)>0
      and exists (select 1 from public.bond_numbers bn where bn.bond_id=s.bond_id and bn.released_at is null
        and exists (select 1 from regexp_matches(m.concept,'[0-9]+','g') r
          where coalesce(nullif(ltrim(r[1],'0'),''),'0')=bn.number_value::text))
  ) candidates;
  if v_count <> 1 then return; end if;
  -- Positive open balances make prefix sums strictly increasing: at most one prefix matches.
  select ids into v_ids from (
    select array_agg(id) over (order by due_date, installment_number,id) ids,
      sum(balance) over (order by due_date,installment_number,id) running
    from (select i.id,i.due_date,i.installment_number,public.movement_installment_open(i.id) balance
      from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
      where pp.sale_id=v_sale and i.status <> 'annulled') q where balance>0
  ) prefixes where running=m.gross_amount;
  if v_ids is null then return; end if;
  foreach v_id in array v_ids loop
    select payment_plan_id into v_plan from public.installments where id=v_id;
    v_balance := public.movement_installment_open(v_id);
    insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
      values(m.id,'installment',v_sale,v_id,v_plan,v_balance,'proposed','rule_concept_bond');
  end loop;
  select collector_id into v_collector from public.sales where id=v_sale;
  update public.received_movements set collector_id=coalesce(collector_id,v_collector) where id=m.id;
end $$;
revoke all on function public.movement_identify_deterministic(uuid) from public, anon, authenticated, service_role;

create or replace function public.movement_ingest(
  p_source text, p_source_ref text, p_gross_amount numeric, p_currency text,
  p_paid_at timestamptz, p_paid_at_precision text, p_direction text,
  p_operation_number text, p_receiving_account text, p_provider_fee numeric,
  p_concept text, p_payload jsonb, p_verification_result jsonb, p_verification text,
  p_method text, p_collector_id uuid, p_created_by uuid, p_request_id text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e public.ingestion_events; m public.received_movements; old_m public.received_movements;
  v_operation text := nullif(regexp_replace(upper(p_operation_number), '[^A-Z0-9]', '', 'g'), '');
  v_account text := nullif(btrim(p_receiving_account), '');
  v_created boolean := false; v_conflict boolean; v_levels text[] := array['unverified','declared','authenticated','provider_confirmed','statement_confirmed'];
begin
  insert into public.ingestion_events(source, source_ref, payload, payload_hash, verification_result)
  values (p_source, p_source_ref, p_payload, encode(extensions.digest(convert_to(coalesce(p_payload, 'null'::jsonb)::text, 'UTF8'), 'sha256'), 'hex'), p_verification_result)
  on conflict (source, source_ref) do nothing returning * into e;
  if e.id is null then
    select * into strict e from public.ingestion_events where source = p_source and source_ref = p_source_ref;
    select * into m from public.received_movements where id = e.movement_id;
    return jsonb_build_object('movement_id',e.movement_id,'event_id',e.id,'created',false,'replay',true,'needs_review',coalesce(m.needs_review,false));
  end if;
  if p_currency is distinct from 'ARS' or p_direction is distinct from 'in' then
    update public.ingestion_events set status = case when p_currency is distinct from 'ARS' then 'failed' else 'ignored' end,
      error = case when p_currency is distinct from 'ARS' then 'unsupported currency' else 'unsupported direction' end, processed_at = now() where id = e.id;
    return jsonb_build_object('movement_id',null,'event_id',e.id,'created',false,'replay',false,'needs_review',false);
  end if;
  if p_verification is null or array_position(v_levels,p_verification) is null or (p_collector_id is not null and p_source <> 'collector_cash') then
    raise exception 'invalid verification or collector' using errcode = '22023';
  end if;
  if v_operation is not null and v_account is null then
    raise exception 'operation number requires receiving account' using errcode = '22023';
  end if;
  if v_operation is not null then
    perform pg_advisory_xact_lock(hashtextextended(jsonb_build_array(v_account,v_operation)::text, 205));
    select * into m from public.received_movements where receiving_account = v_account and operation_number = v_operation and direction = 'in' for update;
  end if;
  if m.id is null then
    insert into public.received_movements(source,source_ref,gross_amount,currency,paid_at,paid_at_precision,direction,operation_number,receiving_account,provider_fee,net_amount,concept,verification,verified_at,method,collector_id,custody,created_by)
    values(p_source,p_source_ref,p_gross_amount,p_currency,p_paid_at,p_paid_at_precision,p_direction,v_operation,v_account,p_provider_fee,case when p_provider_fee is not null then p_gross_amount-p_provider_fee end,nullif(btrim(p_concept),''),p_verification,case when p_verification <> 'unverified' then now() end,p_method,p_collector_id,case when p_source = 'collector_cash' then 'collector' else 'bomberos' end,p_created_by)
    returning * into m;
    v_created := true;
  else
    old_m := m;
    v_conflict := m.gross_amount is distinct from p_gross_amount or (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date is distinct from (p_paid_at at time zone 'America/Argentina/Buenos_Aires')::date;
    update public.received_movements set
      verification = case when array_position(v_levels,p_verification) > array_position(v_levels,m.verification) then p_verification else m.verification end,
      verified_at = case when array_position(v_levels,p_verification) > array_position(v_levels,m.verification) then now() else m.verified_at end,
      needs_review = m.needs_review or v_conflict,
      review_reason = case when v_conflict then coalesce(m.review_reason,'Conflicting amount or Buenos Aires payment date') else m.review_reason end
    where id = m.id returning * into m;
  end if;
  if v_created then
    perform public.movement_identify_deterministic(m.id);
    select * into m from public.received_movements where id = m.id;
  end if;
  update public.ingestion_events set movement_id = m.id, status = 'processed', processed_at = now() where id = e.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
  values(p_created_by,case when v_created then 'movement.create' else 'movement.corroborate' end,'received_movement',m.id::text,case when v_created then null else to_jsonb(old_m) end,case when v_created then to_jsonb(m) || jsonb_build_object('allocations', (select coalesce(jsonb_agg(to_jsonb(a) order by a.id),'[]'::jsonb) from public.movement_allocations a where a.movement_id=m.id)) else to_jsonb(m) end,p_request_id);
  return jsonb_build_object('movement_id',m.id,'event_id',e.id,'created',v_created,'replay',false,'needs_review',m.needs_review);
end $$;

