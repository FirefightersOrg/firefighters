-- SAN-216 (S1-15, part 2): reports of received money (design 8.4). Five read-only reader functions per campaign, all
-- gated by movement.view AND report.view_financial AND campaign.view (admin and treasurer). No payer data leaves any of
-- them (no payer account fields, concept, payload or collector note): bond numbers and collector names only.
-- None takes a lock. The pending "confirmed payments not verified against the statement" report is SAN-225.

-- Estimated commission of one payment: the settlement's own expression (settlement_application_commission per applied
-- installment, current rules at payment_date). Shared by settlement_attachable_payments and the reports so both agree.
-- Internal: revoked from everyone; only definer functions call it.
create function public.payment_estimated_commission(p_payment_id uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(public.settlement_application_commission(p.campaign_id,p.collector_id,p.payment_date,s.payment_mode,
    i.installment_number,pp.installment_count,pi.amount_applied,i.amount)),0)
  from public.payments p join public.sales s on s.id=p.sale_id
  join public.payment_installments pi on pi.payment_id=p.id
  join public.installments i on i.id=pi.installment_id
  join public.payment_plans pp on pp.id=i.payment_plan_id
  where p.id=p_payment_id
$$;
revoke all on function public.payment_estimated_commission(uuid) from public,anon,authenticated,service_role;

