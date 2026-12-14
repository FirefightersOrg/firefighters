-- SAN-215 (S1-14): draw integration of received money.
--  1. draw_roster_evaluate: the eligibility rule of draw_generate_roster, extracted unchanged so the roster and the
--     stale-roster check (SAN-182) can never disagree. draw_generate_roster is redefined to read it.
--  2. draw_roster_staleness: for a generated (not frozen) roster, how many bonds would change if it were generated
--     now. Regenerating turns it off; nothing blocks the freeze (SAN-182).
--  3. movement_draw_alerts: per campaign, unconfirmed movements dated on or before the cutoff of a draw whose roster
--     is not frozen yet (design 5.11), and movements waiting on a pending sale (SAN-179).

-- 1. The eligibility rule. Body of the evaluation in 20270152 draw_generate_roster, unchanged. Internal: no grants.
create function public.draw_roster_evaluate(p_draw_id uuid)
returns table (bond_id uuid, effective_bond_id uuid, kind text, buyer jsonb, collector jsonb, reason text)
language plpgsql stable security definer set search_path = '' as $$
#variable_conflict use_column
declare
  v_draw public.draws;
  v_campaign uuid;
  v_required integer;
begin
  select * into v_draw from public.draws where id = p_draw_id;
  if not found then raise exception 'draw not found' using errcode = 'P0002'; end if;
  v_campaign := v_draw.campaign_id;
  v_required := case when v_draw.draw_type = 'consolation' then
    public.draw_consolation_required(v_draw.required_installment_number,v_draw.eligibility_rule)
    else v_draw.required_installment_number end;
  return query
  with participants as (
    select b.id as physical_bond_id, coalesce(g.pata_bond_id,b.id) as effective_bond_id
    from public.bonds b left join public.bond_groups g
      on g.member_bond_id = b.id and g.ungrouped_at is null
    where b.campaign_id = v_campaign and b.origin <> 'manual_grouping'
  ), coverage as (
    select p.physical_bond_id,b.id,b.kind,b.commercial_status,b.annulled_at,s.uncollectible_at,
      coalesce(jsonb_build_object('id',byr.id,'first_name',byr.first_name,
        'last_name',byr.last_name,'business_name',byr.business_name,
        'document_number',byr.document_number,'tax_id',byr.tax_id),'{}'::jsonb) as buyer,
      jsonb_build_object('id',c.id,'display_name',c.display_name,
        'user_profile_id',c.user_profile_id) as collector,
      exists(select 1 from public.prize_awards a
        join public.prizes pr on pr.id = a.prize_id
        join public.draws prior on prior.id = pr.draw_id
        left join public.bond_groups wg on wg.member_bond_id = a.bond_id and wg.ungrouped_at is null
        where a.status in ('awarded','delivered') and pr.status <> 'annulled'
          and pr.excludes_from_consolation and prior.campaign_id = v_campaign and prior.status <> 'annulled'
          and (prior.draw_date,prior.created_at,prior.id) < (v_draw.draw_date,v_draw.created_at,v_draw.id)
          and coalesce(wg.pata_bond_id,a.bond_id) = p.effective_bond_id) as already_won,
      (select count(*) > 0 and bool_and(coalesce((
          select sum(pi.amount_applied)
          from public.payment_installments pi join public.payments pay on pay.id = pi.payment_id
          where pi.installment_id = i.id
            and public.draw_payment_before_cutoff(pay.status,coalesce(pay.counts_from_date, pay.payment_date),v_draw.payment_cutoff_at)
        ),0) >= i.amount)
        from public.installments i where i.payment_plan_id = pp.id) as fully_paid,
      (select count(*) = v_required and bool_and(coalesce((
          select sum(pi.amount_applied)
          from public.payment_installments pi join public.payments pay on pay.id = pi.payment_id
          where pi.installment_id = i.id
            and public.draw_payment_before_cutoff(pay.status,coalesce(pay.counts_from_date, pay.payment_date),v_draw.payment_cutoff_at)
        ),0) >= i.amount)
        from public.installments i where i.payment_plan_id = pp.id
          and i.installment_number <= v_required) as up_to_date
    from participants p join public.bonds b on b.id = p.effective_bond_id
    left join public.sales s on s.bond_id = b.id and s.status = 'active'
    left join public.payment_plans pp on pp.sale_id = s.id and pp.status = 'active'
    left join public.buyers byr on byr.id = coalesce(s.buyer_id,b.current_buyer_id)
    left join public.collectors c on c.id = coalesce(s.collector_id,b.current_collector_id)
  ), evaluated as (
    select cv.*,case
      when cv.annulled_at is not null or cv.commercial_status = 'annulled' then 'annulled'
      when cv.commercial_status <> 'sold' then 'not_sold'
      when cv.uncollectible_at is not null then 'uncollectible'
      when v_draw.draw_type = 'consolation' and cv.already_won then 'already_won'
      when v_draw.draw_type = 'consolation' and v_required is null then 'missing_required_installment'
      when v_draw.draw_type in ('monthly','consolation') and not coalesce(cv.up_to_date,false) then 'installments_not_covered'
      when v_draw.draw_type in ('final','extraordinary_full_payment') and not coalesce(cv.fully_paid,false) then 'not_fully_paid'
      else null end as reason
    from coverage cv
  )
  select e.physical_bond_id,e.id,e.kind,e.buyer,e.collector,e.reason from evaluated e;
