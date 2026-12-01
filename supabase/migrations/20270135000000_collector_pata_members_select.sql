-- SAN-181: a collector reads the legs of a manual pata they hold.
--
-- bond_deliver sets current_collector_id on the pata only (a member cannot be delivered alone), so under
-- the collector's own scope (bond.view_own) bonds_select hid every member. The portal's delivery note then
-- printed the pata with no numbers. A member is now visible to the collector who currently holds its pata,
-- while the membership is active. bond_numbers_select already follows the bond, so the member's numbers
-- become visible with it; nothing else changes (staff keep bond.view, other collectors see nothing).

-- RLS on bonds cannot query bonds again (recursive policy), so the check runs as definer. It carries the
-- own-scope permission like the other *_is_own_collector wrappers, and only answers a boolean.
create function public.bond_is_own_pata_member(p_bond_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.has_permission('bond.view_own')
    and exists (
      select 1
      from public.bond_groups g
      join public.bonds p on p.id = g.pata_bond_id
      where g.member_bond_id = p_bond_id
        and g.ungrouped_at is null
        and public.is_own_collector(p.current_collector_id)
    );
$$;
revoke all on function public.bond_is_own_pata_member(uuid) from public, anon, service_role;
grant execute on function public.bond_is_own_pata_member(uuid) to authenticated;

alter policy bonds_select on public.bonds
  using ((select public.has_permission('bond.view'))
    or ((select public.has_permission('bond.view_own'))
        and (public.is_own_collector(current_collector_id) or public.bond_is_own_pata_member(id))));
