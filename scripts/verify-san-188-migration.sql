-- SAN-188 legacy-data check (see verify-san-188-migration.sh). Everything is rolled back.
begin;
-- Legacy rows are inserted as the old schema would have left them (guards and FKs bypassed).
set local session_replication_role = replica;

insert into public.profiles (id, auth_user_id, full_name, email, status)
values ('b1880000-0000-0000-0000-000000000001', 'a1880000-0000-0000-0000-000000000001', 'Legacy', 'l@example.com', 'active');
insert into public.user_roles (user_id, role_id)
select 'b1880000-0000-0000-0000-000000000001', id from public.roles where name = 'admin';

-- Domain timestamps that must become created_at.
insert into public.bond_assignments (id, campaign_id, bond_id, collector_id, delivery_note_id, assignment_type, status, created_by, assigned_at, returned_at)
values
  ('a5880000-0000-0000-0000-000000000001', 'c1880000-0000-0000-0000-000000000001', 'e1880000-0000-0000-0000-000000000001', 'e2880000-0000-0000-0000-000000000001', 'a7880000-0000-0000-0000-000000000001',
   'delivery', 'active', 'b1880000-0000-0000-0000-000000000001', '2026-01-10 10:00+00', null),
  ('a5880000-0000-0000-0000-000000000002', 'c1880000-0000-0000-0000-000000000001', 'e1880000-0000-0000-0000-000000000002', 'e2880000-0000-0000-0000-000000000001', 'a7880000-0000-0000-0000-000000000001',
   'delivery', 'returned', 'b1880000-0000-0000-0000-000000000001', '2026-01-11 10:00+00', '2026-02-01 09:00+00');
insert into public.bond_groups (id, pata_bond_id, member_bond_id, grouped_by, grouped_at, ungrouped_at, ungrouped_by, reason)
values
  ('a6880000-0000-0000-0000-000000000001', 'e1880000-0000-0000-0000-000000000003', 'e1880000-0000-0000-0000-000000000001',
   'b1880000-0000-0000-0000-000000000001', '2026-01-12 10:00+00', '2026-01-20 10:00+00', 'b1880000-0000-0000-0000-000000000001', 'mistake'),
  ('a6880000-0000-0000-0000-000000000002', 'e1880000-0000-0000-0000-000000000003', 'e1880000-0000-0000-0000-000000000002',
   'b1880000-0000-0000-0000-000000000001', '2026-01-13 10:00+00', null, null, null);
insert into public.delivery_notes (id, campaign_id, note_number, collector_id, created_by, issued_at)
values ('a7880000-0000-0000-0000-000000000001', 'c1880000-0000-0000-0000-000000000001', 1,
  'e2880000-0000-0000-0000-000000000001', 'b1880000-0000-0000-0000-000000000001', '2026-01-14 10:00+00');
insert into public.prize_delivery_reversals (id, prize_id, award_id, delivered_at, delivered_by, notes, award_snapshot, reversed_by, reason, reversed_at)
values ('a8880000-0000-0000-0000-000000000001', 'e3880000-0000-0000-0000-000000000001', 'e4880000-0000-0000-0000-000000000001',
  '2026-01-15 10:00+00', 'b1880000-0000-0000-0000-000000000001', 'n', '{}', 'b1880000-0000-0000-0000-000000000001',
  'wrong delivery', '2026-01-16 10:00+00');
insert into public.settlements (id, campaign_id, settlement_number, collector_id, created_by, opened_at, updated_at)
values ('a9880000-0000-0000-0000-000000000001', 'c1880000-0000-0000-0000-000000000001', 1,
  'e2880000-0000-0000-0000-000000000001', 'b1880000-0000-0000-0000-000000000001', '2026-01-17 10:00+00', '2026-01-18 10:00+00');
insert into public.payment_plans (id, sale_id, installment_count, total_amount, created_at)
values ('aa880000-0000-0000-0000-000000000001', 'e5880000-0000-0000-0000-000000000001', 2, 100, '2026-01-19 10:00+00');
insert into public.installments (id, payment_plan_id, installment_number, due_date, amount, updated_at)
values ('ab880000-0000-0000-0000-000000000001', 'aa880000-0000-0000-0000-000000000001', 1, '2026-02-01', 50, '2026-01-25 10:00+00');
insert into public.bond_numbers (id, campaign_id, bond_id, number_value, number_kind, created_at, released_at, released_by)
values ('ac880000-0000-0000-0000-000000000001', 'c1880000-0000-0000-0000-000000000001', 'e1880000-0000-0000-0000-000000000001',
  1, 'base', '2026-01-05 10:00+00', '2026-03-01 10:00+00', 'b1880000-0000-0000-0000-000000000001');

-- The legacy rows have dangling FKs, so the migration (whose updates would re-check them) runs in
-- replica mode too; the assertions and the behaviour checks run normally.

-- MIGRATION

