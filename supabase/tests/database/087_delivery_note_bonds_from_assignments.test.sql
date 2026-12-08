-- SAN-191: delivery_note_items is gone; the bonds of a note are the bond_assignments with its delivery_note_id.
-- A hand-assembled pata is delivered as the pata bond alone (its legs are rebuilt from bond_groups at read time),
-- and a reassignment / return keeps the original note listing the bond.
begin;
select plan(13);

insert into auth.users(id, email) values ('a8700000-0000-0000-0000-000000000001', 'san191@example.com');
insert into public.profiles(id, auth_user_id, full_name, email, status)
values ('b8700000-0000-0000-0000-000000000001', 'a8700000-0000-0000-0000-000000000001', 'SAN191', 'san191@example.com', 'active');
insert into public.user_roles(user_id, role_id)
select 'b8700000-0000-0000-0000-000000000001', id from public.roles where name = 'admin';
insert into auth.users(id, email) values ('a8700000-0000-0000-0000-000000000002', 'san191-ana@example.com');
insert into public.profiles(id, auth_user_id, full_name, email, status)
values ('b8700000-0000-0000-0000-000000000002', 'a8700000-0000-0000-0000-000000000002', 'SAN191 Ana', 'san191-ana@example.com', 'active');
insert into public.user_roles(user_id, role_id)
select 'b8700000-0000-0000-0000-000000000002', id from public.roles where name = 'collector';
create function pg_temp.act_ana() returns void language sql as $$
  select set_config('request.jwt.claims', '{"sub":"a8700000-0000-0000-0000-000000000002","role":"authenticated"}', true) $$;
grant execute on function pg_temp.act_ana() to authenticated;
create function pg_temp.act() returns void language sql as $$
  select set_config('request.jwt.claims', '{"sub":"a8700000-0000-0000-0000-000000000001","role":"authenticated"}', true) $$;
grant execute on function pg_temp.act() to authenticated;

create temp table ids(k text primary key, id uuid not null default gen_random_uuid());
grant select, insert on ids to authenticated;
insert into ids(k) select unnest(array['camp', 'ana', 'beto', 'pata', 'leg1', 'leg2', 'simple']);
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where ids.k = $1 $$;
grant execute on function pg_temp.id(text) to authenticated;

insert into public.campaigns(id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values (pg_temp.id('camp'), 'SAN191', 100, 1, 100, 'base_number');
update public.campaigns set status = 'active', starts_at = date '2026-01-01', ends_at = date '2027-12-31' where id = pg_temp.id('camp');
insert into public.collectors(id, display_name, user_profile_id) values
  (pg_temp.id('ana'), 'Ana', 'b8700000-0000-0000-0000-000000000002'), (pg_temp.id('beto'), 'Beto', null);
insert into public.bonds(id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
values (pg_temp.id('pata'), pg_temp.id('camp'), 'pata', 'manual_grouping', 2, 200, 'available'),
  (pg_temp.id('leg1'), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available'),
  (pg_temp.id('leg2'), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available'),
  (pg_temp.id('simple'), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available');
insert into public.bond_groups(pata_bond_id, member_bond_id, grouped_by)
values (pg_temp.id('pata'), pg_temp.id('leg1'), 'b8700000-0000-0000-0000-000000000001'),
  (pg_temp.id('pata'), pg_temp.id('leg2'), 'b8700000-0000-0000-0000-000000000001');

select hasnt_table('public', 'delivery_note_items', 'delivery_note_items no longer exists');
select has_index('public', 'bond_assignments', 'bond_assignments_note_bond_key', 'a bond appears once per note');

select pg_temp.act();
set local role authenticated;
insert into ids(k, id) select 'n1', public.bond_deliver(pg_temp.id('camp'), pg_temp.id('ana'),
  array[pg_temp.id('pata'), pg_temp.id('simple')], null, 'san191-deliver');
select is((select array_agg(bond_id order by bond_id) from public.bond_assignments where delivery_note_id = pg_temp.id('n1')),
  (select array_agg(id order by id) from ids where k in ('pata', 'simple')),
  'the delivery note lists the pata (not its legs) and the simple bond');
select is((select count(*)::int from public.bond_assignments where bond_id in (pg_temp.id('leg1'), pg_temp.id('leg2'))), 0,
  'the legs of the pata have no assignment of their own');

insert into ids(k, id) select 'n2', public.bond_reassign(pg_temp.id('camp'), pg_temp.id('beto'),
  array[pg_temp.id('pata')], null, 'san191-reassign');
select is((select array_agg(bond_id order by bond_id) from public.bond_assignments where delivery_note_id = pg_temp.id('n1')),
  (select array_agg(id order by id) from ids where k in ('pata', 'simple')),
  'after the reassignment the original note still lists the same bonds');
select is((select array_agg(bond_id) from public.bond_assignments where delivery_note_id = pg_temp.id('n2')),
  array[pg_temp.id('pata')], 'the reassignment note lists the pata');

-- Collector Ana (RLS): still sees her own old note's bonds, none of Beto's note, and assignments match notes.
select pg_temp.act_ana();
select is((select count(*)::int from public.bond_assignments where delivery_note_id = pg_temp.id('n1')), 2,
  'collector Ana still sees the 2 rows of her own note after the reassignment');
select is((select count(*)::int from public.bond_assignments where delivery_note_id = pg_temp.id('n2')), 0,
  'collector Ana sees no row of the note issued to Beto');
select is((select count(*)::int from public.bond_assignments where delivery_note_id is not null),
  (select count(*)::int from public.bond_assignments a join public.delivery_notes n on n.id = a.delivery_note_id),
  'every assignment with a note Ana sees belongs to a note she sees');
select pg_temp.act();

insert into ids(k, id) select 'n3', public.bond_return(pg_temp.id('camp'), array[pg_temp.id('pata')], null, 'san191-return');
select is((select count(*)::int from public.bond_assignments where delivery_note_id = pg_temp.id('n3')
    and assignment_type = 'return' and bond_id = pg_temp.id('pata')), 1, 'the return note lists the returned pata');
select is((select count(*)::int from public.bond_assignments where delivery_note_id = pg_temp.id('n2')), 1,
  'the reassignment note still lists the pata after the return');
select is((select array_agg(member_bond_id order by member_bond_id) from public.bond_groups where pata_bond_id = pg_temp.id('pata')),
  (select array_agg(id order by id) from ids where k in ('leg1', 'leg2')), 'the pata legs are still rebuilt from bond_groups');
reset role;

select throws_ok(
  format($$insert into public.bond_assignments(campaign_id, bond_id, collector_id, assignment_type, status, returned_at, created_by, delivery_note_id)
    values (%L, %L, %L, 'delivery', 'returned', now(), 'b8700000-0000-0000-0000-000000000001', %L)$$,
    pg_temp.id('camp'), pg_temp.id('simple'), pg_temp.id('ana'), pg_temp.id('n1')),
  '23505', null, 'the same bond cannot be on a note twice');

select * from finish();
rollback;
