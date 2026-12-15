-- SAN-231 (review details of #257): ingestion_event_dismiss follows the project conventions.
--  1. p_request_id is text (1..1000 chars, trimmed), refused with 22023 «invalid request id», like the other audited RPCs
--     (movement_campaign_clear, ingestion reprocess). The uuid overload is dropped (the signature changes).
--  2. The reason is stored in audit_log.reason (where the other audited actions keep it), no longer in new_value->reason.
--  Body taken from its latest definition (20270175000000); only those two points change.
drop function public.ingestion_event_dismiss(uuid,text,uuid);
create function public.ingestion_event_dismiss(p_event_id uuid, p_reason text, p_request_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e public.ingestion_events; v_reason text := nullif(btrim(p_reason),''); v_actor uuid := public.current_profile_id();
begin
  if not coalesce(public.has_permission('ingestion.view'),false) or not coalesce(public.has_permission('movement.identify'),false) then
    raise exception 'permission denied: ingestion.view and movement.identify are required' using errcode = '42501';
  end if;
  if nullif(btrim(p_request_id),'') is null or p_request_id <> btrim(p_request_id) or length(p_request_id) > 1000 then
    raise exception 'invalid request id' using errcode = '22023';
  end if;
  if p_event_id is null or v_reason is null or char_length(v_reason) > 500 then
    raise exception 'invalid dismissal' using errcode = '22023';
  end if;
  select * into e from public.ingestion_events where id = p_event_id for update;
  if not found then raise exception 'ingestion event not found' using errcode = 'P0002'; end if;
  if e.status = 'dismissed' and exists (select 1 from public.audit_log where action = 'ingestion.dismiss'
      and entity_type = 'ingestion_event' and entity_id = e.id::text and request_id = p_request_id) then
    return jsonb_build_object('event_id',e.id,'dismissed',true,'replay',true);
  end if;
  if e.status <> 'failed' then raise exception 'only a failed ingestion event can be dismissed' using errcode = '55000'; end if;
  update public.ingestion_events set status = 'dismissed', processed_at = now() where id = e.id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
  values(v_actor,'ingestion.dismiss','ingestion_event',e.id::text,
    jsonb_build_object('status',e.status,'error',e.error),
    jsonb_build_object('status','dismissed','source',e.source,'source_ref',e.source_ref),v_reason,p_request_id);
  return jsonb_build_object('event_id',e.id,'dismissed',true,'replay',false);
end $$;
revoke all on function public.ingestion_event_dismiss(uuid,text,text) from public, anon, authenticated, service_role;
grant execute on function public.ingestion_event_dismiss(uuid,text,text) to authenticated;
