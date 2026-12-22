-- SAN-200: a buyer created from the collector portal is stored like one created by the office. portal_sale_submit
-- takes first_name and last_name apart (both required), and portal_buyer_duplicate_warning
-- compares phones with campaign_search_phone on both sides.
begin;
set local timezone = 'America/Argentina/Buenos_Aires';
select plan(23);

insert into auth.users(id, email)
select ('a1250000-0000-0000-0000-00000000000' || n)::uuid, 'san200-' || n || '@example.com' from generate_series(1, 1) n;
insert into public.profiles(id, auth_user_id, full_name, email, status)
select ('b1250000-0000-0000-0000-00000000000' || n)::uuid, ('a1250000-0000-0000-0000-00000000000' || n)::uuid,
  'SAN200 ' || n, 'san200-' || n || '@example.com', 'active' from generate_series(1, 1) n;
insert into public.user_roles(user_id, role_id)
select 'b1250000-0000-0000-0000-000000000001', r.id from public.roles r where r.name = 'collector';

create function pg_temp.act() returns void language sql as $$
  select set_config('request.jwt.claims', '{"sub":"a1250000-0000-0000-0000-000000000001","role":"authenticated"}', true) $$;
create temp table ids(k text primary key, id uuid not null default gen_random_uuid());
grant select, insert on ids to authenticated, anon;
insert into ids(k) select unnest(array['camp', 'col', 'b1', 'b2', 'b3', 'b4', 'office']);
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where ids.k = $1 $$;
grant execute on function pg_temp.act(), pg_temp.id(text) to authenticated, anon;

insert into public.campaigns(id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values (pg_temp.id('camp'), 'SAN200', 100, 1, 100, 'base_number');
update public.campaigns set status = 'active', starts_at = current_date - 1, ends_at = current_date + 365 where id = pg_temp.id('camp');
insert into public.collectors(id, display_name, user_profile_id, status)
values (pg_temp.id('col'), 'A', 'b1250000-0000-0000-0000-000000000001', 'active');
insert into public.bonds(id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status, current_collector_id)
select pg_temp.id(k), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available', pg_temp.id('col')
from unnest(array['b1', 'b2', 'b3', 'b4']) k;
insert into public.bond_numbers(campaign_id, bond_id, number_value, number_kind)
select pg_temp.id('camp'), pg_temp.id(k), n, 'base' from (values ('b1', 51), ('b2', 52), ('b3', 53), ('b4', 54)) v(k, n);
update public.bonds set commercial_status = 'delivered_to_collector' where campaign_id = pg_temp.id('camp');
-- A buyer loaded by the office, with the phone written the domestic way.
insert into public.buyers(id, type, first_name, last_name, phone)
values (pg_temp.id('office'), 'individual', 'Oficina', 'Cargado', '011 15 2345-6789');

-- Privileges and security settings are unchanged.
select is((select array[has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
  has_function_privilege('service_role', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')]
  from pg_proc p where p.oid = 'public.portal_sale_submit(uuid,uuid,uuid,text,date,date,text,jsonb,boolean,text)'::regprocedure),
  array[true, false, false, false], 'portal_sale_submit: executable by authenticated only');
select is((select array[has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
  has_function_privilege('service_role', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')]
  from pg_proc p where p.oid = 'public.portal_buyer_duplicate_warning(text,text)'::regprocedure),
  array[true, false, false, false], 'portal_buyer_duplicate_warning: executable by authenticated only');
select is((select count(*)::int from pg_proc p where p.oid in ('public.portal_sale_submit(uuid,uuid,uuid,text,date,date,text,jsonb,boolean,text)'::regprocedure,
  'public.portal_buyer_duplicate_warning(text,text)'::regprocedure)
  and p.prosecdef and p.proconfig @> array['search_path=""']), 2, 'both stay SECURITY DEFINER with an empty search_path');

select pg_temp.act();
set local role authenticated;
-- First and last name are stored apart.
select lives_ok($$ insert into ids(k, id) values ('s1', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b1'), null, 'full_payment',
  p_request_id => '125-both', p_new_buyer => '{"first_name":" Ana ","last_name":" Pérez ","phone":"351 123-4567"}')) $$,
  'a new buyer with first and last name is accepted');
-- The last name is required in the portal (Santi, review of #270); the office form keeps it optional.
select throws_ok($$ select public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b2'), null, 'full_payment',
  p_request_id => '125-blank-last', p_new_buyer => '{"first_name":"Solo","last_name":"  ","phone":"2"}') $$,
  '22023', 'invalid new buyer (first name, last name and phone required)', 'a blank last name is rejected');
select throws_ok($$ select public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b2'), null, 'full_payment',
  p_request_id => '125-no-last', p_new_buyer => '{"first_name":"Solo","phone":"2"}') $$,
  '22023', 'invalid new buyer (first name, last name and phone required)', 'a missing last name is rejected');
-- The old single "name" key is no longer read: without first_name the call fails before any write.
select throws_ok($$ select public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b3'), null, 'full_payment',
  p_request_id => '125-old-key', p_new_buyer => '{"name":"Viejo","phone":"3"}') $$,
  '22023', 'invalid new buyer (first name, last name and phone required)', 'the old name key is rejected');
select throws_ok($$ select public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b3'), null, 'full_payment',
  p_request_id => '125-last-only', p_new_buyer => '{"last_name":"Apellido","phone":"3"}') $$,
  '22023', 'invalid new buyer (first name, last name and phone required)', 'a last name alone is rejected');
select throws_ok($$ select public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b3'), null, 'full_payment',
  p_request_id => '125-long-last', p_new_buyer => jsonb_build_object('first_name','A','last_name',repeat('🧯',101),'phone','3')) $$,
  '22023', 'invalid new buyer (first name, last name and phone required)', 'a last name over 100 characters is rejected');
