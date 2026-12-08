-- SAN-193 legacy-data check (see verify-san-193-migration.sh). Everything is rolled back.
begin;
-- Legacy rows are inserted as the old schema would have left them (guards bypassed).
set local session_replication_role = replica;

insert into auth.users (id, email) values
  ('a1930000-0000-0000-0000-000000000001', 'legacy-1@example.com'),
  ('a1930000-0000-0000-0000-000000000002', 'legacy-2@example.com');
insert into public.profiles (id, auth_user_id, full_name, email, status) values
  ('b1930000-0000-0000-0000-000000000001', 'a1930000-0000-0000-0000-000000000001', 'Legacy 1', 'legacy-1@example.com', 'active'),
  ('b1930000-0000-0000-0000-000000000002', 'a1930000-0000-0000-0000-000000000002', 'Legacy 2', 'legacy-2@example.com', 'active');
insert into public.campaigns (id, name, simple_bond_value, installment_count, installment_value, barcode_mode, starts_at, ends_at)
values ('c1930000-0000-0000-0000-000000000001', 'Legacy', 60000, 10, 6000, 'manual_mapping', '2026-03-01 00:00-03', '2026-12-31 23:59:59-03');

-- Session A: confirmed and rolled back the old way (status stays confirmed + rolled_back_at).
insert into public.import_sessions
  (id, campaign_id, source_type, status, file_name, created_by, validated_at, confirmed_at, confirmed_by,
   rolled_back_at, rolled_back_by, rollback_reason)
values ('51930000-0000-0000-0000-00000000000a', 'c1930000-0000-0000-0000-000000000001', 'csv_file',
  'confirmed', 'a.csv', 'b1930000-0000-0000-0000-000000000001', now(), now(),
  'b1930000-0000-0000-0000-000000000002', now(), 'b1930000-0000-0000-0000-000000000001', 'wrong file');
-- Session B: validated, no validated_by yet; its validation is in the audit log.
insert into public.import_sessions (id, campaign_id, source_type, status, file_name, created_by, validated_at)
values ('51930000-0000-0000-0000-00000000000b', 'c1930000-0000-0000-0000-000000000001', 'csv_file',
  'validated', 'b.csv', 'b1930000-0000-0000-0000-000000000001', now());
insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value)
values ('b1930000-0000-0000-0000-000000000002', 'import.validate', 'import_session',
  '51930000-0000-0000-0000-00000000000b', '{}');
-- Session C: confirmed, never rolled back, without an audit entry (falls back to confirmed_by).
insert into public.import_sessions
  (id, campaign_id, source_type, status, file_name, created_by, validated_at, confirmed_at, confirmed_by)
values ('51930000-0000-0000-0000-00000000000c', 'c1930000-0000-0000-0000-000000000001', 'csv_file',
  'confirmed', 'c.csv', 'b1930000-0000-0000-0000-000000000001', now(), now(), 'b1930000-0000-0000-0000-000000000002');

-- Bonds of session A: one simple, one pata shared by two items.
insert into public.bonds (id, campaign_id, kind, origin, commercial_unit_count, total_value, barcode, commercial_status, created_by, import_session_id)
values
  ('e1930000-0000-0000-0000-000000000001', 'c1930000-0000-0000-0000-000000000001', 'simple', 'printed', 1, 60000, 'L-1', 'available', 'b1930000-0000-0000-0000-000000000001', '51930000-0000-0000-0000-00000000000a'),
  ('e1930000-0000-0000-0000-000000000002', 'c1930000-0000-0000-0000-000000000001', 'pata', 'printed', 2, 120000, 'LP', 'available', 'b1930000-0000-0000-0000-000000000001', '51930000-0000-0000-0000-00000000000a');
insert into public.import_session_items
  (id, import_session_id, row_number, raw_value, item_type, group_key, base_number, barcode, status, created_bond_id)
values
  ('f1930000-0000-0000-0000-000000000001', '51930000-0000-0000-0000-00000000000a', 1, 'r1', 'simple', null, 1, 'L-1', 'valid', 'e1930000-0000-0000-0000-000000000001'),
  ('f1930000-0000-0000-0000-000000000002', '51930000-0000-0000-0000-00000000000a', 2, 'r2', 'pata', 'LP', 2, 'LP-2', 'valid', 'e1930000-0000-0000-0000-000000000002'),
  ('f1930000-0000-0000-0000-000000000003', '51930000-0000-0000-0000-00000000000a', 3, 'r3', 'pata', 'LP', 3, 'LP-3', 'valid', 'e1930000-0000-0000-0000-000000000002');
