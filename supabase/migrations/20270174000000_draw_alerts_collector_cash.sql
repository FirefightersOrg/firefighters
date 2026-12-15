-- The campaign home showed an unprocessed collector cash declaration twice: as «cobro enviado sin procesar» (resolved
-- in the settlement) and inside «movimiento sin confirmar antes del corte» (resolved in the inbox). Decided by Juan on
-- #50: one item, the settlement's, which carries the draw note. Each before_cutoff entry now also says how much of it
-- is such a declaration (cash_movements, cash_amount, the same rule as dashboard_submitted_payments) so the home can
-- leave it out. Nothing else changes; the inbox keeps showing every movement.
-- (latest: 20270163000000)
create or replace function public.movement_draw_alerts(p_campaign_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_cutoff jsonb; v_pending jsonb;
begin
  if not (coalesce(public.has_permission('movement.view'),false)
    or coalesce(public.has_permission('report.view_operational'),false)) then
    raise exception 'permission denied: movement.view or report.view_operational is required' using errcode='42501';
  end if;
  if p_campaign_id is null then raise exception 'campaign id is required' using errcode='22023'; end if;
  if not exists (select 1 from public.campaigns where id=p_campaign_id) then
    raise exception 'campaign not found' using errcode='P0002';
  end if;
  with pending as (
    select m.id,m.gross_amount,
      -- The collector cash declarations that dashboard_submitted_payments lists as «cobro enviado sin procesar».
      (m.source='collector_cash' and m.campaign_id=p_campaign_id and (m.status in ('unidentified','identified')
        or (m.status='partially_applied' and exists (select 1 from public.movement_allocations a
          where a.movement_id=m.id and a.kind='installment' and a.status='proposed')))) as declared,
      case when m.source='collector_cash' then greatest((m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date,
          (m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date)
        else (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date end as counts_day
    from public.received_movements m
    where (m.campaign_id=p_campaign_id or m.campaign_id is null) and m.direction='in' and m.reversed_at is null
      and m.status in ('unidentified','identified','partially_applied')
  )
  select coalesce(jsonb_agg(jsonb_build_object('draw_id',d.id,'name',d.name,'draw_date',d.draw_date,
      'payment_cutoff_at',d.payment_cutoff_at,'movements',x.movements,'amount',x.amount,
      'cash_movements',x.cash_movements,'cash_amount',x.cash_amount)
      order by d.payment_cutoff_at,d.id),'[]')
    into v_cutoff
    from public.draws d
    cross join lateral (select count(*) as movements,coalesce(sum(p.gross_amount),0) as amount,
        count(*) filter (where p.declared) as cash_movements,
        coalesce(sum(p.gross_amount) filter (where p.declared),0) as cash_amount from pending p
      where p.counts_day<=(d.payment_cutoff_at at time zone 'America/Argentina/Buenos_Aires')::date) x
    where d.campaign_id=p_campaign_id and d.status in ('scheduled','roster_generated')
      and not exists (select 1 from public.draw_rosters r where r.draw_id=d.id and r.status='frozen')
      and x.movements>0;
  select jsonb_build_object('movements',count(distinct m.id),'sales',count(distinct s.id),
      'amount',coalesce(sum(a.amount),0),'oldest_registered_at',min(m.registered_at))
    into v_pending
    from public.received_movements m
    join public.movement_allocations a on a.movement_id=m.id and a.status='proposed'
    join public.sales s on s.id=a.sale_id and s.status='pending' and s.campaign_id=p_campaign_id
    where (m.campaign_id=p_campaign_id or m.campaign_id is null) and m.direction='in' and m.reversed_at is null
      and m.status in ('unidentified','identified','partially_applied');
  return jsonb_build_object('before_cutoff',v_cutoff,'pending_sale',v_pending);
end $$;
revoke all on function public.movement_draw_alerts(uuid) from public,anon,authenticated,service_role;
grant execute on function public.movement_draw_alerts(uuid) to authenticated;