select lives_ok($$ insert into ids(k, id) values ('s4', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b4'), null, 'full_payment',
  p_request_id => '125-max', p_new_buyer => jsonb_build_object('first_name',repeat('🧯',100),'last_name',repeat('🧯',100),'phone','4'))) $$,
  'first and last name of 100 characters are accepted');
reset role;

select is((select array[b.first_name, b.last_name, b.phone] from public.buyers b join public.sales s on s.buyer_id = b.id
  where s.id = pg_temp.id('s1')), array['Ana', 'Pérez', '351 123-4567'], 'names are trimmed and stored apart; the phone keeps what was typed');
select is((select count(*)::int from public.buyers where first_name = 'Solo'), 0, 'no buyer is created without a last name');
select is((select new_value->>'last_name' from public.audit_log where request_id = '125-both' and action = 'buyer.collector_create'),
  'Pérez', 'the audit row records the last name');
select is((select count(*)::int from public.audit_log where request_id in ('125-blank-last', '125-no-last', '125-old-key', '125-last-only', '125-long-last')),
  0, 'rejected calls write no audit');
select is((select count(*)::int from public.sales where bond_id in (pg_temp.id('b2'), pg_temp.id('b3'))), 0, 'rejected calls leave the bonds unsold');

-- The duplicate warning compares phones with the campaign search rule.
select pg_temp.act();
set local role authenticated;
select ok(public.portal_buyer_duplicate_warning('+54 9 11 2345 6789'), 'international mobile format matches 011 15 2345-6789');
select ok(public.portal_buyer_duplicate_warning('11 2345-6789'), 'no trunk prefix matches');
select ok(public.portal_buyer_duplicate_warning('(011) 2345 6789'), 'trunk prefix without 15 matches');
select ok(public.portal_buyer_duplicate_warning('3511234567'), 'a buyer created from the portal matches too');
select ok(not public.portal_buyer_duplicate_warning('11 2345-6780'), 'a different number does not match');
select ok(not public.portal_buyer_duplicate_warning('15'), 'a phone that normalizes to nothing does not match');
select ok(not public.portal_buyer_duplicate_warning(null), 'no phone and no document does not match');
select ok(public.portal_buyer_duplicate_warning('', null) = false and public.portal_buyer_duplicate_warning('x', null) = false,
  'blank and non-numeric phones do not match');
reset role;

select * from finish();
rollback;
