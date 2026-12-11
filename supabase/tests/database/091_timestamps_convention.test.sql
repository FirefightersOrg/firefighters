-- SAN-188: timestamp convention. created_at on every non-join table (immutable), updated_at kept
-- by the single generic trigger on every table whose rows change, no deleted_at, no manual
-- assignment of updated_at in any function.
begin;
select plan(20);

create temporary table convention (
  table_name text primary key, created boolean not null, updated boolean not null
);
insert into convention
select c.relname,
  exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'created_at' and not a.attisdropped),
  exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'updated_at' and not a.attisdropped)
from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r';

-- 1. created_at ---------------------------------------------------------------------------------
select is(
  (select coalesce(array_agg(table_name::text order by table_name), '{}') from convention
   where not created),
  array['payment_installments', 'permissions', 'role_permissions', 'roles'],
  'only join and catalog tables have no created_at (user_roles has it)');
select is(
  (select coalesce(array_agg(c.table_name::text order by c.table_name), '{}') from convention c
   where c.created and not exists (
     select 1 from pg_attribute a
     where a.attrelid = ('public.' || c.table_name)::regclass and a.attname = 'created_at'
       and a.attnotnull and a.atttypid = 'timestamptz'::regtype
       and pg_get_expr((select d.adbin from pg_attrdef d where d.adrelid = a.attrelid and d.adnum = a.attnum),
                       a.attrelid) = 'now()')),
  '{}'::text[],
  'created_at is timestamptz not null default now() on every table that has it');

-- 2. updated_at ---------------------------------------------------------------------------------
select is(
  (select array_agg(table_name::text order by table_name) from convention where updated),
  array['bond_assignments', 'bond_groups', 'bond_numbers', 'bonds', 'buyers', 'campaigns',
        'collector_ledger_entries', 'collectors', 'commission_rules', 'draw_rosters', 'draws',
        'import_session_items', 'import_sessions', 'ingestion_events', 'installments', 'movement_allocations', 'movement_claims', 'movement_settings', 'payer_account_buyers', 'payer_accounts', 'payment_plans', 'payments',
        'prize_awards', 'prizes', 'profiles', 'received_movements', 'sales', 'settlements', 'winning_numbers'],
  'updated_at exists on exactly the tables whose rows change');
select is(
  (select array_agg(table_name::text order by table_name) from convention where created and not updated),
  array['audit_log', 'delivery_notes', 'draw_roster_entries', 'prize_delivery_reversals',
        'settlement_corrections', 'user_roles'],
  'the append-only tables (and user_roles) have created_at but no updated_at');
select is(
  (select coalesce(array_agg(c.table_name::text order by c.table_name), '{}') from convention c
   where c.updated and not exists (
     select 1 from pg_trigger t
     where t.tgrelid = ('public.' || c.table_name)::regclass and t.tgname = 'zz_set_updated_at'
       and t.tgfoid = 'public.set_updated_at'::regproc
       and (t.tgtype & 2) <> 0 and (t.tgtype & 16) <> 0 and (t.tgtype & 4) <> 0)),
  '{}'::text[],
  'every table with updated_at has the BEFORE INSERT OR UPDATE trigger zz_set_updated_at');
select is(
  (select coalesce(array_agg(c.relname::text order by c.relname), '{}') from pg_trigger t
   join pg_class c on c.oid = t.tgrelid
   where t.tgfoid = 'public.set_updated_at'::regproc and not exists (
     select 1 from convention v where v.table_name = c.relname and v.updated)),
  '{}'::text[],
  'set_updated_at is only attached to tables that have updated_at');
select is(
  (select coalesce(array_agg(c.table_name::text order by c.table_name), '{}') from convention c
   where c.updated and exists (
     select 1 from pg_trigger t
     where t.tgrelid = ('public.' || c.table_name)::regclass and not t.tgisinternal
       and (t.tgtype & 2) <> 0 and t.tgname > 'zz_set_updated_at')),
  '{}'::text[],
  'zz_set_updated_at sorts last among the BEFORE triggers of its table');

-- 3. created_at immutability -------------------------------------------------------------------
select is(
  (select coalesce(array_agg(c.table_name::text order by c.table_name), '{}') from convention c
   where c.created and c.table_name not in
       ('audit_log', 'delivery_notes', 'draw_roster_entries', 'prize_delivery_reversals', 'settlement_corrections')
     and not exists (
       select 1 from pg_trigger t
       where t.tgrelid = ('public.' || c.table_name)::regclass and t.tgname = 'zy_guard_created_at'
         and t.tgfoid = 'public.guard_created_at'::regproc and (t.tgtype & 16) <> 0)),
  '{}'::text[],
  'every updatable table with created_at has the zy_guard_created_at trigger');
select is(
  (select coalesce(array_agg(c.table_name::text order by c.table_name), '{}') from convention c
   where c.table_name in ('audit_log', 'delivery_notes', 'draw_roster_entries', 'prize_delivery_reversals', 'settlement_corrections')
     and not exists (
       select 1 from pg_trigger t
       where t.tgrelid = ('public.' || c.table_name)::regclass and not t.tgisinternal
         and (t.tgtype & 2) <> 0 and (t.tgtype & 16) <> 0)),
  '{}'::text[],
  'every append-only table has a BEFORE UPDATE trigger that rejects changes');

