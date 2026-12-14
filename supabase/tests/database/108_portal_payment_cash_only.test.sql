-- SAN-223: portal_payment_submit takes cash only; transfers are notified with portal_transfer_claim_submit.
begin;
set local timezone = 'America/Argentina/Buenos_Aires';
select plan(14);

insert into auth.users(id, email)
select ('a1080000-0000-0000-0000-00000000000' || n)::uuid, 'san223-' || n || '@example.com' from generate_series(1, 3) n;
insert into public.profiles(id, auth_user_id, full_name, email, status)
select ('b1080000-0000-0000-0000-00000000000' || n)::uuid, ('a1080000-0000-0000-0000-00000000000' || n)::uuid,
  'SAN223 ' || n, 'san223-' || n || '@example.com', 'active' from generate_series(1, 3) n;
-- 1 collector, 2 admin (creates the sale), 3 no role at all.
insert into public.user_roles(user_id, role_id)
select ('b1080000-0000-0000-0000-00000000000' || v.n)::uuid, r.id
from (values (1, 'collector'), (2, 'admin')) v(n, name) join public.roles r on r.name = v.name;

create function pg_temp.act(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a1080000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true) $$;
create temp table ids(k text primary key, id uuid not null default gen_random_uuid());
grant select, insert on ids to authenticated, anon;
insert into ids(k) select unnest(array['camp', 'col', 'buyer', 'bond', 'sale', 'plan', 'inst']);
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where ids.k = $1 $$;
create function pg_temp.app(a numeric) returns jsonb language sql stable as $$
  select jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id('inst'), 'amount_applied', a)) $$;
grant execute on function pg_temp.act(int), pg_temp.id(text), pg_temp.app(numeric) to authenticated, anon;

insert into public.campaigns(id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values (pg_temp.id('camp'), 'SAN223', 100, 1, 100, 'base_number');
update public.campaigns set status = 'active', starts_at = current_date - 1, ends_at = current_date + 365 where id = pg_temp.id('camp');
insert into public.collectors(id, display_name, user_profile_id, status)
values (pg_temp.id('col'), 'A', 'b1080000-0000-0000-0000-000000000001', 'active');
insert into public.buyers(id, type, first_name, last_name) values (pg_temp.id('buyer'), 'individual', 'Ana', 'Compradora');
insert into public.bonds(id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status, current_collector_id)
values (pg_temp.id('bond'), pg_temp.id('camp'), 'simple', 'printed', 1, 100, 'available', pg_temp.id('col'));
insert into public.bond_numbers(campaign_id, bond_id, number_value, number_kind) values (pg_temp.id('camp'), pg_temp.id('bond'), 31, 'base');
insert into public.sales(id, campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, created_by)
values (pg_temp.id('sale'), pg_temp.id('camp'), pg_temp.id('bond'), pg_temp.id('buyer'), pg_temp.id('col'), 'installments', 100,
  'b1080000-0000-0000-0000-000000000002');
insert into public.payment_plans(id, sale_id, installment_count, total_amount) values (pg_temp.id('plan'), pg_temp.id('sale'), 1, 100);
insert into public.installments(id, payment_plan_id, installment_number, due_date, amount)
values (pg_temp.id('inst'), pg_temp.id('plan'), 1, current_date + 5, 100);

-- Privileges are exactly those of the original function.
select is((select count(*)::int from pg_proc p where p.oid = 'public.portal_payment_submit(uuid,numeric,text,jsonb,date,text,text)'::regprocedure
  and p.prosecdef and p.proconfig @> array['search_path=""']), 1, 'SECURITY DEFINER with an empty search_path');
select is((select array[has_function_privilege('authenticated', p.oid, 'execute'), has_function_privilege('anon', p.oid, 'execute'),
  has_function_privilege('service_role', p.oid, 'execute'), has_function_privilege('public', p.oid, 'execute')]
  from pg_proc p where p.oid = 'public.portal_payment_submit(uuid,numeric,text,jsonb,date,text,text)'::regprocedure),
  array[true, false, false, false], 'executable by authenticated only');
select is((select has_function_privilege('authenticated', 'public.portal_payment_submit_internal(uuid,numeric,text,jsonb,date,text,text,boolean)', 'execute')),
  false, 'the internal function stays unreachable');

-- A caller without the permission gets the permission error first, even with the retired method.
select pg_temp.act(3);
set local role authenticated;
select throws_ok($$ select public.portal_payment_submit(pg_temp.id('sale'), 40, 'transfer', pg_temp.app(40), null, '108-deny-perm') $$,
  '42501', null, 'no permission: the permission error comes before the method check');

-- Transfer is rejected for the collector, and leaves nothing behind.
reset role;
select pg_temp.act(1);
set local role authenticated;
select throws_ok($$ select public.portal_payment_submit(pg_temp.id('sale'), 40, 'transfer', pg_temp.app(40), null, '108-transfer') $$,
  '22023', 'transfer payments must be notified with portal_transfer_claim_submit', 'transfer is rejected with 22023');
select throws_ok($$ select public.portal_payment_submit(pg_temp.id('sale'), 40, 'check', pg_temp.app(40), null, '108-check') $$,
  '22023', 'invalid payment amount or method', 'any other method keeps the generic rejection');
reset role;
select is((select count(*)::int from public.movement_claims where sale_id = pg_temp.id('sale')), 0, 'no claim was created');
select is((select count(*)::int from public.received_movements where campaign_id = pg_temp.id('camp')), 0, 'no movement was created');
select is((select count(*)::int from public.audit_log where request_id in ('108-transfer', '108-check', '108-deny-perm')), 0, 'no audit row was written');

-- Cash still works.
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$ insert into ids(k, id) values ('cash', public.portal_payment_submit(pg_temp.id('sale'), 40, 'cash', pg_temp.app(40), null, '108-cash', 'En mano')) $$,
  'cash is accepted');
reset role;
select is((select array[status, method, source] from public.received_movements where id = pg_temp.id('cash')),
  array['identified', 'cash', 'collector_cash'], 'cash creates an identified movement in collector custody');
select is((select count(*)::int from public.audit_log where request_id = '108-cash' and action = 'payment.collector_submit'
  and entity_type = 'received_movement'), 1, 'cash writes its audit row');

-- The notice flow is the way to tell about a transfer.
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$ select public.portal_transfer_claim_submit(pg_temp.id('sale'), 60, pg_temp.app(60), '108-OP1', null, '108-notice') $$,
  'a transfer is notified with portal_transfer_claim_submit');
reset role;
select is((select count(*)::int from public.movement_claims where sale_id = pg_temp.id('sale')), 1, 'the notice created the claim');

select * from finish();
rollback;
