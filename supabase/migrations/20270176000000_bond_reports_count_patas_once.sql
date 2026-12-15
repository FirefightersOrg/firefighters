-- SAN-180: while a manual pata is active, its member bonds are counted only through the pata. A member keeps its own
-- stored status (`available`: the bonds trigger forbids moving it while grouped), so the inventory counted it as an
-- available bond with its value, and the pata again with the value of all its members. Both bond reports (the
-- campaign home reads report_bonds_by_status) now leave out the active members of a manual pata; once ungrouped, a
-- bond counts on its own again. Same columns, permissions and filters.

-- (latest: 20270101000000)
create or replace function public.report_bonds_by_status(
  p_campaign_id uuid,
  p_collector_id uuid default null,
  p_kind text default null,
  p_commercial_status text default null,
  p_financial_status text default null
) returns table (commercial_status text, financial_status text, bond_count bigint, total_value text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_operational(p_campaign_id);
  return query
  select b.commercial_status, b.financial_status_snapshot, count(*), coalesce(sum(b.total_value), 0)::numeric(14,2)::text
  from public.bonds b
  where b.campaign_id = p_campaign_id
    -- SAN-180: an active member of a manual pata counts through its pata.
    and not exists (select 1 from public.bond_groups g where g.member_bond_id = b.id and g.ungrouped_at is null)
    and (p_collector_id is null or b.current_collector_id = p_collector_id)
    and (p_kind is null or b.kind = p_kind)
    and (p_commercial_status is null or b.commercial_status = p_commercial_status)
    and (p_financial_status is null or b.financial_status_snapshot = p_financial_status)
  group by b.commercial_status, b.financial_status_snapshot
  order by b.commercial_status, b.financial_status_snapshot;
end $$;

-- (latest: 20270101000000)
create or replace function public.report_bonds_by_collector(
  p_campaign_id uuid,
  p_collector_id uuid default null,
  p_kind text default null,
  p_commercial_status text default null,
  p_financial_status text default null
) returns table (
  collector_id uuid, collector_name text, bond_count bigint, delivered_count bigint,
  sold_count bigint, returned_count bigint, total_value text, sold_value text
)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.report_require_operational(p_campaign_id);
  return query
  select b.current_collector_id, c.display_name, count(*),
    count(*) filter (where b.commercial_status = 'delivered_to_collector'),
    count(*) filter (where b.commercial_status in ('sold', 'closed')),
    count(*) filter (where b.commercial_status = 'returned'),
    coalesce(sum(b.total_value), 0)::numeric(14,2)::text,
    coalesce(sum(b.total_value) filter (where b.commercial_status in ('sold', 'closed')), 0)::numeric(14,2)::text
  from public.bonds b
  left join public.collectors c on c.id = b.current_collector_id
  where b.campaign_id = p_campaign_id
    -- SAN-180: an active member of a manual pata counts through its pata.
    and not exists (select 1 from public.bond_groups g where g.member_bond_id = b.id and g.ungrouped_at is null)
    and (p_collector_id is null or b.current_collector_id = p_collector_id)
    and (p_kind is null or b.kind = p_kind)
    and (p_commercial_status is null or b.commercial_status = p_commercial_status)
    and (p_financial_status is null or b.financial_status_snapshot = p_financial_status)
  group by b.current_collector_id, c.display_name
  order by c.display_name nulls last, b.current_collector_id;
end $$;
