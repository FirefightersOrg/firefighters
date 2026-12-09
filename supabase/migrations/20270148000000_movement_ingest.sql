-- SAN-205: one landing path for manual and future source deliveries.
create function public.movement_ingest(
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
  update public.ingestion_events set movement_id = m.id, status = 'processed', processed_at = now() where id = e.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,request_id)
  values(p_created_by,case when v_created then 'movement.create' else 'movement.corroborate' end,'received_movement',m.id::text,case when v_created then null else to_jsonb(old_m) end,to_jsonb(m),p_request_id);
  return jsonb_build_object('movement_id',m.id,'event_id',e.id,'created',v_created,'replay',false,'needs_review',m.needs_review);
end $$;

create function public.movement_create_manual(
  p_gross_amount numeric, p_paid_at timestamptz, p_paid_at_precision text default 'instant',
  p_method text default 'transfer', p_operation_number text default null, p_receiving_account text default null,
  p_concept text default null, p_request_id text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid := public.current_profile_id(); v_account text := nullif(btrim(p_receiving_account),'');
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
end $$;
revoke all on function public.movement_ingest(text,text,numeric,text,timestamptz,text,text,text,text,numeric,text,jsonb,jsonb,text,text,uuid,uuid,text), public.movement_create_manual(numeric,timestamptz,text,text,text,text,text,text) from public, anon, authenticated, service_role;
grant execute on function public.movement_ingest(text,text,numeric,text,timestamptz,text,text,text,text,numeric,text,jsonb,jsonb,text,text,uuid,uuid,text) to service_role;
grant execute on function public.movement_create_manual(numeric,timestamptz,text,text,text,text,text,text) to authenticated;
