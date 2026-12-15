-- SAN-229: the admin can dismiss an automated ingestion event that ended `failed` and will never be fixed.
--  1. New event status `dismissed` (terminal). A status, not columns: every reader that lists failed events already filters by
--     status, a dismissed event can never be mistaken for a failed one, and the guard can make it terminal with one rule.
--  2. ingestion_event_dismiss(event, reason, request_id): ingestion.view + movement.identify; only a `failed` event (55000);
--     reason 1..500 chars (22023); event row locked FOR UPDATE; audited as `ingestion.dismiss` (reason, previous error, no
--     payload, no payer data); a retry with the same request id is a replay.
--  3. movement_ingest: a resend of a dismissed event is a replay with no movement, whatever its content (it must not
--     duplicate money the admin loaded by hand).
--  4. movement_ingest: a retry of a failed reprocess with the SAME request id but OTHER content is refused (22023) instead of
--     answered as a replay of the old content (#255 review).
--  5. ingestion_events_failed also returns the total number of failed events (the inbox shows «N de M»).
--  6. Guard: `dismissed` is reachable only from `failed` and is terminal.
--  Lock order: the event row is locked FOR UPDATE before any movement.

alter table public.ingestion_events drop constraint ingestion_events_status_check;
alter table public.ingestion_events add constraint ingestion_events_status_check
  check (status in ('received','processed','failed','ignored','dismissed'));

-- 6. (latest: 20270173000000)
create or replace function public.ingestion_events_guard() returns trigger language plpgsql set search_path = '' as $$
begin
  if (new.id,new.source,new.source_ref,new.received_at) is distinct from (old.id,old.source,old.source_ref,old.received_at) then
    raise exception 'ingestion event facts are immutable' using errcode = '23001';
  end if;
  if old.status <> 'failed' and (new.payload_hash,new.intake) is distinct from (old.payload_hash,old.intake) then
    raise exception 'ingestion event facts are immutable' using errcode = '23001';
  end if;
  -- SAN-229: a dismissal comes only from `failed`, and a dismissed event never leaves that status.
  if new.status = 'dismissed' and old.status <> 'dismissed' and old.status <> 'failed' then
    raise exception 'only a failed ingestion event can be dismissed' using errcode = '55000';
  end if;
  if old.status = 'dismissed' and new.status <> 'dismissed' then
    raise exception 'a dismissed ingestion event is final' using errcode = '55000';
  end if;
  return new;
end $$;

-- 3 and 4. (latest: 20270173000000)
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
  v_error text; v_reprocess boolean := false; v_prev public.audit_log;
  -- SAN-228: the normalized arguments of the call, kept on the event, to show the amount and the operation number of a failed one. The
  -- payer keys are not among them.
  v_intake jsonb := jsonb_build_object('gross_amount',p_gross_amount,'currency',p_currency,'paid_at',p_paid_at,'paid_at_precision',p_paid_at_precision,
    'direction',p_direction,'operation_number',p_operation_number,'receiving_account',p_receiving_account,'provider_fee',p_provider_fee,
    'concept',p_concept,'verification',p_verification,'method',p_method,'collector_id',p_collector_id,'created_by',p_created_by);
begin
  insert into public.ingestion_events(source, source_ref, payload, payload_hash, verification_result, intake)
  -- SAN-221: the third-party payer keys are never stored on the event, whatever the outcome (failed, ignored or
  -- processed): a failed event has no movement, so payer_purge could not reach it. The hash is computed from the
  -- original payload, so replays stay idempotent; payer_account_upsert below reads p_payload, not the event.
  values (p_source, p_source_ref, p_payload - 'payer' - 'payer_cuil' - 'payer_cuit' - 'payer_tax_id', v_hash, p_verification_result, v_intake)
  on conflict (source, source_ref) do nothing returning * into e;
  if e.id is null then
    -- SAN-228: the event row is locked first (before any movement), so two resends of one reference run one after the other.
    select * into strict e from public.ingestion_events where source = p_source and source_ref = p_source_ref for update;
    if e.status = 'dismissed' then
      -- SAN-229: an admin discarded this event. Whatever the resend carries, it is answered as a replay with no movement and is
      -- never reprocessed: the admin may have loaded the money by hand, and a reprocess would duplicate it.
      return jsonb_build_object('movement_id',null,'event_id',e.id,'created',false,'replay',true,'needs_review',false,'failed',false,'dismissed',true);
    elsif e.status = 'failed' then
      -- SAN-228: a failed event is not terminal: a resend (same or other content) is processed again. A retry with the
      -- same request id and the same content is a replay.
      -- SAN-229: the same request id with other content is NOT a replay (the source corrected the event but kept the id): it is
      -- refused, so an idempotency key never covers two different payloads. The source resends with a new request id.
      select * into v_prev from public.audit_log where action = 'ingestion.reprocess'
          and entity_type = 'ingestion_event' and entity_id = e.id::text and request_id = p_request_id order by created_at desc, id desc limit 1;
      if p_request_id is not null and v_prev.id is not null then
        if v_prev.new_value->>'payload_hash' is distinct from v_hash then
          raise exception 'request id reused with different content' using errcode = '22023';
        end if;
        return jsonb_build_object('movement_id',null,'event_id',e.id,'created',false,'replay',true,'needs_review',false,'failed',true);
      end if;
      -- The history keeps hashes, status and error, never the payload (so never payer data).
      insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
      values(p_created_by,'ingestion.reprocess','ingestion_event',e.id::text,
        jsonb_build_object('payload_hash',e.payload_hash,'status',e.status,'error',e.error,'processed_at',e.processed_at),
        jsonb_build_object('payload_hash',v_hash,'source',e.source,'source_ref',e.source_ref),p_request_id);
      update public.ingestion_events set payload = p_payload - 'payer' - 'payer_cuil' - 'payer_cuit' - 'payer_tax_id',
        payload_hash = v_hash, verification_result = p_verification_result,
        intake = v_intake, status = 'received', error = null, processed_at = null where id = e.id returning * into e;
      v_reprocess := true;
    else
      -- SAN-221: the same reference with other content is not a replay.
      if e.payload_hash is distinct from v_hash then
        raise exception 'source reference reused with different content' using errcode = '22023';
      end if;
      select * into m from public.received_movements where id = e.movement_id;
      return jsonb_build_object('movement_id',e.movement_id,'event_id',e.id,'created',false,'replay',true,
        'needs_review',coalesce(m.needs_review,false),'failed',false);
    end if;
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
revoke all on function public.movement_ingest(text,text,numeric,text,timestamptz,text,text,text,text,numeric,text,jsonb,jsonb,text,text,uuid,uuid,text) from public, anon, authenticated, service_role;
grant execute on function public.movement_ingest(text,text,numeric,text,timestamptz,text,text,text,text,numeric,text,jsonb,jsonb,text,text,uuid,uuid,text) to service_role;

-- 5. (latest: 20270173000000) The reader also returns the total of failed events (the window count runs before the limit).
drop function public.ingestion_events_failed(integer);
create function public.ingestion_events_failed(p_limit integer default 50)
returns table(event_id uuid, source text, received_at timestamptz, error text, gross_amount numeric, operation_number text, total_count bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not coalesce(public.has_permission('ingestion.view'),false) or not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: ingestion.view and movement.identify are required' using errcode = '42501';
  end if;
  return query select e.id, e.source, e.received_at, e.error, (e.intake->>'gross_amount')::numeric, nullif(e.intake->>'operation_number',''), count(*) over()
    from public.ingestion_events e where e.status = 'failed' order by e.received_at, e.id limit greatest(1,least(coalesce(p_limit,50),200));
end $$;
revoke all on function public.ingestion_events_failed(integer) from public, anon, authenticated, service_role;
grant execute on function public.ingestion_events_failed(integer) to authenticated;

-- 2. The dismissal. The audit row holds the reason and the previous error, never the payload or the intake.
create function public.ingestion_event_dismiss(p_event_id uuid, p_reason text, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e public.ingestion_events; v_reason text := nullif(btrim(p_reason),''); v_actor uuid := public.current_profile_id();
begin
  if not coalesce(public.has_permission('ingestion.view'),false) or not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: ingestion.view and movement.identify are required' using errcode = '42501';
  end if;
  if p_event_id is null or p_request_id is null or v_reason is null or char_length(v_reason) > 500 then
    raise exception 'invalid dismissal' using errcode = '22023';
  end if;
  select * into e from public.ingestion_events where id = p_event_id for update;
  if not found then raise exception 'ingestion event not found' using errcode = 'P0002'; end if;
  if e.status = 'dismissed' and exists (select 1 from public.audit_log where action = 'ingestion.dismiss'
      and entity_type = 'ingestion_event' and entity_id = e.id::text and request_id = p_request_id::text) then
    return jsonb_build_object('event_id',e.id,'dismissed',true,'replay',true);
  end if;
  if e.status <> 'failed' then raise exception 'only a failed ingestion event can be dismissed' using errcode = '55000'; end if;
  update public.ingestion_events set status = 'dismissed', processed_at = now() where id = e.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
  values(v_actor,'ingestion.dismiss','ingestion_event',e.id::text,
    jsonb_build_object('status',e.status,'error',e.error),
    jsonb_build_object('status','dismissed','reason',v_reason,'source',e.source,'source_ref',e.source_ref),p_request_id::text);
  return jsonb_build_object('event_id',e.id,'dismissed',true,'replay',false);
end $$;
revoke all on function public.ingestion_event_dismiss(uuid,text,uuid) from public, anon, authenticated, service_role;
grant execute on function public.ingestion_event_dismiss(uuid,text,uuid) to authenticated;
