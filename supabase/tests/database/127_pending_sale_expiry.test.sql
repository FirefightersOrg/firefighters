-- SAN-179: a portal sale left pending expires after the campaign's pending_sale_expiry_days. The office runs
-- sale_expire_overdue; an expired sale is `expired` (not `rejected`), its bond is freed, its plan annulled and the
-- collector's cash disposed, like a rejection. Fixture from 116.
begin;
set local timezone = 'America/Argentina/Buenos_Aires';
select plan(30);

insert into auth.users(id, email)
select ('a1790000-0000-0000-0000-00000000000' || n)::uuid, 'san179-' || n || '@example.com' from generate_series(1, 2) n;
insert into public.profiles(id, auth_user_id, full_name, email, status)
select ('b1790000-0000-0000-0000-00000000000' || n)::uuid, ('a1790000-0000-0000-0000-00000000000' || n)::uuid,
  'SAN179 ' || n, 'san179-' || n || '@example.com', 'active' from generate_series(1, 2) n;
-- 1 collector, 2 admin.
insert into public.user_roles(user_id, role_id)
select ('b1790000-0000-0000-0000-00000000000' || v.n)::uuid, r.id
from (values (1, 'collector'), (2, 'admin')) v(n, name) join public.roles r on r.name = v.name;

create function pg_temp.act(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a1790000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true) $$;
create temp table ids(k text primary key, id uuid not null default gen_random_uuid());
grant select, insert on ids to authenticated, anon;
insert into ids(k) select unnest(array['camp', 'col', 'b1', 'b2', 'b3']);
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where ids.k = $1 $$;
grant execute on function pg_temp.act(int), pg_temp.id(text) to authenticated, anon;
-- Moves a sale's submission back in time (created_at is otherwise immutable).
create function pg_temp.age(k text, days int) returns void language plpgsql as $$
begin
  set local session_replication_role = replica;
  update public.sales set created_at = now() - make_interval(days => days) where id = pg_temp.id(k);
  set local session_replication_role = origin;
end $$;