end $$;
revoke all on function public.draw_roster_evaluate(uuid) from public,anon,authenticated,service_role;

-- draw_generate_roster (latest: 20270152) reading the shared rule. Locks, checks, writes and audit unchanged.
create or replace function public.draw_generate_roster(p_draw_id uuid, p_request_id text default null)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := public.bond_require_actor('draw.generate_roster');
  v_campaign uuid;
  v_draw_type text;
  v_campaign_status text;
  v_draw public.draws;
  v_roster uuid;
  v_snapshot jsonb;
begin
  if p_draw_id is null then
    raise exception 'draw id is required' using errcode = '22023';
  end if;
  select campaign_id,draw_type into v_campaign,v_draw_type from public.draws where id = p_draw_id;
  if not found then raise exception 'draw not found' using errcode = 'P0002'; end if;
  if v_draw_type = 'consolation' then
    select status into v_campaign_status
      from public.campaigns where id = v_campaign for update;
  else
    select status into v_campaign_status
      from public.campaigns where id = v_campaign for share;
  end if;
  if v_campaign_status not in ('draft','active') then
    raise exception 'draws require a draft or active campaign' using errcode = '55000';
  end if;
  select * into v_draw from public.draws where id = p_draw_id for update;
  perform public.draw_require_resolved_prizes(v_draw);
  perform 1 from public.draw_rosters where draw_id = p_draw_id order by id for update;
  if v_draw.status not in ('scheduled','roster_generated')
    or exists (select 1 from public.draw_rosters where draw_id = p_draw_id and status = 'frozen') then
    raise exception 'draw roster cannot be generated in this state' using errcode = '55000';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'bond_id',e.bond_id,'effective_bond_id',e.effective_bond_id,'kind',e.kind,
    'buyer',e.buyer,'collector',e.collector,'reason',e.reason) order by e.bond_id),'[]')
    into v_snapshot from public.draw_roster_evaluate(p_draw_id) e;
  update public.draw_rosters set status = 'superseded'
    where draw_id = p_draw_id and status = 'generated';
  insert into public.draw_rosters(draw_id,generated_by,created_by)
    values(p_draw_id,v_actor,v_actor) returning id into v_roster;
  insert into public.draw_roster_entries(draw_roster_id,bond_id,bond_number_id,number_value,
    buyer_snapshot,collector_snapshot,eligible,ineligibility_reason,created_by)
  select v_roster,n.bond_id,n.id,n.number_value,x.buyer,x.collector,x.reason is null,x.reason,v_actor
    from jsonb_to_recordset(v_snapshot) as x(bond_id uuid,buyer jsonb,collector jsonb,reason text)
    join public.bond_numbers n on n.bond_id = x.bond_id
    where n.released_at is null and n.number_kind in ('base','associated');
  update public.draws set status = 'roster_generated' where id = p_draw_id;
  insert into public.audit_log(actor_user_id,action,entity_type,entity_id,new_value,request_id)
    values(v_actor,'draw.generate_roster','draw_roster',v_roster,
      jsonb_build_object('draw_id',p_draw_id,'campaign_id',v_campaign,'roster_id',v_roster),p_request_id);
  return v_roster;