-- settlement_attachable_payments (20270153) with the commission column read from the shared helper. Same signature,
-- same ACL (create or replace keeps it).
create or replace function public.settlement_attachable_payments(p_settlement_id uuid)
returns table(payment_id uuid,sale_id uuid,bond_number integer,method text,amount numeric,payment_date date,paid_at timestamptz,confirmed_at timestamptz,operation_number text,age_days integer,estimated_commission numeric,received_movement_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare v_set public.settlements;
begin
  if not public.settlement_can_read() then raise exception 'settlement.view required' using errcode='42501'; end if;
  select * into v_set from public.settlements where id=p_settlement_id;
  if not found then raise exception 'settlement not found' using errcode='P0002'; end if;
  return query select p.id,p.sale_id,
    (select min(n.number_value)::integer from public.bond_numbers n where n.bond_id=s.bond_id and n.number_kind='base'),
    p.payment_method,p.amount,p.payment_date,p.paid_at,p.confirmed_at,m.operation_number,
    ((now() at time zone 'America/Argentina/Buenos_Aires')::date-p.payment_date)::integer,
    public.payment_estimated_commission(p.id),p.received_movement_id
    from public.payments p join public.sales s on s.id=p.sale_id join public.received_movements m on m.id=p.received_movement_id
    where p.status='confirmed' and p.settlement_id is null and p.campaign_id=v_set.campaign_id and p.collector_id=v_set.collector_id
    order by p.payment_date,p.id;
end $$;

-- Gate shared by the five readers: movement.view and report.view_financial and campaign.view (42501), then the campaign (P0002).
create function public.report_require_movements(p_campaign_id uuid) returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not (coalesce(public.has_permission('movement.view'),false) and coalesce(public.has_permission('report.view_financial'),false)
    and coalesce(public.has_permission('campaign.view'),false)) then
    raise exception 'permission denied: movement.view, report.view_financial and campaign.view are required' using errcode='42501';
  end if;
  if not exists (select 1 from public.campaigns where id=p_campaign_id) then
    raise exception 'campaign not found' using errcode='P0002';
  end if;
end $$;
revoke all on function public.report_require_movements(uuid) from public,anon,authenticated,service_role;

-- A. Inbox ageing: movements waiting in the inbox (same scope and remainder as movement_inbox, including the ones with
-- no campaign yet) by age of paid_at in Buenos Aires days and by status. Only groups that exist are returned.
create function public.report_movement_inbox_aging(p_campaign_id uuid)
returns table(age_bucket text, status text, movement_count bigint, remainder_total text, without_campaign_count bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_movements(p_campaign_id);
  return query
  with base as (
    select m.status,m.campaign_id,
      ((now() at time zone 'America/Argentina/Buenos_Aires')::date-(m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date) as age,
      m.gross_amount-coalesce((select sum(a.amount) from public.movement_allocations a
        where a.movement_id=m.id and a.status in ('proposed','applied')),0) as remainder
    from public.received_movements m
    where (m.campaign_id=p_campaign_id or m.campaign_id is null) and m.direction='in' and m.reversed_at is null
      and m.status in ('unidentified','identified','partially_applied')
  ), bucketed as (
    select b.*,case when b.age<=1 then '0_1' when b.age<=7 then '2_7' when b.age<=15 then '8_15' when b.age<=30 then '16_30' else 'over_30' end as bucket
    from base b
  )
  select b.bucket,b.status,count(*),coalesce(sum(b.remainder),0)::numeric(14,2)::text,count(*) filter (where b.campaign_id is null)
  from bucketed b group by b.bucket,b.status
  order by array_position(array['0_1','2_7','8_15','16_30','over_30'],b.bucket),
    array_position(array['unidentified','identified','partially_applied'],b.status);
end $$;

-- B. Cash held by collectors, per collector, from the same rows the portal and the cash screen use. Overdue follows
-- movement_cash_overdue_days() (movement settings).
create function public.report_cash_in_custody(p_campaign_id uuid)
returns table(collector_id uuid, collector_name text, movement_count bigint, total_amount text, oldest_days_held integer, overdue_count bigint)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_movements(p_campaign_id);
  return query
  select c.collector_id,c.collector_name,count(*),coalesce(sum(c.amount),0)::numeric(14,2)::text,max(c.days_held),
    count(*) filter (where c.overdue)
  from public.movement_cash_custody_rows() c where c.campaign_id=p_campaign_id
  group by c.collector_id,c.collector_name order by c.collector_name,c.collector_id;
end $$;

-- C. Settlement delay: confirmed movement payments already rendered, per collector, days from paid_at to rendered_at (Buenos Aires dates).
-- Legacy payments (SAN-218) stay in: they are real rendered settlements and their paid_at is the declared payment_date.
create function public.report_settlement_delay(p_campaign_id uuid)
returns table(collector_id uuid, collector_name text, payment_count bigint, total_amount text, average_days numeric, max_days integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_movements(p_campaign_id);
  return query
  with d as (
    select p.collector_id,p.amount,
      ((p.rendered_at at time zone 'America/Argentina/Buenos_Aires')::date-(p.paid_at at time zone 'America/Argentina/Buenos_Aires')::date) as days
    from public.payments p
    where p.campaign_id=p_campaign_id and p.status='confirmed' and p.received_movement_id is not null
      and p.rendered_at is not null and p.paid_at is not null
  )
  select d.collector_id,c.display_name,count(*),coalesce(sum(d.amount),0)::numeric(14,2)::text,round(avg(d.days),1),max(d.days)::integer
  from d join public.collectors c on c.id=d.collector_id
  group by d.collector_id,c.display_name order by c.display_name,d.collector_id;
end $$;

-- D. Confirmed movement payments in no settlement yet (cash and transfers), per collector. The commission is an
-- estimate: current rules at payment_date, the same helper the settlement uses; rules can change before it closes.
create function public.report_confirmed_unsettled(p_campaign_id uuid)
returns table(collector_id uuid, collector_name text, payment_count bigint, total_amount text, oldest_age_days integer, estimated_commission text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_movements(p_campaign_id);
  return query
  with u as (
    select p.id,p.collector_id,p.amount,
      ((now() at time zone 'America/Argentina/Buenos_Aires')::date-(p.confirmed_at at time zone 'America/Argentina/Buenos_Aires')::date) as age
    from public.payments p
    where p.campaign_id=p_campaign_id and p.status='confirmed' and p.settlement_id is null and p.received_movement_id is not null
      and p.confirmed_at is not null
  )
  select u.collector_id,c.display_name,count(*),coalesce(sum(u.amount),0)::numeric(14,2)::text,max(u.age)::integer,
    coalesce(sum(public.payment_estimated_commission(u.id)),0)::numeric(14,2)::text
  from u join public.collectors c on c.id=u.collector_id
  group by u.collector_id,c.display_name order by c.display_name,u.collector_id;
end $$;

-- E. Movements vs payments. Per movement: gross = applied installments + proposed installments + returns + not applicable
-- + remainder (remainder = gross - live allocations, as in the inbox). Two differences are reported:
--   allocation_difference: unexplained money. Over-allocation (negative remainder) on any open movement, any remainder on a
--     movement that is closed (confirmed, returned, not applicable), and any live allocation on a reverted one.
--   payment_difference: live payments of the movement (not annulled or adjusted) minus its applied installment allocations.
-- Only movements with a non-zero difference are returned (the worst first, at most p_limit), then one 'total' row with the
-- figures of every movement of the campaign. Same formulas as section 7 of scripts/reconcile-backup.sql.
create function public.report_movement_reconciliation(p_campaign_id uuid, p_limit integer default 200)
returns table(row_kind text, movement_id uuid, status text, method text, paid_at timestamptz, collector_name text, bond_numbers integer[],
  movement_count bigint, gross_amount text, applied_installments text, proposed_installments text, returned_amount text,
  not_applicable_amount text, remainder text, live_payments text, allocation_difference text, payment_difference text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_movements(p_campaign_id);
  if p_limit is null or p_limit not between 1 and 1000 then
    raise exception 'invalid limit' using errcode='22023';
  end if;
  return query
  with f as (
    select m.id,m.status,m.method,m.paid_at,m.collector_id,m.gross_amount,m.reversed_at,
      coalesce(sum(a.amount) filter (where a.kind='installment' and a.status='applied'),0) as applied,
      coalesce(sum(a.amount) filter (where a.kind='installment' and a.status='proposed'),0) as proposed,
      coalesce(sum(a.amount) filter (where a.kind='return' and a.status in ('proposed','applied')),0) as ret,
      coalesce(sum(a.amount) filter (where a.kind='not_applicable' and a.status in ('proposed','applied')),0) as na,
      coalesce(sum(a.amount) filter (where a.status in ('proposed','applied')),0) as live_alloc,
      coalesce((select sum(p.amount) from public.payments p where p.received_movement_id=m.id and p.status not in ('annulled','adjusted')),0) as payments
    from public.received_movements m left join public.movement_allocations a on a.movement_id=m.id
    where m.campaign_id=p_campaign_id
    group by m.id
  ), g as (
    select f.*,f.gross_amount-f.live_alloc as rem,
      case when f.reversed_at is not null or f.status='reverted' then f.live_alloc
        when f.status in ('confirmed','returned','not_applicable') then f.gross_amount-f.live_alloc
        else least(f.gross_amount-f.live_alloc,0) end as alloc_diff,
      f.payments-f.applied as pay_diff
    from f
  ), shown as (
    select * from g where g.alloc_diff<>0 or g.pay_diff<>0 order by abs(g.alloc_diff)+abs(g.pay_diff) desc,g.id limit p_limit
  )
  select 'movement'::text,s.id,s.status,s.method,s.paid_at,c.display_name,
    array(select distinct bn.number_value from public.movement_allocations a join public.sales sl on sl.id=a.sale_id
      join public.bond_numbers bn on bn.bond_id=sl.bond_id and bn.number_kind='base'
      where a.movement_id=s.id and a.kind='installment' and a.status in ('proposed','applied') order by bn.number_value),
    1::bigint,s.gross_amount::numeric(14,2)::text,s.applied::numeric(14,2)::text,s.proposed::numeric(14,2)::text,s.ret::numeric(14,2)::text,
    s.na::numeric(14,2)::text,s.rem::numeric(14,2)::text,s.payments::numeric(14,2)::text,s.alloc_diff::numeric(14,2)::text,s.pay_diff::numeric(14,2)::text
  from shown s left join public.collectors c on c.id=s.collector_id
  union all
  select 'total',null,null,null,null,null,null::integer[],count(*),coalesce(sum(g.gross_amount),0)::numeric(14,2)::text,
    coalesce(sum(g.applied),0)::numeric(14,2)::text,coalesce(sum(g.proposed),0)::numeric(14,2)::text,coalesce(sum(g.ret),0)::numeric(14,2)::text,
    coalesce(sum(g.na),0)::numeric(14,2)::text,coalesce(sum(g.rem),0)::numeric(14,2)::text,coalesce(sum(g.payments),0)::numeric(14,2)::text,
    coalesce(sum(g.alloc_diff),0)::numeric(14,2)::text,coalesce(sum(g.pay_diff),0)::numeric(14,2)::text
  from g;
end $$;

revoke all on function public.report_movement_inbox_aging(uuid),public.report_cash_in_custody(uuid),public.report_settlement_delay(uuid),
  public.report_confirmed_unsettled(uuid),public.report_movement_reconciliation(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.report_movement_inbox_aging(uuid),public.report_cash_in_custody(uuid),public.report_settlement_delay(uuid),
  public.report_confirmed_unsettled(uuid),public.report_movement_reconciliation(uuid,integer) to authenticated;