insert into public.campaigns(id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values (pg_temp.id('camp'), 'SAN179', 100, 1, 100, 'base_number');
update public.campaigns set status = 'active', starts_at = current_date - 30, ends_at = current_date + 365 where id = pg_temp.id('camp');
insert into public.collectors(id, display_name, user_profile_id, status)
values (pg_temp.id('col'), 'A', 'b1790000-0000-0000-0000-000000000001', 'active');
insert into public.bonds(id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status, current_collector_id)
select pg_temp.id(k), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available', pg_temp.id('col')
from unnest(array['b1', 'b2', 'b3']) k;
insert into public.bond_numbers(campaign_id, bond_id, number_value, number_kind)
select pg_temp.id('camp'), pg_temp.id(k), n, 'base' from (values ('b1', 71), ('b2', 72), ('b3', 73)) v(k, n);
update public.bonds set commercial_status = 'delivered_to_collector' where campaign_id = pg_temp.id('camp');

-- Privileges.
select is((select array[has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
  has_function_privilege('service_role', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')]
  from pg_proc p where p.oid = 'public.sale_expire_overdue(uuid,text)'::regprocedure),
  array[true, false, false, false], 'sale_expire_overdue: executable by authenticated only');
select is((select array[has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
  has_function_privilege('service_role', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')]
  from pg_proc p where p.oid = 'public.campaign_update_pending_sale_expiry(uuid,integer,integer,text)'::regprocedure),
  array[true, false, false, false], 'campaign_update_pending_sale_expiry: executable by authenticated only');
select is((select count(*)::int from pg_proc p where p.oid in ('public.sale_expire_internal(uuid,text)'::regprocedure,
  'public.sale_review_internal(uuid,boolean,text,text)'::regprocedure)
  and not has_function_privilege('authenticated', p.oid, 'execute')), 2, 'the internal functions stay internal');
select is((select count(*)::int from pg_proc p where p.oid in ('public.sale_expire_internal(uuid,text)'::regprocedure,
  'public.sale_expire_overdue(uuid,text)'::regprocedure, 'public.campaign_update_pending_sale_expiry(uuid,integer,integer,text)'::regprocedure)
  and p.prosecdef and p.proconfig @> array['search_path=""']), 3, 'the new functions are SECURITY DEFINER with an empty search_path');
-- Review of #287: the sale is locked only inside sale_review_internal (campaign -> bond -> sale), as confirming does.
select ok((select position('from public.sales where id = p_sale_id for update' in p.prosrc) = 0 from pg_proc p
  where p.oid = 'public.sale_expire_internal(uuid,text)'::regprocedure), 'expiring does not lock the sale before its bond');

-- Settings: 14 and 3 by default, editable by staff with campaign.update while the campaign is active.
select is((select array[pending_sale_expiry_days, pending_sale_warning_days] from public.campaigns where id = pg_temp.id('camp')),
  array[14, 3], 'the defaults are 14 days and a warning 3 days before');
select pg_temp.act(1);
set local role authenticated;
select throws_ok($$ select public.campaign_update_pending_sale_expiry(pg_temp.id('camp'), 10, 2, '179-collector-settings') $$,
  '42501', null, 'a collector cannot change the settings');
select pg_temp.act(2);
select throws_ok($$ select public.campaign_update_pending_sale_expiry(pg_temp.id('camp'), 10, 10, '179-bad') $$,
  '22023', null, 'the warning must be shorter than the expiry');
select throws_ok($$ select public.campaign_update_pending_sale_expiry(pg_temp.id('camp'), 0, 0, '179-bad2') $$,
  '22023', null, 'the expiry is at least one day');
select ok(public.campaign_update_pending_sale_expiry(pg_temp.id('camp'), 10, 2, '179-settings'), 'staff changes the settings on an active campaign');
select ok(not public.campaign_update_pending_sale_expiry(pg_temp.id('camp'), 10, 2, '179-settings-again'), 'the same values are a no-op');
reset role;
select is((select new_value from public.audit_log where request_id = '179-settings'),
  '{"pending_sale_expiry_days": 10, "pending_sale_warning_days": 2}'::jsonb, 'the change is audited');

-- The collector sends three sales; the first with its initial cash.
select pg_temp.act(1);
set local role authenticated;
insert into ids(k, id) values ('s1', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b1'), null, 'full_payment',
  p_request_id => '179-s1', p_new_buyer => '{"first_name":"Ana","last_name":"Vence","phone":"11 1111-1111"}', p_collect_initial => true));
insert into ids(k, id) values ('s2', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b2'), null, 'full_payment',
  p_request_id => '179-s2', p_new_buyer => '{"first_name":"Beto","last_name":"Rechazo","phone":"11 2222-2222"}'));
insert into ids(k, id) values ('s3', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b3'), null, 'full_payment',
  p_request_id => '179-s3', p_new_buyer => '{"first_name":"Caro","last_name":"Reciente","phone":"11 3333-3333"}'));
select throws_ok($$ select public.sale_expire_overdue(pg_temp.id('camp'), '179-collector-expire') $$,
  '42501', null, 'a collector cannot expire sales');
reset role;

-- Nothing is overdue yet.
select pg_temp.act(2);
set local role authenticated;
select is(public.sale_expire_overdue(pg_temp.id('camp'), '179-none'), 0, 'nothing expires before the deadline');
reset role;

-- s1 was sent 11 days ago (past the 10-day expiry); s3 9 days ago (not yet).
select pg_temp.age('s1', 11);
select pg_temp.age('s3', 9);
select pg_temp.act(2);
set local role authenticated;
select is(public.sale_expire_overdue(pg_temp.id('camp'), '179-expire'), 1, 'only the overdue sale expires');
reset role;
select is((select array[status, rejection_reason, reviewed_by::text] from public.sales where id = pg_temp.id('s1')),
  array['expired', 'Venció sin confirmar: pasaron 10 días desde que se envió.', 'b1790000-0000-0000-0000-000000000002'],
  'the sale is expired with a system reason, recorded by who ran it');
select is((select status from public.sales where id = pg_temp.id('s3')), 'pending', 'the recent sale stays pending');
select is((select commercial_status from public.bonds where id = pg_temp.id('b1')), 'delivered_to_collector', 'the bond stays with the collector');
select is((select count(*)::int from public.sales where bond_id = pg_temp.id('b1') and status in ('active','pending')), 0,
  'the bond is free to sell again');
select is((select status from public.payment_plans where sale_id = pg_temp.id('s1')), 'annulled', 'the plan is annulled');
select is((select count(*)::int from public.movement_allocations a join public.received_movements m on m.id = a.movement_id
  where a.sale_id = pg_temp.id('s1') and a.status = 'proposed'), 0, 'the initial cash is no longer proposed to the sale');
select is((select count(*)::int from public.audit_log where request_id = '179-expire' and action = 'sale.collector_expire'
  and entity_id = pg_temp.id('s1')::text and new_value->>'status' = 'expired'), 1, 'the expiry is audited as sale.collector_expire');
select is((select count(*)::int from public.audit_log where request_id = '179-expire' and action = 'sale.collector_reject'), 0,
  'it is not audited as a rejection');

-- A rejection right after still leaves `rejected`: the flag belongs to the expired sale only.
select pg_temp.act(2);
set local role authenticated;
select lives_ok($$ select public.sale_reject_collector_submission(pg_temp.id('s2'), 'Datos incorrectos', '179-reject') $$,
  'the office rejects another sale');
reset role;
select is((select status from public.sales where id = pg_temp.id('s2')), 'rejected', 'a rejection is still rejected');

-- The collector sees the reason and keeps the buyer, and the freed bond can be sold again.
select pg_temp.act(1);
set local role authenticated;
select is((select array[status, rejection_reason] from public.portal_sale_review(pg_temp.id('s1'))),
  array['expired', 'Venció sin confirmar: pasaron 10 días desde que se envió.'], 'the collector reads the expiry and its reason');
select is((select count(*)::int from public.portal_sale_buyer_choices('Vence')), 1, 'the buyer of the expired sale is still the collector''s');
select lives_ok($$ insert into ids(k, id) values ('s4', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('b1'),
  (select buyer_id from public.sales where id = pg_temp.id('s1')), 'full_payment', p_request_id => '179-s4')) $$,
  'the freed bond is sold again to the same buyer');
reset role;

-- No other way into `expired`.
select throws_ok($$ update public.sales set status = 'expired', rejection_reason = 'x', reviewed_by = 'b1790000-0000-0000-0000-000000000002',
  reviewed_at = now() where id = pg_temp.id('s3') $$, '23514', null, 'a direct update cannot expire a sale');
select throws_ok($$ select public.sale_expire_internal(pg_temp.id('s3'), '179-early') $$,
  '55000', 'pending sale has not expired yet', 'a sale before its deadline cannot be expired');

select * from finish();
rollback;
