-- SAN-193: rolled_back and removed are real statuses, validated_by is recorded, and a bond's
-- import is found through the items (distinct created_bond_id).
begin;
select plan(27);

-- auth ids / profiles: ...01 admin, ...02 operator
insert into auth.users (id, email)
select ('a8800000-0000-0000-0000-00000000000' || n)::uuid, 'state-' || n || '@example.com'
from generate_series(1, 2) as n;

insert into public.profiles (id, auth_user_id, full_name, email, status)
select ('b8800000-0000-0000-0000-00000000000' || n)::uuid,
  ('a8800000-0000-0000-0000-00000000000' || n)::uuid,
  'State user ' || n, 'state-' || n || '@example.com', 'active'
from generate_series(1, 2) as n;

insert into public.user_roles (user_id, role_id)
select v.profile_id::uuid, r.id
from (values
  ('b8800000-0000-0000-0000-000000000001', 'admin'),
  ('b8800000-0000-0000-0000-000000000002', 'operator')
) as v (profile_id, role_name)
join public.roles r on r.name = v.role_name;

create function pg_temp.act_as(p_n int) returns void language sql as $$
  select set_config(
    'request.jwt.claims',
    format('{"sub":"a8800000-0000-0000-0000-00000000000%s","role":"authenticated"}', p_n),
    true
  );
$$;
grant execute on function pg_temp.act_as(int) to authenticated, anon;

create temporary table ids (k text primary key, id uuid not null);
grant select, insert on ids to authenticated, anon, service_role;
create function pg_temp.id(p_k text) returns uuid language sql stable as $$
  select id from ids where k = p_k;
$$;
grant execute on function pg_temp.id(text) to authenticated, anon, service_role;
create function pg_temp.session_bonds(p_k text) returns setof uuid language sql stable as $$
  select distinct created_bond_id from public.import_session_items
  where import_session_id = pg_temp.id(p_k) and created_bond_id is not null;
$$;
grant execute on function pg_temp.session_bonds(text) to authenticated, anon, service_role;

with c as (
  insert into public.campaigns
    (name, simple_bond_value, installment_count, installment_value, barcode_mode,
     starts_at, ends_at)
  values ('States', 60000, 10, 6000, 'manual_mapping', '2026-03-01 00:00-03', '2026-12-31 23:59:59-03')
  returning id
)
insert into ids select 'c-states', c.id from c;

set local role authenticated;
select pg_temp.act_as(2);

insert into ids select 's1', public.import_session_create(pg_temp.id('c-states'), 'csv_file', 'states.csv');
select public.import_session_add_items(pg_temp.id('s1'), $$[
  {"row_number":2,"item_type":"simple","base_number":10,"barcode":"B-10"},
  {"row_number":3,"item_type":"simple","base_number":11,"barcode":"B-11"},
  {"row_number":4,"item_type":"pata","group_key":"P1","base_number":20,"barcode":"P1-20"},
  {"row_number":5,"item_type":"pata","group_key":"P1","base_number":21,"barcode":"P1-21"}
]$$::jsonb);
insert into ids select 'i-removed', id from public.import_session_items
where import_session_id = pg_temp.id('s1') and row_number = 3;

-- A removed item has its own status; revalidation never revives it.
select is(
  (public.import_session_remove_item(pg_temp.id('i-removed'), 'duplicado') ->> 'removed_items')::int,
  1, 'the summary counts the removed item'
);
select is(
  (select status || ':' || (removed_at is not null) || ':' || coalesce(error_code, '-')
   from public.import_session_items where id = pg_temp.id('i-removed')),
  'removed:true:-', 'removing an item sets status removed and removed_at'
);
select is(
  (public.import_session_summary(pg_temp.id('s1')) ->> 'live_items')::int,
  3, 'live items exclude the removed one'
);
select throws_ok(
  $$select public.import_session_remove_item(pg_temp.id('i-removed'), 'again')$$,
  '55000', null, 'a removed item cannot be removed again'
);

-- validated_by is recorded when the session is validated.
select is(
  public.import_session_validate(pg_temp.id('s1')) ->> 'status', 'validated', 'the batch validates'
);
select is(
  (select validated_by from public.import_sessions where id = pg_temp.id('s1')),
  'b8800000-0000-0000-0000-000000000002'::uuid, 'validated_by is the validating user'
);
select is(
  (select status from public.import_session_items where id = pg_temp.id('i-removed')),
  'removed', 'validation keeps the removed item removed'
);

