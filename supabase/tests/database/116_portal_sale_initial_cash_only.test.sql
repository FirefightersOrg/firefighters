-- SAN-224: the initial collection of «Nueva venta» (portal_sale_submit) is cash only. Transfers are notified later with
-- portal_transfer_claim_submit. portal_payment_submit_internal lost its transfer branch; the sale-reject path still
-- closes initial transfer claims created before this change.
begin;
set local timezone = 'America/Argentina/Buenos_Aires';
select plan(25);

insert into auth.users(id, email)
select ('a1160000-0000-0000-0000-00000000000' || n)::uuid, 'san224-' || n || '@example.com' from generate_series(1, 2) n;
insert into public.profiles(id, auth_user_id, full_name, email, status)
select ('b1160000-0000-0000-0000-00000000000' || n)::uuid, ('a1160000-0000-0000-0000-00000000000' || n)::uuid,
  'SAN224 ' || n, 'san224-' || n || '@example.com', 'active' from generate_series(1, 2) n;
-- 1 collector, 2 admin.
insert into public.user_roles(user_id, role_id)
select ('b1160000-0000-0000-0000-00000000000' || v.n)::uuid, r.id
from (values (1, 'collector'), (2, 'admin')) v(n, name) join public.roles r on r.name = v.name;

create function pg_temp.act(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a1160000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true) $$;
create temp table ids(k text primary key, id uuid not null default gen_random_uuid());
grant select, insert on ids to authenticated, anon;
insert into ids(k) select unnest(array['camp', 'col', 'bond_t', 'bond_c', 'bond_l', 'bond_x', 'sale_x', 'plan_x', 'inst_x', 'buyer_x']);
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where ids.k = $1 $$;
grant execute on function pg_temp.act(int), pg_temp.id(text) to authenticated, anon;

insert into public.campaigns(id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values (pg_temp.id('camp'), 'SAN224', 100, 1, 100, 'base_number');
update public.campaigns set status = 'active', starts_at = current_date - 1, ends_at = current_date + 365 where id = pg_temp.id('camp');
insert into public.collectors(id, display_name, user_profile_id, status)
values (pg_temp.id('col'), 'A', 'b1160000-0000-0000-0000-000000000001', 'active');
-- Four bonds delivered to the collector: transfer attempt, cash initial, legacy claim, internal-function checks.
insert into public.bonds(id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status, current_collector_id)
select pg_temp.id(k), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available', pg_temp.id('col')
from unnest(array['bond_t', 'bond_c', 'bond_l', 'bond_x']) k;
insert into public.bond_numbers(campaign_id, bond_id, number_value, number_kind)
select pg_temp.id('camp'), pg_temp.id(k), n, 'base' from (values ('bond_t', 41), ('bond_c', 42), ('bond_l', 43), ('bond_x', 44)) v(k, n);
update public.bonds set commercial_status = 'delivered_to_collector' where id in (pg_temp.id('bond_t'), pg_temp.id('bond_c'), pg_temp.id('bond_l'), pg_temp.id('bond_x'));
-- An active sale to run portal_payment_submit_internal directly.
insert into public.buyers(id, type, first_name, last_name) values (pg_temp.id('buyer_x'), 'individual', 'Ana', 'Compradora');
update public.bonds set commercial_status = 'sold', current_buyer_id = pg_temp.id('buyer_x') where id = pg_temp.id('bond_x');
insert into public.sales(id, campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, created_by)
values (pg_temp.id('sale_x'), pg_temp.id('camp'), pg_temp.id('bond_x'), pg_temp.id('buyer_x'), pg_temp.id('col'), 'installments', 100,
  'b1160000-0000-0000-0000-000000000002');
insert into public.payment_plans(id, sale_id, installment_count, total_amount) values (pg_temp.id('plan_x'), pg_temp.id('sale_x'), 1, 100);
insert into public.installments(id, payment_plan_id, installment_number, due_date, amount)
values (pg_temp.id('inst_x'), pg_temp.id('plan_x'), 1, current_date + 5, 100);

-- Privileges are unchanged.
select is((select array[has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
  has_function_privilege('service_role', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')]
  from pg_proc p where p.oid = 'public.portal_sale_submit(uuid,uuid,uuid,text,date,date,text,jsonb,boolean,text)'::regprocedure),
  array[true, false, false, false], 'portal_sale_submit: executable by authenticated only');
select is((select array[has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
  has_function_privilege('service_role', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')]
  from pg_proc p where p.oid = 'public.portal_payment_submit_internal(uuid,numeric,text,jsonb,date,text,text,boolean)'::regprocedure),
  array[false, false, false, false], 'portal_payment_submit_internal: not executable by anyone');
select is((select count(*)::int from pg_proc p where p.oid in ('public.portal_sale_submit(uuid,uuid,uuid,text,date,date,text,jsonb,boolean,text)'::regprocedure,
  'public.portal_payment_submit_internal(uuid,numeric,text,jsonb,date,text,text,boolean)'::regprocedure)
  and p.prosecdef and p.proconfig @> array['search_path=""']), 2, 'both stay SECURITY DEFINER with an empty search_path');

-- A transfer initial collection is rejected and the whole call leaves nothing behind.
select pg_temp.act(1);
set local role authenticated;
select throws_ok($$ select public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('bond_t'), null, 'full_payment',
  p_request_id => '116-transfer', p_new_buyer => '{"first_name":"Transfer","last_name":"Prueba","phone":"321"}', p_collect_initial => true, p_payment_method => 'transfer') $$,
  '22023', 'initial collection must be cash; notify transfers with portal_transfer_claim_submit once the sale is approved',
  'a transfer initial collection is rejected with 22023');
reset role;
select is((select count(*)::int from public.sales where bond_id = pg_temp.id('bond_t')), 0, 'no sale was created');
select is((select count(*)::int from public.buyers where first_name = 'Transfer'), 0, 'no buyer was created');
select is((select count(*)::int from public.movement_claims where request_id = '116-transfer'), 0, 'no claim was created');
select is((select count(*)::int from public.received_movements where campaign_id = pg_temp.id('camp')), 0, 'no movement was created');
select is((select count(*)::int from public.audit_log where request_id = '116-transfer'), 0, 'no audit row was written');
select is((select commercial_status from public.bonds where id = pg_temp.id('bond_t')), 'delivered_to_collector', 'the bond stays with the collector');

-- Without an initial collection the method is not looked at, and a cash initial collection still works.
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$ insert into ids(k, id) values ('sale_plain', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('bond_t'), null, 'full_payment',
  p_request_id => '116-plain', p_new_buyer => '{"first_name":"Plain","last_name":"Prueba","phone":"1"}')) $$, 'a sale without initial collection is accepted');
select lives_ok($$ insert into ids(k, id) values ('sale_c', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('bond_c'), null, 'full_payment',
  p_request_id => '116-cash', p_new_buyer => '{"first_name":"Cash","last_name":"Prueba","phone":"2"}', p_collect_initial => true, p_payment_method => 'cash')) $$,
  'a cash initial collection is accepted');
reset role;
select is((select status from public.sales where id = pg_temp.id('sale_c')), 'pending', 'the sale stays pending');
select is((select array[m.status, m.method, m.source] from public.received_movements m join public.movement_allocations a on a.movement_id = m.id
  where a.sale_id = pg_temp.id('sale_c')), array['identified', 'cash', 'collector_cash'], 'the initial collection is a cash movement in custody');
select is((select count(*)::int from public.audit_log where request_id = '116-cash' and action = 'payment.collector_submit'
  and entity_type = 'received_movement' and new_value->>'method' = 'cash'), 1, 'the cash collection is audited');
select is((select count(*)::int from public.movement_claims where sale_id = pg_temp.id('sale_c')), 0, 'no claim exists for the cash sale');

-- The internal function no longer accepts a transfer.
select pg_temp.act(1);
select throws_ok($$ select public.portal_payment_submit_internal(pg_temp.id('sale_x'), 40, 'transfer',
  jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id('inst_x'), 'amount_applied', 40)), null, '116-internal', null, false) $$,
  '22023', 'invalid payment amount or method', 'the internal function rejects transfer');
