-- SAN-221 (part 2): intake and allocations, from the reviews of #228 and #229.
--  1. movement_ingest: an operation number that normalizes to nothing (`---`) or exceeds 60 characters is invalid;
--     a failed check of an automated source keeps the event as `failed` (design 7.4) instead of rolling it back
--     (manual entry and collector cash still raise); the same (source, source_ref) with another payload hash is
--     refused instead of answered as a replay.
--  2. movement_create_manual: the receiving account is normalized (trimmed, single spaces, upper case) until Q11.
--  3. Concept rule: a number counts as a bond number only after a word like `bono`, `nro`, `n°`, `número` or `#`
--     (a list joined by «,», «y» or «e» counts too: «bonos 12 y 15»; «-» and «/» do not, they are dates and ranges), or when the concept is the number alone. A year, an amount or
--     «cuota 2» no longer proposes anything.
--  4. movement_dispose: a disposition larger than the remainder has its own message.

-- 3. The bond numbers a concept names. Pure: no table access.
create function public.movement_concept_bond_numbers(p_concept text) returns setof integer
language sql immutable set search_path = '' as $$
  select distinct coalesce(nullif(ltrim(n[1],'0'),''),'0')::integer
  from regexp_matches(coalesce(p_concept,''),
      '(?:^|[^[:alnum:]])(?:bonos?|nros?|n[°º]|num|numeros?|números?|#)[.:#-]?[[:space:]]*([0-9]+(?:[[:space:]]*(?:,|y|e)[[:space:]]*[0-9]+)*)','gi') l
  cross join lateral regexp_matches(l[1],'([0-9]+)','g') n
  where char_length(n[1]) <= 9
  union
  select coalesce(nullif(ltrim(substring(p_concept from '^[[:space:]]*#?[[:space:]]*([0-9]{1,9})[[:space:]]*$'),'0'),''),'0')::integer
  where p_concept ~ '^[[:space:]]*#?[[:space:]]*[0-9]{1,9}[[:space:]]*$'
$$;
revoke all on function public.movement_concept_bond_numbers(text) from public,anon,authenticated,service_role;