end $$;

-- 2. Stale roster (SAN-182). Compares the generated roster with the shared rule, number by number: a number that
-- appears, disappears, changes eligibility or reason, or changes buyer marks its bond as changed. Null when the
-- draw has no generated roster (none yet, or already frozen: a frozen roster is never recalculated).
-- Counts only, no buyer data. Same audience as the draw screen.
create function public.draw_roster_staleness(p_draw_id uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r public.draw_rosters; v jsonb;
begin
  if not coalesce(public.draw_can_read(),false) then
    raise exception 'permission denied: draw.view is required' using errcode='42501';
  end if;
  if p_draw_id is null then raise exception 'draw id is required' using errcode='22023'; end if;
  if not exists (select 1 from public.draws where id=p_draw_id) then
    raise exception 'draw not found' using errcode='P0002';
  end if;
  select * into r from public.draw_rosters where draw_id=p_draw_id and status='generated';
  if not found then return null; end if;
  with now_rule as (
    select n.bond_id,n.id as number_id,e.reason is null as eligible,e.reason,e.buyer->>'id' as buyer_id
    from public.draw_roster_evaluate(p_draw_id) e
    join public.bond_numbers n on n.bond_id=e.bond_id
    where n.released_at is null and n.number_kind in ('base','associated')
  ), in_roster as (
    select x.bond_id,x.bond_number_id as number_id,x.eligible,x.ineligibility_reason as reason,
      x.buyer_snapshot->>'id' as buyer_id
    from public.draw_roster_entries x where x.draw_roster_id=r.id
  ), diff as (
    select coalesce(a.bond_id,b.bond_id) as bond_id,a.eligible as now_eligible,b.eligible as was_eligible
    from now_rule a full join in_roster b on a.number_id=b.number_id
    where a.number_id is null or b.number_id is null
      or a.eligible is distinct from b.eligible or a.reason is distinct from b.reason
      or a.buyer_id is distinct from b.buyer_id
  )
  select jsonb_build_object('roster_id',r.id,'generated_at',r.generated_at,
      'changed_bonds',count(distinct d.bond_id),
      'now_eligible',count(distinct d.bond_id) filter (where d.now_eligible and not coalesce(d.was_eligible,false)),
      'no_longer_eligible',count(distinct d.bond_id) filter (where d.was_eligible and not coalesce(d.now_eligible,false)))
    into v from diff d;
  return v;
end $$;
revoke all on function public.draw_roster_staleness(uuid) from public,anon,authenticated,service_role;
grant execute on function public.draw_roster_staleness(uuid) to authenticated;

-- 3. Alerts for the inbox and the dashboard. Same movement scope as movement_inbox (the campaign's movements plus
-- the ones with no campaign yet, pending statuses). The eligibility day a movement would get when confirmed is the
-- Buenos Aires day of paid_at, and for collector cash greatest(declared day, registration day) (Decision 6).
-- before_cutoff: per draw of the campaign whose roster is not frozen yet (scheduled or roster_generated), the
-- pending movements whose eligibility day is on or before the cutoff day. pending_sale (SAN-179): pending movements
-- with a proposed allocation on a pending sale of this campaign, which cannot be confirmed until the sale is.
-- Counts and amounts only. movement.view (the inbox) or report.view_operational (the dashboard).
create function public.movement_draw_alerts(p_campaign_id uuid) returns jsonb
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
      case when m.source='collector_cash' then greatest((m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date,
          (m.registered_at at time zone 'America/Argentina/Buenos_Aires')::date)
        else (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date end as counts_day
    from public.received_movements m
    where (m.campaign_id=p_campaign_id or m.campaign_id is null) and m.direction='in' and m.reversed_at is null
      and m.status in ('unidentified','identified','partially_applied')
  )
  select coalesce(jsonb_agg(jsonb_build_object('draw_id',d.id,'name',d.name,'draw_date',d.draw_date,
      'payment_cutoff_at',d.payment_cutoff_at,'movements',x.movements,'amount',x.amount)
      order by d.payment_cutoff_at,d.id),'[]')
    into v_cutoff
    from public.draws d
    cross join lateral (select count(*) as movements,coalesce(sum(p.gross_amount),0) as amount from pending p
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