select is((select count(*)::int from public.movement_claims where sale_id = pg_temp.id('sale_x')), 0, 'and creates no claim');
select is((select count(*)::int from public.audit_log where request_id = '116-internal'), 0, 'and no audit row');
select lives_ok($$ select public.portal_payment_submit_internal(pg_temp.id('sale_x'), 40, 'cash',
  jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id('inst_x'), 'amount_applied', 40)), null, '116-internal-cash', null, false) $$,
  'the internal function still takes cash');

-- A claim created by the old path (direct insert respecting the table guards) is still closed when the sale is rejected
-- (matched and conflict claims are covered by 102).
-- Legacy sale: pending, same shape portal_sale_submit left behind with the old transfer branch.
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$ insert into ids(k, id) values ('sale_l', public.portal_sale_submit(pg_temp.id('camp'), pg_temp.id('bond_l'), null, 'full_payment',
  p_request_id => '116-legacy', p_new_buyer => '{"first_name":"Legacy","last_name":"Prueba","phone":"3"}')) $$, 'legacy pending sale');
reset role;
insert into public.movement_claims(claimed_by, collector_id, claimed_amount, claimed_paid_at, sale_id, installments, request_id)
select 'b1160000-0000-0000-0000-000000000001'::uuid, pg_temp.id('col'), i.amount, now(), pg_temp.id('sale_l'),
  jsonb_build_array(jsonb_build_object('installment_id', i.id, 'amount', i.amount)), '116-legacy'
from public.installments i join public.payment_plans pp on pp.id = i.payment_plan_id
where pp.sale_id = pg_temp.id('sale_l') and pp.status = 'active' and i.installment_number = 1;
select is((select status from public.movement_claims where sale_id = pg_temp.id('sale_l')), 'open', 'the legacy initial transfer claim is open');
select pg_temp.act(2);
set local role authenticated;
select lives_ok($$ select public.sale_reject_collector_submission(pg_temp.id('sale_l'), 'Rechazada', '116-reject') $$, 'the sale reject still works');
reset role;
select is((select status from public.movement_claims where sale_id = pg_temp.id('sale_l')), 'expired', 'the legacy open claim is closed with the sale');
select is((select count(*)::int from public.audit_log where request_id = '116-reject' and action = 'movement_claim.expire'), 1, 'its closing is audited');

select * from finish();
rollback;