-- Confirm: the bonds are reachable only through the items; a pata's rows share one bond.
select is(
  (public.import_session_confirm(pg_temp.id('s1')) ->> 'bonds_created')::int,
  2, 'confirming creates one simple bond and one pata'
);
select is(
  (select count(distinct created_bond_id)::int from public.import_session_items
   where import_session_id = pg_temp.id('s1')),
  2, 'two distinct bonds are linked from the items'
);
select is(
  (select count(*)::int from public.import_session_items
   where import_session_id = pg_temp.id('s1') and created_bond_id is not null),
  3, 'the three live rows are linked (the pata rows share their bond)'
);
select is(
  (select count(*)::int from public.import_session_items
   where import_session_id = pg_temp.id('s1') and status = 'removed' and created_bond_id is null),
  1, 'the removed item has no bond'
);
select is(
  (select validated_by from public.import_sessions where id = pg_temp.id('s1')),
  'b8800000-0000-0000-0000-000000000002'::uuid, 'validated_by survives the confirmation'
);

-- Rollback: confirmed -> rolled_back, bonds found through distinct created_bond_id.
select pg_temp.act_as(1);
select lives_ok(
  $$select public.import_session_rollback(pg_temp.id('s1'), 'wrong file', 'req-state')$$,
  'the admin rolls the import back'
);
select is(
  (select status || ':' || (rolled_back_at is not null) || ':' || (confirmed_at is not null)
   from public.import_sessions where id = pg_temp.id('s1')),
  'rolled_back:true:true', 'the session is rolled_back and keeps confirmed_at'
);
select is(
  (select count(*)::int from public.bonds
   where id in (select pg_temp.session_bonds('s1')) and commercial_status = 'annulled'),
  2, 'both bonds are annulled'
);
select is(
  (select (new_value ->> 'status') || ':' || (new_value ->> 'bonds_annulled')
   from public.audit_log where action = 'import.rollback' and request_id = 'req-state'),
  'rolled_back:2', 'the rollback audit says rolled_back and counts distinct bonds'
);
select throws_ok(
  $$select public.import_session_rollback(pg_temp.id('s1'), 'again')$$,
  '55000', null, 'a rolled_back session cannot be rolled back again'
);

-- Table-level guarantees.
reset role;
select throws_ok(
  $$update public.import_sessions set status = 'confirmed' where id = pg_temp.id('s1')$$,
  '55000', null, 'rolled_back is final'
);
select throws_ok(
  $$update public.import_session_items set status = 'valid', removed_at = null, removed_by = null,
      remove_reason = null where id = pg_temp.id('i-removed')$$,
  '55000', null, 'a removed item cannot be revived'
);
select ok(
  not exists (select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'bonds' and column_name = 'import_session_id'),
  'bonds has no import_session_id'
);
select is(
  (select count(*)::int from public.import_sessions where status <> 'rolled_back' and rolled_back_at is not null),
  0, 'only rolled_back sessions carry rollback columns'
);
select is(
  (select count(*)::int from public.import_session_items where (status = 'removed') <> (removed_at is not null)),
  0, 'removed_at matches the removed status on every item'
);
-- The CHECK pairs themselves (write guards paused so only the constraints answer).
alter table public.import_sessions disable trigger import_sessions_guard_write;
alter table public.import_session_items disable trigger import_session_items_guard_write;
select throws_ok(
  $$update public.import_sessions set validated_by = null where id = pg_temp.id('s1')$$,
  '23514', null, 'validated_at set with validated_by null is rejected'
);
select throws_ok(
  $$update public.import_sessions set rollback_reason = null where id = pg_temp.id('s1')$$,
  '23514', null, 'rolled_back without a reason is rejected'
);
select throws_ok(
  $$update public.import_session_items set removed_at = null where id = pg_temp.id('i-removed')$$,
  '23514', null, 'removed without removed_at is rejected'
);
select throws_ok(
  $$update public.import_session_items set error_code = 'missing_type' where id = pg_temp.id('i-removed')$$,
  '23514', null, 'removed with an error_code still set is rejected'
);
alter table public.import_sessions enable trigger import_sessions_guard_write;
alter table public.import_session_items enable trigger import_session_items_guard_write;
select col_is_null('public', 'import_sessions', 'failed_by', 'failed_by stays optional (system failures)');

select * from finish();
rollback;