-- 1. (latest: 20270155000000)
create or replace function public.movement_ingest(p_source text, p_source_ref text, p_gross_amount numeric, p_currency text, p_paid_at timestamp with time zone, p_paid_at_precision text, p_direction text, p_operation_number text, p_receiving_account text, p_provider_fee numeric, p_concept text, p_payload jsonb, p_verification_result jsonb, p_verification text, p_method text, p_collector_id uuid, p_created_by uuid, p_request_id text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  e public.ingestion_events; m public.received_movements; old_m public.received_movements;
  v_operation text := nullif(regexp_replace(upper(p_operation_number), '[^A-Z0-9]', '', 'g'), '');
  v_account text := nullif(btrim(p_receiving_account), '');
  v_created boolean := false; v_payer uuid; v_conflict boolean; v_levels text[] := array['unverified','declared','authenticated','provider_confirmed','statement_confirmed'];
  v_hash text := encode(extensions.digest(convert_to(coalesce(p_payload, 'null'::jsonb)::text, 'UTF8'), 'sha256'), 'hex');
  v_error text;
begin
  insert into public.ingestion_events(source, source_ref, payload, payload_hash, verification_result)
  -- SAN-221: the third-party payer keys are never stored on the event, whatever the outcome (failed, ignored or
  -- processed): a failed event has no movement, so payer_purge could not reach it. The hash is computed from the
  -- original payload, so replays stay idempotent; payer_account_upsert below reads p_payload, not the event.
  values (p_source, p_source_ref, p_payload - 'payer' - 'payer_cuil' - 'payer_cuit' - 'payer_tax_id', v_hash, p_verification_result)
  on conflict (source, source_ref) do nothing returning * into e;
  if e.id is null then
    select * into strict e from public.ingestion_events where source = p_source and source_ref = p_source_ref;
    -- SAN-221: the same reference with other content is not a replay.
    if e.payload_hash is distinct from v_hash then
      raise exception 'source reference reused with different content' using errcode = '22023';
    end if;
    select * into m from public.received_movements where id = e.movement_id;
    return jsonb_build_object('movement_id',e.movement_id,'event_id',e.id,'created',false,'replay',true,
      'needs_review',coalesce(m.needs_review,false),'failed',e.status = 'failed');
  end if;
  if p_currency is distinct from 'ARS' or p_direction is distinct from 'in' then
    update public.ingestion_events set status = case when p_currency is distinct from 'ARS' then 'failed' else 'ignored' end,
      error = case when p_currency is distinct from 'ARS' then 'unsupported currency' else 'unsupported direction' end, processed_at = now() where id = e.id;
    return jsonb_build_object('movement_id',null,'event_id',e.id,'created',false,'replay',false,'needs_review',false);
  end if;
  -- SAN-221: a failed check of an automated source keeps its event as `failed` (design 7.4) instead of rolling it
  -- back; an interactive source (manual entry, collector cash) still raises, so the person sees the error.
  v_error := case
    when p_verification is null or array_position(v_levels,p_verification) is null or (p_collector_id is not null and p_source <> 'collector_cash')
      then 'invalid verification or collector'
    when nullif(btrim(p_operation_number),'') is not null and (v_operation is null or char_length(v_operation) > 60)
      then 'invalid operation number'
    when v_operation is not null and v_account is null then 'operation number requires receiving account'
  end;
  if v_error is not null then
    if p_source in ('manual','collector_cash') then raise exception '%', v_error using errcode = '22023'; end if;
    update public.ingestion_events set status = 'failed', error = v_error, processed_at = now() where id = e.id;
    return jsonb_build_object('movement_id',null,'event_id',e.id,'created',false,'replay',false,'needs_review',false,'failed',true);
  end if;
  if v_operation is not null then
    perform pg_advisory_xact_lock(hashtextextended(jsonb_build_array(v_account,v_operation)::text, 205));
    select * into m from public.received_movements where receiving_account = v_account and operation_number = v_operation and direction = 'in' for update;
  end if;
  if m.id is null then
    -- Same keys as movement_claim_submit (SAN-210): a claim and its movement cannot both commit unseen.
    if v_operation is not null then perform pg_advisory_xact_lock(hashtextextended('op:' || v_operation, 210)); end if;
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
      review_discrepancy = m.review_discrepancy or v_conflict,
      review_reason = case when v_conflict then coalesce(m.review_reason,'Conflicting amount or Buenos Aires payment date') else m.review_reason end
    where id = m.id returning * into m;
  end if;
  -- Optional third-party payer data of the source (6.3), for creations AND corroborations: kept only in
  -- payer_accounts; the raw copy is redacted from the stored payload (the hash was computed from the
  -- original payload, so replays stay idempotent). A movement that already has an account (purged or not) is
  -- never given another one: a purged account is not recreated and none of its data is stored again.
  if p_payload is not null and (jsonb_typeof(p_payload->'payer') = 'object' or p_payload ?| array['payer_cuil','payer_cuit','payer_tax_id']) then
    if m.payer_account_id is null then -- a movement that already has an account (even a purged one) never gets another
      v_payer := public.payer_account_upsert(
        coalesce(p_payload->'payer'->>'tax_id', p_payload->>'payer_cuil', p_payload->>'payer_cuit', p_payload->>'payer_tax_id'),
        p_payload->'payer'->>'cbu', p_payload->'payer'->>'alias', p_payload->'payer'->>'holder_name');
      if v_payer is not null then
        update public.received_movements set payer_account_id = v_payer where id = m.id returning * into m;
      end if;
    end if;
    update public.ingestion_events set payload = payload - 'payer' - 'payer_cuil' - 'payer_cuit' - 'payer_tax_id' where id = e.id;
  end if;
  -- The event must point at the movement BEFORE the claim matcher runs: the conflict signals read the payer from it.
  update public.ingestion_events set movement_id = m.id, status = 'processed', processed_at = now() where id = e.id;
  if v_created then
    perform public.movement_identify_deterministic(m.id);
    perform public.movement_claims_match_open(m.id, p_request_id);
    select * into m from public.received_movements where id = m.id;
  else
    -- Late payer data (a corroboration) re-evaluates the pending weak claim proposals.
    if public.movement_claim_reevaluate_weak(m.id) then select * into m from public.received_movements where id = m.id; end if;
  end if;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
  values(p_created_by,case when v_created then 'movement.create' else 'movement.corroborate' end,'received_movement',m.id::text,case when v_created then null else to_jsonb(old_m) end,case when v_created then to_jsonb(m) || jsonb_build_object('allocations', (select coalesce(jsonb_agg(to_jsonb(a) order by a.id),'[]'::jsonb) from public.movement_allocations a where a.movement_id=m.id)) else to_jsonb(m) end,p_request_id);
  return jsonb_build_object('movement_id',m.id,'event_id',e.id,'created',v_created,'replay',false,'needs_review',m.needs_review);
end $function$;

-- 2. (latest: 20270148000000)
create or replace function public.movement_create_manual(p_gross_amount numeric, p_paid_at timestamp with time zone, p_paid_at_precision text DEFAULT 'instant'::text, p_method text DEFAULT 'transfer'::text, p_operation_number text DEFAULT NULL::text, p_receiving_account text DEFAULT NULL::text, p_concept text DEFAULT NULL::text, p_request_id text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_actor uuid := public.current_profile_id();
  -- SAN-221: one spelling per account (dedup by account and operation number), until Q11 lists the real accounts.
  v_account text := nullif(upper(regexp_replace(btrim(p_receiving_account),'\s+',' ','g')),'');
begin
  if not coalesce(public.has_permission('movement.create'),false) then
    raise exception 'permission denied: movement.create is required' using errcode = '42501';
  end if;
  if p_gross_amount is null or p_gross_amount <= 0 or p_gross_amount = 'NaN'::numeric or p_gross_amount <> round(p_gross_amount,2) or p_gross_amount >= 10000000000 or p_paid_at is null or p_paid_at > now() or p_method is distinct from 'transfer' or p_paid_at_precision not in ('instant','date_only') or p_paid_at_precision is null or nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid manual movement' using errcode = '22023';
  end if;
  if nullif(regexp_replace(upper(p_operation_number),'[^A-Z0-9]','','g'),'') is not null and v_account is null then v_account := 'BOMBEROS'; end if;
  return public.movement_ingest('manual',p_request_id,p_gross_amount,'ARS',p_paid_at,p_paid_at_precision,'in',p_operation_number,v_account,null,p_concept,
    jsonb_build_object('gross_amount',p_gross_amount,'paid_at',p_paid_at,'paid_at_precision',p_paid_at_precision,'method',p_method,'operation_number',p_operation_number,'receiving_account',v_account,'concept',p_concept),
    '{}'::jsonb,'unverified',p_method,null,v_actor,p_request_id);
end $function$;

-- 3. (latest: 20270155000000)
create or replace function public.movement_identify_deterministic(p_movement_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare m public.received_movements; v_sale uuid; v_collector uuid; v_count int; v_ids uuid[]; v_id uuid; v_plan uuid; v_balance numeric; v_done boolean := false;
begin
  select * into m from public.received_movements where id=p_movement_id for update;
  if not found or m.needs_review then return; end if;
  -- Lock the UNION of every installment this function may read (concept candidates and the top payer
  -- candidates) once, in id order, before measuring any balance. Two ingests then never lock overlapping
  -- sets in different orders, whether or not the concept rule matches.
  perform 1 from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
    join public.sales s on s.id=pp.sale_id join public.campaigns c on c.id=s.campaign_id
    where c.status='active' and s.status in ('active','pending') and i.status <> 'annulled'
      and ((m.concept is not null and exists (select 1 from public.bond_numbers bn where bn.bond_id=s.bond_id and bn.released_at is null
          and bn.number_value in (select public.movement_concept_bond_numbers(m.concept))))
        or s.buyer_id = any(coalesce((select array_agg(x.buyer_id) from public.movement_payer_candidates_internal(m.id) x where x.candidate_rank <= 5),'{}'::uuid[])))
    order by i.id for update of i;
  if m.concept is not null then
    select count(*), (array_agg(id order by id))[1] into v_count,v_sale from (
      select distinct s.id from public.sales s join public.campaigns c on c.id=s.campaign_id
      join public.payment_plans pp on pp.sale_id=s.id join public.installments i on i.payment_plan_id=pp.id
      where c.status='active' and s.status in ('active','pending') and i.status <> 'annulled'
        and public.movement_installment_open(i.id)>0
        and exists (select 1 from public.bond_numbers bn where bn.bond_id=s.bond_id and bn.released_at is null
          and bn.number_value in (select public.movement_concept_bond_numbers(m.concept)))
    ) candidates;
    if v_count = 1 then
      -- Positive open balances make prefix sums strictly increasing: at most one prefix matches.
      select ids into v_ids from (
        select array_agg(id) over (order by due_date, installment_number,id) ids,
          sum(balance) over (order by due_date,installment_number,id) running
        from (select i.id,i.due_date,i.installment_number,public.movement_installment_open(i.id) balance
          from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id
          where pp.sale_id=v_sale and i.status <> 'annulled') q where balance>0
      ) prefixes where running=m.gross_amount;
      if v_ids is not null then
        foreach v_id in array v_ids loop
          select payment_plan_id into v_plan from public.installments where id=v_id;
          v_balance := public.movement_installment_open(v_id);
          insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
            values(m.id,'installment',v_sale,v_id,v_plan,v_balance,'proposed','rule_concept_bond');
        end loop;
        select collector_id into v_collector from public.sales where id=v_sale;
        update public.received_movements set collector_id=coalesce(collector_id,v_collector) where id=m.id;
        v_done := true;
      end if;
    end if;
  end if;
  if not v_done then perform public.movement_suggest_payer(m.id); end if;
end $function$;

-- 4. (latest: 20270156000000)
create or replace function public.movement_dispose_internal(p_movement_id uuid, p_kind text, p_amount numeric, p_reason text, p_refund_reference text, p_request_id text)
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
  -- SAN-221: its own message instead of the allocation trigger's.
  if v_amount > m.gross_amount - coalesce((select sum(amount) from public.movement_allocations
      where movement_id=p_movement_id and status in ('proposed','applied')),0) then
    raise exception 'disposition exceeds the remainder' using errcode='22023';
  end if;
  insert into public.movement_allocations(movement_id,kind,amount,status,method,identified_by,reason,refund_reference)
    values(p_movement_id,p_kind,v_amount,'proposed','manual',v_actor,v_reason,v_ref) returning * into a;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,reason,request_id)
    values(v_actor,case when p_kind='return' then 'movement.return' else 'movement.not_applicable' end,'movement_allocation',a.id::text,to_jsonb(a),v_reason,p_request_id);
  return a.id;
end $function$;
