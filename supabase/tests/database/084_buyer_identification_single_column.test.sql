-- SAN-187: one normalised value per buyer identification field (no generated columns).
begin;
select plan(32);

-- Schema
select hasnt_column('public', 'buyers', 'document_number_normalized', 'the generated document column is gone');
select hasnt_column('public', 'buyers', 'tax_id_normalized', 'the generated tax id column is gone');
select hasnt_index('public', 'buyers', 'buyers_document_number_normalized_idx', 'the old document index is gone');
select hasnt_index('public', 'buyers', 'buyers_tax_id_normalized_idx', 'the old tax id index is gone');
select has_index('public', 'buyers', 'buyers_document_number_idx', 'document_number is indexed');
select has_index('public', 'buyers', 'buyers_tax_id_idx', 'tax_id is indexed');

-- The shared function (callable here as the owner; no API role can execute it)
select is(public.normalize_identification('30.111.222'), '30111222', 'dots are removed');
select is(public.normalize_identification(' 30 111 222 '), '30111222', 'spaces are removed');
select is(public.normalize_identification('30-11122233-4'), '30111222334', 'dashes are removed');
select is(public.normalize_identification('aa-123.456'), 'AA123456', 'letters are kept, upper case');
select is(public.normalize_identification(' - . '), null, 'nothing left is NULL');
select is(public.normalize_identification('S/N'), null, 'S/N has no digit: NULL');
select is(public.normalize_identification('n/a'), null, 'n/a has no digit: NULL');
select is(public.normalize_identification('AB123456'), 'AB123456', 'a passport with digits is kept');
select is(public.normalize_identification('José 12'), 'JOS12', 'non-ASCII characters are dropped');
select is(public.normalize_identification('ß1'), '1', 'ß does not expand to SS');
select is(public.normalize_identification(null), null, 'NULL stays NULL');
select ok(not has_function_privilege('authenticated', 'public.normalize_identification(text)', 'execute'),
  'authenticated cannot call normalize_identification');

insert into auth.users (id, email) values ('a8400000-0000-0000-0000-000000000001', 'norm-admin@example.com');
insert into public.profiles (id, auth_user_id, full_name, email, status)
values ('b8400000-0000-0000-0000-000000000001', 'a8400000-0000-0000-0000-000000000001',
  'Norm admin', 'norm-admin@example.com', 'active');
insert into public.user_roles (user_id, role_id)
select 'b8400000-0000-0000-0000-000000000001', id from public.roles where name = 'admin';

-- The table rejects anything that is not normalised (checked as the owner, before switching role)
select throws_ok($$insert into public.buyers (type, first_name, document_number) values ('individual', 'X', '30.111.222')$$,
  '23514', null, 'a typed document number is rejected by the table');
select throws_ok($$insert into public.buyers (type, first_name, tax_id) values ('individual', 'X', 'ab12')$$,
  '23514', null, 'a lower-case tax id is rejected by the table');
select throws_ok($$insert into public.buyers (type, first_name, document_number) values ('individual', 'X', '')$$,
  '23514', null, 'an empty document number is rejected by the table');

select set_config('request.jwt.claims',
  '{"sub":"a8400000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;

select public.buyer_create('individual', 'A', 'Dotted', null, '30.111.222', null);
select public.buyer_create('individual', 'B', 'Plain', null, '30111222', '30111222334');
select public.buyer_create('individual', 'C', 'Spaced', null, '  30 111 222  ', null);
select public.buyer_create('individual', 'D', 'Passport', null, 'aab 123.456', null);
select public.buyer_create('business', null, null, 'Cuit SA', null, '30-11122233-4');
select public.buyer_create('individual', 'E', 'Junk', null, ' - ', null);

select is((select document_number from public.buyers where last_name = 'Dotted'), '30111222',
  '30.111.222 is stored as 30111222');
select is((select document_number from public.buyers where last_name = 'Spaced'), '30111222',
  '30 111 222 is stored as 30111222');
select is((select document_number from public.buyers where last_name = 'Passport'), 'AAB123456',
  'a passport keeps its letters, in upper case');
select is((select tax_id from public.buyers where business_name = 'Cuit SA'), '30111222334',
  'a CUIT with dashes stores 11 digits');
select is((select document_number from public.buyers where last_name = 'Junk'), null,
  'a value with nothing alphanumeric stores NULL');
select is((select count(*)::int from public.buyers where document_number = '30111222'), 3,
  'three formats of the same DNI are one stored value');
select is((select new_value ->> 'document_number' from public.audit_log
  where action = 'buyer.create' and entity_id = (select id::text from public.buyers where last_name = 'Dotted')),
  '30111222', 'the audit entry records the stored value');

-- Updating normalises too, and an unchanged identification is not a change
select ok(public.buyer_update(
  (select id from public.buyers where last_name = 'Plain'), 'individual', 'B', 'Plain', null,
  '27-99.888.777', null, null, null, null, null,
  (select updated_at from public.buyers where last_name = 'Plain')), 'buyer_update saves');
select is((select document_number from public.buyers where last_name = 'Plain'), '2799888777',
  'an update stores the normalised document');
select ok(not public.buyer_update(
  (select id from public.buyers where last_name = 'Spaced'), 'individual', 'C', 'Spaced', null,
  '30.111.222', null, null, null, null, null,
  (select updated_at from public.buyers where last_name = 'Spaced')),
  'retyping the same DNI in another format is not a change');
select is((select count(*)::int from public.audit_log where action = 'buyer.update'
  and entity_id = (select id::text from public.buyers where last_name = 'Spaced')), 0,
  'and writes no audit entry');

select * from finish();
rollback;
