-- SAN-178: closing the gaps left after SAN-220 (#232). Collector cash already counts for a draw from the later of its
-- declared day and its registration day (counts_from_date, Decision 6), and payment_override_eligibility_date lets
-- admin or treasury (admin only once the settlement is closed) enable it with an audited reason.
-- 1) draw_late_reported_rows (internal): collector cash declared on or before the cutoff day but reported after it:
--    confirmed payments counting after the cutoff and not enabled, and movements the office has not confirmed yet
--    (review of #271: the main case). One row per payment, or per movement and sale.
-- 2) draw_late_reported_payments: the draw page's list. Counts for every draw reader (draw_can_read, like
--    draw_roster_staleness); amounts, collector and bond only with report.view_financial or movement.view (Santi).
-- 3) draw_freeze_roster gains p_reason (Santi, review of #271): a reason is required from 00:00 (Buenos Aires) of the
--    draw day, when the winning number may be public, and whenever late reported cash is unresolved. Freezing after
--    the cutoff but before the draw day needs none. It goes to the audit row. The two-argument signature is
--    dropped so callers cannot skip the check by overload. Body copied from 20261226; only the reason is new.

-- 1) The rows. Internal: no grants.
create function public.draw_late_reported_rows(p_draw_id uuid)
returns table (payment_id uuid, movement_id uuid, payment_date date, counts_from_date date, amount numeric,
  collector text, bond text, confirmed boolean, sale_pending boolean)
language sql stable security definer set search_path = '' as $$
  with d as (
    select dr.campaign_id,(dr.payment_cutoff_at at time zone 'America/Argentina/Buenos_Aires')::date as cutoff
    from public.draws dr where dr.id=p_draw_id
  ), late as (
    -- Confirmed collector cash that counts after the cutoff and was not enabled.
    select p.id as payment_id,p.received_movement_id as movement_id,p.payment_date,
      coalesce(p.counts_from_date,p.payment_date) as counts_from_date,p.amount,p.collector_id,p.sale_id,
      true as confirmed,false as sale_pending
    from d join public.payments p on p.campaign_id=d.campaign_id
    join public.received_movements m on m.id=p.received_movement_id and m.source='collector_cash'
    where p.status='confirmed' and p.payment_method='cash'
      and p.payment_date<=d.cutoff and coalesce(p.counts_from_date,p.payment_date)>d.cutoff
    union all
    -- Collector cash reported after the cutoff and not confirmed yet: once confirmed it would count from its
    -- registration day. It has to be confirmed and enabled before the roster is frozen, because an enabled date
    -- cannot be set once an affected roster is frozen. One row per sale it is proposed to.
    select null,m.id,(m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date,
      (m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date,sum(a.amount),m.collector_id,s.id,
      false,s.status='pending'
    from d join public.sales s on s.campaign_id=d.campaign_id
    join public.movement_allocations a on a.sale_id=s.id and a.kind='installment' and a.status='proposed'
    join public.received_movements m on m.id=a.movement_id
    where m.source='collector_cash' and m.direction='in' and m.reversed_at is null
      and m.status in ('unidentified','identified','partially_applied')
      and (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date<=d.cutoff
      and (m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date>d.cutoff
    group by m.id,s.id,s.status
  )
  select l.payment_id,l.movement_id,l.payment_date,l.counts_from_date,l.amount,c.display_name,
    array_to_string(array(select lpad(n::text,ca.number_digits,'0') from unnest(bl.base_numbers) n),' / '),
    l.confirmed,l.sale_pending
  from late l
  left join public.collectors c on c.id=l.collector_id
  left join public.sales s on s.id=l.sale_id
  left join public.bond_list bl on bl.id=s.bond_id
  left join public.campaigns ca on ca.id=s.campaign_id;
$$;
revoke all on function public.draw_late_reported_rows(uuid) from public,anon,authenticated,service_role;

-- 2) The draw page's list.
create function public.draw_late_reported_payments(p_draw_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v jsonb; v_detail boolean;
begin
  if not coalesce(public.draw_can_read(),false) then
    raise exception 'permission denied: draw.view is required' using errcode='42501';
  end if;
  if p_draw_id is null then raise exception 'draw id is required' using errcode='22023'; end if;
  if not exists (select 1 from public.draws where id=p_draw_id) then
    raise exception 'draw not found' using errcode='P0002';
  end if;
  v_detail := coalesce(public.has_permission('report.view_financial'),false)
    or coalesce(public.has_permission('movement.view'),false);
  select jsonb_build_object('payments',count(*),'unconfirmed',count(*) filter (where not r.confirmed),
      'detail',v_detail,
      'amount',case when v_detail then coalesce(sum(r.amount),0) end,
      'items',case when v_detail then coalesce((select jsonb_agg(jsonb_build_object('payment_id',x.payment_id,
          'movement_id',x.movement_id,'payment_date',x.payment_date,'counts_from_date',x.counts_from_date,
          'amount',x.amount,'collector',x.collector,'bond',x.bond,'confirmed',x.confirmed,'sale_pending',x.sale_pending)
          order by x.confirmed,x.counts_from_date,x.movement_id)
        from (select * from public.draw_late_reported_rows(p_draw_id) y
          order by y.confirmed,y.counts_from_date,y.movement_id limit 50) x),'[]'::jsonb) else '[]'::jsonb end)
    into v from public.draw_late_reported_rows(p_draw_id) r;
  return v;
end $$;
revoke all on function public.draw_late_reported_payments(uuid) from public,anon,authenticated,service_role;
grant execute on function public.draw_late_reported_payments(uuid) to authenticated;

-- 3) Freezing.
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
  v_draw_day boolean;
  v_late integer;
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
  -- SAN-178 (Santi, review of #271): from the draw day the winning number may be public, and late reported cash left
  -- unresolved cannot be enabled once the roster is frozen. Either needs an audited reason.
  v_draw_day := (now() at time zone 'America/Argentina/Buenos_Aires')::date >= v_draw.draw_date;
  select count(*) into v_late from public.draw_late_reported_rows(p_draw_id);
  if (v_draw_day or v_late > 0) and v_reason is null then
    raise exception 'a reason is required to freeze a roster on or after the draw day or with late reported cash'
      using errcode = '22023';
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
        'on_or_after_draw_day',v_draw_day,'late_reported',v_late),
      v_reason,p_request_id);
end $$;
revoke all on function public.draw_freeze_roster(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.draw_freeze_roster(uuid,text,text) to authenticated;
