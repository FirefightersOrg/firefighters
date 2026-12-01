-- SAN-181: a collector reads the legs (and their numbers) of a manual pata they currently hold, and nothing
-- else: not the legs of another collector's pata, not a leg ungrouped from their pata, not without
-- bond.view_own. Staff keep their global read.
begin;
select plan(12);

-- Users: 1 collector A, 2 collector B, 3 linked to collector C but without any role, 4 operator.
insert into auth.users(id, email)
select ('a8200000-0000-0000-0000-00000000000' || n)::uuid, 'san181-' || n || '@example.com' from generate_series(1, 4) n;
insert into public.profiles(id, auth_user_id, full_name, email, status)
select ('b8200000-0000-0000-0000-00000000000' || n)::uuid, ('a8200000-0000-0000-0000-00000000000' || n)::uuid,
  'SAN181 ' || n, 'san181-' || n || '@example.com', 'active' from generate_series(1, 4) n;
insert into public.user_roles(user_id, role_id)
select ('b8200000-0000-0000-0000-00000000000' || v.n)::uuid, r.id
from (values (1, 'collector'), (2, 'collector'), (4, 'operator')) v(n, name)
join public.roles r on r.name = v.name;

create function pg_temp.act(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a8200000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true) $$;
grant execute on function pg_temp.act(int) to authenticated, anon;

create temp table ids(k text primary key, id uuid not null default gen_random_uuid());
grant select on ids to authenticated, anon;
insert into ids(k) select unnest(array['camp', 'ca', 'cb', 'cc', 'pata_a', 'leg_a1', 'leg_a2', 'leg_gone',
  'pata_b', 'leg_b', 'pata_c', 'leg_c']);
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where ids.k = $1 $$;
grant execute on function pg_temp.id(text) to authenticated, anon;
create function pg_temp.actor() returns uuid language sql immutable as $$ select 'b8200000-0000-0000-0000-000000000004'::uuid $$;

insert into public.campaigns(id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values (pg_temp.id('camp'), 'SAN181', 100, 1, 100, 'base_number');
insert into public.collectors(id, display_name, user_profile_id, status) values
  (pg_temp.id('ca'), 'SAN181 A', 'b8200000-0000-0000-0000-000000000001', 'active'),
  (pg_temp.id('cb'), 'SAN181 B', 'b8200000-0000-0000-0000-000000000002', 'active'),
  (pg_temp.id('cc'), 'SAN181 C', 'b8200000-0000-0000-0000-000000000003', 'active');

-- Patas held by A, B and C; legs are never assigned to a collector themselves (as bond_deliver leaves them).
insert into public.bonds(id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status, current_collector_id)
select pg_temp.id(p.k), pg_temp.id('camp'), 'pata', 'manual_grouping', 2, 200, 'available', pg_temp.id(p.c)
from (values ('pata_a', 'ca'), ('pata_b', 'cb'), ('pata_c', 'cc')) p(k, c);
insert into public.bonds(id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
select pg_temp.id(k), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available'
from unnest(array['leg_a1', 'leg_a2', 'leg_gone', 'leg_b', 'leg_c']) k;
insert into public.bond_numbers(campaign_id, bond_id, number_value, number_kind)
select pg_temp.id('camp'), pg_temp.id(v.k), v.n, 'base'
from (values ('leg_a1', 11), ('leg_a2', 12), ('leg_gone', 13), ('leg_b', 21), ('leg_c', 31)) v(k, n);
-- A leg that left A's pata before the current legs joined: its membership is closed.
insert into public.bond_groups(pata_bond_id, member_bond_id, grouped_by, grouped_at, ungrouped_at, ungrouped_by, reason)
values (pg_temp.id('pata_a'), pg_temp.id('leg_gone'), pg_temp.actor(), now() - interval '2 days',
  now() - interval '1 day', pg_temp.actor(), 'SAN181 ungrouped');
insert into public.bond_groups(pata_bond_id, member_bond_id, grouped_by)
select pg_temp.id(v.p), pg_temp.id(v.m), pg_temp.actor()
from (values ('pata_a', 'leg_a1'), ('pata_a', 'leg_a2'), ('pata_b', 'leg_b'), ('pata_c', 'leg_c')) v(p, m);

-- 1. Function shape and grants -------------------------------------------------------------------------
select ok((select prosecdef from pg_proc where oid = 'public.bond_is_own_pata_member(uuid)'::regprocedure),
  'bond_is_own_pata_member is SECURITY DEFINER');
select ok((select proconfig @> array['search_path=""'] from pg_proc where oid = 'public.bond_is_own_pata_member(uuid)'::regprocedure),
  'bond_is_own_pata_member has an empty search_path');
select ok(has_function_privilege('authenticated', 'public.bond_is_own_pata_member(uuid)', 'execute')
    and not has_function_privilege('anon', 'public.bond_is_own_pata_member(uuid)', 'execute')
    and not has_function_privilege('service_role', 'public.bond_is_own_pata_member(uuid)', 'execute'),
  'bond_is_own_pata_member is granted to authenticated only');

-- 2. Collector A ---------------------------------------------------------------------------------------
select pg_temp.act(1);
set local role authenticated;
select is((select array_agg(id order by id) from public.bonds where campaign_id = pg_temp.id('camp')),
  (select array_agg(id order by id) from ids where k in ('pata_a', 'leg_a1', 'leg_a2')),
  'collector A sees its pata and the legs it currently groups');
select is((select array_agg(number_value order by number_value) from public.bond_numbers where campaign_id = pg_temp.id('camp')),
  array[11, 12], 'collector A sees the numbers of its pata''s legs');
select is((select count(*)::int from public.bonds where id = pg_temp.id('leg_gone')), 0,
  'a leg ungrouped from the pata is not visible');
select is((select count(*)::int from public.bonds where id in (pg_temp.id('leg_b'), pg_temp.id('pata_b'))), 0,
  'collector A does not see the pata of B or its leg');
select is(public.bond_is_own_pata_member(pg_temp.id('leg_b')), false, 'the helper answers false for a foreign leg');
reset role;

-- 3. Collector B ---------------------------------------------------------------------------------------
select pg_temp.act(2);
set local role authenticated;
select is((select array_agg(number_value order by number_value) from public.bond_numbers where campaign_id = pg_temp.id('camp')),
  array[21], 'collector B sees only the number of its own pata''s leg');
reset role;

-- 4. Linked login without bond.view_own ----------------------------------------------------------------
select pg_temp.act(3);
set local role authenticated;
select is((select count(*)::int from public.bonds where campaign_id = pg_temp.id('camp')), 0,
  'a linked login without bond.view_own sees no pata and no leg');
select is(public.bond_is_own_pata_member(pg_temp.id('leg_c')), false, 'the helper requires bond.view_own');
reset role;

-- 5. Staff ---------------------------------------------------------------------------------------------
select pg_temp.act(4);
set local role authenticated;
select is((select count(*)::int from public.bonds where campaign_id = pg_temp.id('camp')), 8,
  'the operator keeps the global read');
reset role;

select * from finish();
rollback;