-- A removed item that still carries its error and the old status.
insert into public.import_session_items
  (id, import_session_id, row_number, raw_value, status, error_code, error_message, removed_at, removed_by, remove_reason)
values ('f1930000-0000-0000-0000-000000000004', '51930000-0000-0000-0000-00000000000a', 4, 'r4', 'error',
  'missing_type', 'The row does not say whether it is a simple bond or a pata.', now(),
  'b1930000-0000-0000-0000-000000000001', 'bad row');

set local session_replication_role = origin;

-- MIGRATION

do $$
declare
  v text;
begin
  -- Sessions.
  select string_agg(id::text || ':' || status, ',' order by id) into v from public.import_sessions;
  if v is distinct from '51930000-0000-0000-0000-00000000000a:rolled_back,51930000-0000-0000-0000-00000000000b:validated,51930000-0000-0000-0000-00000000000c:confirmed' then
    raise exception 'session statuses: %', v;
  end if;
  if (select validated_by from public.import_sessions where id = '51930000-0000-0000-0000-00000000000b')
     is distinct from 'b1930000-0000-0000-0000-000000000002'::uuid then
    raise exception 'validated_by of B should come from the import.validate audit entry';
  end if;
  if (select validated_by from public.import_sessions where id = '51930000-0000-0000-0000-00000000000c')
     is distinct from 'b1930000-0000-0000-0000-000000000002'::uuid then
    raise exception 'validated_by of C should fall back to confirmed_by';
  end if;
  if (select validated_by from public.import_sessions where id = '51930000-0000-0000-0000-00000000000a')
     is distinct from 'b1930000-0000-0000-0000-000000000002'::uuid then
    raise exception 'validated_by of A should fall back to confirmed_by';
  end if;
  -- Items.
  if (select status || ':' || coalesce(error_code, '-') || ':' || (removed_at is not null)
      from public.import_session_items where id = 'f1930000-0000-0000-0000-000000000004')
     is distinct from 'removed:-:true' then
    raise exception 'the removed item was not migrated';
  end if;
  if (select count(*) from public.import_session_items where status = 'valid') <> 3 then
    raise exception 'live items should stay valid';
  end if;
  if exists (select 1 from public.import_session_items
      where campaign_id is distinct from 'c1930000-0000-0000-0000-000000000001') then
    raise exception 'item campaign_id backfill';
  end if;
  -- Links survive through the items; the pata keeps one bond for its two rows.
  if (select count(distinct created_bond_id) from public.import_session_items
      where import_session_id = '51930000-0000-0000-0000-00000000000a') <> 2
    or (select count(*) from public.import_session_items where created_bond_id is not null) <> 3 then
    raise exception 'bond links changed';
  end if;
  -- The old column, guard and constraints are gone; the new ones exist.
  if exists (select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'bonds' and column_name = 'import_session_id') then
    raise exception 'bonds.import_session_id still exists';
  end if;
  if to_regprocedure('public.bonds_guard_write_import_session()') is not null then
    raise exception 'bonds guard function still exists';
  end if;
  if (select count(*) from pg_constraint where conname in (
      'import_sessions_status_check', 'import_sessions_validated_consistent',
      'import_sessions_confirmation_consistent', 'import_sessions_rollback_consistent',
      'import_session_items_status_check', 'import_session_items_removed_status_consistent',
      'import_session_items_error_consistent', 'import_session_items_bond_when_accepted',
      'import_session_items_session_campaign_fkey', 'import_session_items_created_bond_fkey')) <> 10 then
    raise exception 'expected constraints are missing';
  end if;
  if (select indisunique from pg_index where indexrelid = 'public.import_session_items_created_bond_idx'::regclass) then
    raise exception 'created_bond_id index must not be unique';
  end if;
  -- Guards are enabled again.
  if exists (select 1 from pg_trigger
      where tgname in ('import_sessions_guard_write', 'import_session_items_guard_write') and tgenabled <> 'O') then
    raise exception 'a write guard is still disabled';
  end if;
  raise notice 'SAN-193 legacy assertions passed';
end;
$$;

rollback;