set local session_replication_role = origin;

do $$
declare
  v text;
  v_missing text[];
begin
  -- created_at backfill from the domain timestamp
  assert (select created_at from public.bond_assignments where id = 'a5880000-0000-0000-0000-000000000001') = '2026-01-10 10:00+00', 'assignment created_at';
  assert (select updated_at from public.bond_assignments where id = 'a5880000-0000-0000-0000-000000000001') = '2026-01-10 10:00+00', 'open assignment updated_at = created_at';
  assert (select updated_at from public.bond_assignments where id = 'a5880000-0000-0000-0000-000000000002') = '2026-02-01 09:00+00', 'returned assignment updated_at = returned_at';
  assert (select created_at from public.bond_groups where id = 'a6880000-0000-0000-0000-000000000001') = '2026-01-12 10:00+00', 'group created_at';
  assert (select updated_at from public.bond_groups where id = 'a6880000-0000-0000-0000-000000000001') = '2026-01-20 10:00+00', 'ungrouped group updated_at = ungrouped_at';
  assert (select updated_at from public.bond_groups where id = 'a6880000-0000-0000-0000-000000000002') = '2026-01-13 10:00+00', 'live group updated_at = created_at';
  assert (select created_at from public.delivery_notes where id = 'a7880000-0000-0000-0000-000000000001') = '2026-01-14 10:00+00', 'delivery note created_at';
  assert (select created_at from public.prize_delivery_reversals) = '2026-01-16 10:00+00', 'reversal created_at = reversed_at';
  assert (select created_at from public.settlements where id = 'a9880000-0000-0000-0000-000000000001') = '2026-01-17 10:00+00', 'settlement created_at = opened_at';
  assert (select updated_at from public.settlements where id = 'a9880000-0000-0000-0000-000000000001') = '2026-01-18 10:00+00', 'settlement updated_at kept';
  assert (select created_at from public.installments where id = 'ab880000-0000-0000-0000-000000000001') = '2026-01-19 10:00+00', 'installment created_at = plan created_at';
  assert (select updated_at from public.installments where id = 'ab880000-0000-0000-0000-000000000001') = '2026-01-25 10:00+00', 'installment updated_at kept';
  assert (select created_at from public.bond_numbers) = '2026-01-05 10:00+00', 'bond number created_at kept';
  assert (select updated_at from public.bond_numbers) = '2026-03-01 10:00+00', 'released number updated_at = released_at';
  assert (select updated_at from public.payment_plans) = '2026-01-19 10:00+00', 'plan updated_at = created_at';
  assert (select created_at is not null and updated_at = created_at from public.profiles where id = 'b1880000-0000-0000-0000-000000000001'), 'profile timestamps';
  assert (select count(*) from public.user_roles where created_at is null) = 0, 'user_roles created_at';
  assert (select count(*) from public.user_roles where created_at is not null) >= 1, 'user_roles rows kept';

  -- No row was touched by the data updates beyond the backfill (guards were not bypassed in the schema)
  assert (select count(*) from public.bond_assignments) = 2 and (select count(*) from public.bond_groups) = 2, 'row counts';

  -- Definition: every created_at is not null default now(), triggers exist, no manual updated_at
  select array_agg(table_name::text) into v_missing from information_schema.columns
    where table_schema = 'public' and column_name = 'created_at'
      and (is_nullable = 'YES' or column_default is distinct from 'now()')
      and table_name <> 'bond_list';
  assert v_missing is null, format('created_at definition: %s', v_missing);
  assert (select count(*) from pg_trigger where tgname = 'zz_set_updated_at') = 22, 'zz_set_updated_at count';
  assert (select count(*) from pg_trigger where tgname = 'aa_guard_created_at') = 23, 'aa_guard_created_at count';
  assert (select count(*) from pg_proc where pronamespace = 'public'::regnamespace
            and proname <> 'set_updated_at' and prosrc ~* 'updated_at\s*:=') = 0, 'manual updated_at assignment left';

  -- Behaviour with the guards active, on a fresh campaign (the legacy rows have dangling FKs).
  insert into public.campaigns (id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
  values ('c2880000-0000-0000-0000-000000000009', 'SAN-188', 60000, 10, 6000, 'base_number');
  set local session_replication_role = replica;
  update public.campaigns set updated_at = '2000-01-01' where id = 'c2880000-0000-0000-0000-000000000009';
  set local session_replication_role = origin;
  update public.campaigns set name = 'renamed' where id = 'c2880000-0000-0000-0000-000000000009';
  assert (select updated_at from public.campaigns where id = 'c2880000-0000-0000-0000-000000000009') = now(), 'trigger sets updated_at';
  begin
    update public.campaigns set created_at = now() - interval '1 year' where id = 'c2880000-0000-0000-0000-000000000009';
    raise exception 'created_at change was accepted';
  exception when sqlstate '23001' then null;
  end;
end $$;

rollback;