-- 4. no deleted_at; no manual updated_at ---------------------------------------------------------
select is(
  (select count(*)::int from information_schema.columns
   where table_schema = 'public' and column_name = 'deleted_at'),
  0, 'no table has a deleted_at column');
select is(
  (select coalesce(array_agg(p.oid::regprocedure::text order by p.proname), '{}')
   from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prokind in ('f', 'p')
     and p.proname <> 'set_updated_at'
     and p.prosrc ~* '(\mupdated_at\s*:=|\mnew\.updated_at\s*=[^=]|\mset\s+updated_at\s*=|,\s*updated_at\s*=)'),
  '{}'::text[],
  'no function assigns updated_at by hand (set_updated_at owns it)');

-- 5. behaviour ----------------------------------------------------------------------------------
insert into auth.users (id, email) values ('a6880000-0000-0000-0000-000000000001', 'san188@example.com');
insert into public.profiles (id, auth_user_id, full_name, email, status)
values ('b6880000-0000-0000-0000-000000000001', 'a6880000-0000-0000-0000-000000000001', 'SAN-188',
  'san188@example.com', 'active');
insert into public.user_roles (user_id, role_id)
select 'b6880000-0000-0000-0000-000000000001', id from public.roles where name = 'admin';
insert into public.campaigns (id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values ('c6880000-0000-0000-0000-000000000001', 'SAN-188', 60000, 10, 6000, 'base_number');
insert into public.buyers (id, type, first_name, last_name)
values ('d6880000-0000-0000-0000-000000000001', 'individual', 'San', 'Buyer');
insert into public.collectors (id, display_name) values ('e6880000-0000-0000-0000-000000000001', 'Collector');

select is(
  (select created_at from public.campaigns where id = 'c6880000-0000-0000-0000-000000000001'),
  now(), 'created_at defaults to now() on insert');

-- Age updated_at without triggers, then a no-op update must bring it back to now(): the trigger
-- is what sets it (now() is fixed inside the test transaction).
create function pg_temp.age(t text, k text) returns void language plpgsql as $$
begin
  set local session_replication_role = replica;
  execute format('update public.%I set updated_at = %L where %s', t, '2000-01-01', k);
  set local session_replication_role = origin;
end $$;
select pg_temp.age('campaigns', 'id = ''c6880000-0000-0000-0000-000000000001''');
update public.campaigns set name = 'SAN-188 renamed' where id = 'c6880000-0000-0000-0000-000000000001';
select is((select updated_at from public.campaigns where id = 'c6880000-0000-0000-0000-000000000001'),
  now(), 'campaigns (guard sets nothing itself): updated_at advances');
select pg_temp.age('buyers', 'id = ''d6880000-0000-0000-0000-000000000001''');
update public.buyers set phone = '123' where id = 'd6880000-0000-0000-0000-000000000001';
select is((select updated_at from public.buyers where id = 'd6880000-0000-0000-0000-000000000001'),
  now(), 'buyers: updated_at advances');
select pg_temp.age('collectors', 'id = ''e6880000-0000-0000-0000-000000000001''');
update public.collectors set phone = '123' where id = 'e6880000-0000-0000-0000-000000000001';
select is((select updated_at from public.collectors where id = 'e6880000-0000-0000-0000-000000000001'),
  now(), 'collectors: updated_at advances');
select pg_temp.age('profiles', 'id = ''b6880000-0000-0000-0000-000000000001''');
update public.profiles set full_name = 'SAN-188 b' where id = 'b6880000-0000-0000-0000-000000000001';
select is((select updated_at from public.profiles where id = 'b6880000-0000-0000-0000-000000000001'),
  now(), 'profiles (no guard): updated_at advances');

-- A caller-supplied updated_at is overridden by the trigger.
update public.buyers set phone = '456', updated_at = '1999-01-01'
where id = 'd6880000-0000-0000-0000-000000000001';
select is((select updated_at from public.buyers where id = 'd6880000-0000-0000-0000-000000000001'),
  now(), 'a manually supplied updated_at is ignored');

select throws_ok(
  $$update public.campaigns set created_at = created_at - interval '1 day'
    where id = 'c6880000-0000-0000-0000-000000000001'$$,
  '23001', null, 'created_at of campaigns cannot be changed');
select throws_ok(
  $$update public.profiles set created_at = created_at - interval '1 day'
    where id = 'b6880000-0000-0000-0000-000000000001'$$,
  '23001', null, 'created_at of profiles (no guard of its own) cannot be changed');
select throws_ok(
  $$update public.user_roles set created_at = created_at - interval '1 day'
    where user_id = 'b6880000-0000-0000-0000-000000000001'$$,
  '23001', null, 'created_at of user_roles cannot be changed');

select * from finish();
rollback;
