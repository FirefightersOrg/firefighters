-- SAN-187 legacy-data check. Run by scripts/verify-san-187-migration.sh against a database reset
-- to the migration BEFORE 20270137000000. Everything is rolled back at the end.
-- The shell script splices the migration file in at the "-- MIGRATION" marker line.
begin;

insert into public.collectors (id, display_name) values ('c1870000-0000-0000-0000-000000000001', 'Cobrador 187');

insert into public.buyers (id, type, first_name, document_number, tax_id, created_by_collector) values
  ('a1870000-0000-0000-0000-000000000001', 'individual', 'dotted',  '30.111.222', '30-11122233-4', null),
  ('a1870000-0000-0000-0000-000000000002', 'individual', 'plain',   '30111222', null, null),
  ('a1870000-0000-0000-0000-000000000003', 'individual', 'spaced',  '30 111 222', null, null),
  ('a1870000-0000-0000-0000-000000000004', 'individual', 'passport','aab 123.456', null, null),
  ('a1870000-0000-0000-0000-000000000005', 'individual', 'sn1',     'S/N', 's/n', null),
  ('a1870000-0000-0000-0000-000000000006', 'individual', 'dash',    '-', '. .', null),
  ('a1870000-0000-0000-0000-000000000007', 'individual', 'jose',    'José 12', null, null),
  ('a1870000-0000-0000-0000-000000000008', 'individual', 'nulls',   null, null, null),
  ('a1870000-0000-0000-0000-000000000009', 'individual', 'long',    '30.111.222.333.444.555.666.777', null, null),
  ('a1870000-0000-0000-0000-00000000000a', 'individual', 'collector','12.345.678', null, 'c1870000-0000-0000-0000-000000000001');

create temp table before_ts as select id, updated_at from public.buyers;
create temp table before_audit as select count(*) n from public.audit_log;

-- MIGRATION

do $$
declare
  v_n int;
  r record;
  expected text[][] := array[
    ['dotted',   '30111222', '30111222334'],
    ['plain',    '30111222', null],
    ['spaced',   '30111222', null],
    ['passport', 'AAB123456', null],
    ['sn1',      null, null],
    ['dash',     null, null],
    ['jose',     'JOS12', null],
    ['nulls',    null, null],
    ['long',     '30111222333444555666777', null],
    ['collector','12345678', null]];
begin
  for i in 1 .. array_length(expected, 1) loop
    select document_number, tax_id into r from public.buyers where first_name = expected[i][1];
    if r.document_number is distinct from expected[i][2] or r.tax_id is distinct from expected[i][3] then
      raise exception 'FAIL %: got (%, %), expected (%, %)', expected[i][1], r.document_number, r.tax_id,
        expected[i][2], expected[i][3];
    end if;
    raise notice 'ok  % -> (%, %)', expected[i][1], r.document_number, r.tax_id;
  end loop;

  if exists (select 1 from public.buyers b join before_ts t using (id) where b.updated_at <> t.updated_at) then
    raise exception 'FAIL: updated_at changed';
  end if;
  raise notice 'ok  updated_at unchanged';

  if (select tgenabled from pg_trigger where tgname = 'buyers_guard_write') <> 'O' then
    raise exception 'FAIL: buyers_guard_write is not enabled';
  end if;
  raise notice 'ok  buyers_guard_write enabled';

  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'buyers'
      and column_name in ('document_number_normalized', 'tax_id_normalized')) then
    raise exception 'FAIL: generated columns still exist';
  end if;
  raise notice 'ok  generated columns dropped';

  if (select count(*) from pg_constraint where conrelid = 'public.buyers'::regclass
      and conname in ('buyers_document_number_valid', 'buyers_tax_id_valid')
      and pg_get_constraintdef(oid) like '%0-9A-Z%') <> 2 then
    raise exception 'FAIL: CHECK constraints missing';
  end if;
  raise notice 'ok  CHECK constraints present';

  select count(*) into v_n from public.audit_log where action = 'buyer.identification_normalize';
  if v_n <> 1 then raise exception 'FAIL: % audit rows', v_n; end if;
  if not exists (select 1 from public.audit_log a, jsonb_array_elements(a.old_value -> 'buyers') o
      where a.action = 'buyer.identification_normalize' and o ->> 'document_number' = 'S/N') then
    raise exception 'FAIL: audit row lacks the typed S/N';
  end if;
  if not exists (select 1 from public.audit_log a, jsonb_array_elements(a.new_value -> 'buyers') o
      where a.action = 'buyer.identification_normalize' and o ->> 'document_number' = '30111222') then
    raise exception 'FAIL: audit row lacks the normalized DNI';
  end if;
  if (select count(*) from public.audit_log) <> (select n from before_audit) + 1 then
    raise exception 'FAIL: unexpected audit rows';
  end if;
  raise notice 'ok  exactly one audit row, with typed and normalized values';
end;
$$;

rollback;
