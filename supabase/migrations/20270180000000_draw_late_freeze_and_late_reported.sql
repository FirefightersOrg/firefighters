-- SAN-178: closing the gaps left after SAN-220 (#232). Collector cash already counts for a draw from the later of its
-- declared day and its registration day (counts_from_date, Decision 6), and payment_override_eligibility_date lets
-- admin or treasury (admin only once the settlement is closed) enable it with an audited reason. Juan (2026-12-22):
-- 1) draw_freeze_roster gains p_reason. Freezing after the draw day (Buenos Aires) needs a reason, which goes to the
--    audit row. On or before the draw day nothing changes. Body copied from 20261226; only the reason check and the
--    audit columns are new. The two-argument signature is dropped so callers cannot skip the check by overload.
-- 2) draw_late_reported_payments: per draw, the confirmed collector cash declared on or before the cutoff day but
--    counting after it (reported late) and not enabled. The draw page lists them so the office can review each one
--    before the roster is frozen. Same read gate as draw_roster_staleness.

drop function public.draw_freeze_roster(uuid, text);
create function public.draw_freeze_roster(p_draw_id uuid, p_request_id text default null, p_reason text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.bond_require_actor('draw.freeze_roster');
  v_campaign uuid;
  v_draw_type text;
  v_draw public.draws;
  v_roster public.draw_rosters;
  v_reason text := nullif(btrim(p_reason), '');
  v_late boolean;
begin
  if p_draw_id is null then raise exception 'draw id is required' using errcode = '22023'; end if;
  if char_length(coalesce(v_reason, '')) > 1000 then
    raise exception 'reason must be at most 1000 characters' using errcode = '22023';
  end if;
  select campaign_id,draw_type into v_campaign,v_draw_type from public.draws where id = p_draw_id;
  if not found then raise exception 'draw not found' using errcode = 'P0002'; end if;
  -- Only consolation excludes prize writes; ordinary draws retain campaign SHARE.
  if v_draw_type = 'consolation' then
    perform 1 from public.campaigns where id = v_campaign for update;
  else
    perform 1 from public.campaigns where id = v_campaign for share;
  end if;
  select * into v_draw from public.draws where id = p_draw_id for update;
  perform public.draw_require_resolved_prizes(v_draw);
  -- Preserve the idempotent no-op when the admission gate still holds.
  if v_draw.status = 'roster_frozen'
    and exists (select 1 from public.draw_rosters where draw_id = p_draw_id and status = 'frozen') then
    return;
  end if;
  if v_draw.status <> 'roster_generated' then
    raise exception 'draw must have a generated roster' using errcode = '55000';
  end if;
  -- SAN-178: after the draw day the winning numbers may be public; freezing then needs an audited reason.
  v_late := (now() at time zone 'America/Argentina/Buenos_Aires')::date > v_draw.draw_date;
  if v_late and v_reason is null then
    raise exception 'a reason is required to freeze a roster after the draw date' using errcode = '22023';
  end if;
  select * into v_roster from public.draw_rosters
    where draw_id = p_draw_id and status = 'generated' for update;
  if not found then raise exception 'generated roster not found' using errcode = '55000'; end if;
  update public.draw_rosters set status = 'frozen',frozen_at = now(),frozen_by = v_actor
    where id = v_roster.id;
  update public.draws set status = 'roster_frozen' where id = p_draw_id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,old_value,new_value,reason,request_id)
    values(v_actor,'draw.freeze_roster','draw_roster',v_roster.id,
      to_jsonb(v_roster),jsonb_build_object('draw_id',p_draw_id,'campaign_id',v_draw.campaign_id,
        'roster_id',v_roster.id,'status','frozen','frozen_by',v_actor,'frozen_at',now(),
        'after_draw_date',v_late),
      case when v_late then v_reason end,p_request_id);
end $$;
revoke all on function public.draw_freeze_roster(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.draw_freeze_roster(uuid,text,text) to authenticated;

create function public.draw_late_reported_payments(p_draw_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_draw public.draws; v_cutoff date; v jsonb;
begin
  if not coalesce(public.draw_can_read(),false) then
    raise exception 'permission denied: draw.view is required' using errcode='42501';
  end if;
  if p_draw_id is null then raise exception 'draw id is required' using errcode='22023'; end if;
  select * into v_draw from public.draws where id=p_draw_id;
  if not found then raise exception 'draw not found' using errcode='P0002'; end if;
  v_cutoff := (v_draw.payment_cutoff_at at time zone 'America/Argentina/Buenos_Aires')::date;
  with late as (
    select p.id,p.received_movement_id,p.payment_date,coalesce(p.counts_from_date,p.payment_date) as counts_from_date,
      p.amount,c.display_name as collector
    from public.payments p
    join public.received_movements m on m.id=p.received_movement_id and m.source='collector_cash'
    left join public.collectors c on c.id=p.collector_id
    where p.campaign_id=v_draw.campaign_id and p.status='confirmed' and p.payment_method='cash'
      and p.payment_date<=v_cutoff and coalesce(p.counts_from_date,p.payment_date)>v_cutoff
  )
  select jsonb_build_object('payments',count(*),'amount',coalesce(sum(amount),0),
      'items',coalesce((select jsonb_agg(jsonb_build_object('payment_id',l.id,'movement_id',l.received_movement_id,
          'payment_date',l.payment_date,'counts_from_date',l.counts_from_date,'amount',l.amount,'collector',l.collector)
          order by l.counts_from_date,l.id)
        from (select * from late order by counts_from_date,id limit 50) l),'[]'::jsonb))
    into v from late;
  return v;
end $$;
revoke all on function public.draw_late_reported_payments(uuid) from public,anon,authenticated,service_role;
grant execute on function public.draw_late_reported_payments(uuid) to authenticated;
