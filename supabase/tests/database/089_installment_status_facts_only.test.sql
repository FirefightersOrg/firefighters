-- SAN-194: installments store only facts (pending | paid | annulled). "Vencida" and "pagada por adelantado" are computed
-- by stable helpers; ONE internal helper (installment_recompute_status) writes the status. On a dataset with partial
-- payments, a payment covering several installments, an annulled payment, a method correction, a payment waiting in an
-- open settlement and an annulled installment, the stored status equals the one derived from the confirmed
-- applications for EVERY installment, and every reader (reports, portal) agrees with the helpers. pg_proc guards fail
-- when another function writes installments.status. Payments: draft <=> no settlement (a rejected draft is annulled).
begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(45);

insert into auth.users(id, email)
select ('a8900000-0000-0000-0000-00000000000' || n)::uuid, 'san194-' || n || '@example.com' from generate_series(1, 2) n;
insert into public.profiles(id, auth_user_id, full_name, email, status)
select ('b8900000-0000-0000-0000-00000000000' || n)::uuid, ('a8900000-0000-0000-0000-00000000000' || n)::uuid,
  'SAN194 ' || n, 'san194-' || n || '@example.com', 'active' from generate_series(1, 2) n;
insert into public.user_roles(user_id, role_id)
select ('b8900000-0000-0000-0000-00000000000' || v.n)::uuid, r.id
from (values (1, 'admin'), (2, 'collector')) v(n, name) join public.roles r on r.name = v.name;
create function pg_temp.act(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a8900000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true) $$;
grant execute on function pg_temp.act(int) to authenticated;
select pg_temp.act(1);

create temp table ids(k text primary key, id uuid);
grant select on ids to authenticated;
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where k = $1 $$;
grant execute on function pg_temp.id(text) to authenticated;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'America/Argentina/Buenos_Aires')::date $$;

with x as (insert into public.campaigns(name, simple_bond_value, installment_count, installment_value, barcode_mode)
  values ('SAN194', 100, 1, 100, 'base_number') returning id) insert into ids select 'campaign', id from x;
with x as (insert into public.collectors(display_name, user_profile_id) values ('SAN194 collector', 'b8900000-0000-0000-0000-000000000002') returning id)
  insert into ids select 'collector', id from x;
with x as (insert into public.buyers(type, first_name) values ('individual', 'SAN194 buyer') returning id) insert into ids select 'buyer', id from x;
insert into public.commission_rules(campaign_id, rule_type, percentage, valid_from)
values (pg_temp.id('campaign'), 'cash_full_payment', 10, current_date - 100), (pg_temp.id('campaign'), 'installment_first', 20, current_date - 100);

-- Sales: A 3 installments (-60, -30, +30 days), B 1 (+20), C 1 (-10), D 1 (+20), E 2 (-5, +5), F 1 (-3), G 1 (-2).
create function pg_temp.mk(k text, due int[]) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid; n int;
begin
  insert into public.bonds(campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
  values (pg_temp.id('campaign'), 'simple', 'printed', 1, 100, 'available') returning id into b;
  insert into public.sales(campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, created_by, sold_at)
  values (pg_temp.id('campaign'), b, pg_temp.id('buyer'), pg_temp.id('collector'), 'installments', 100 * array_length(due, 1),
    'b8900000-0000-0000-0000-000000000001', now() - interval '90 days') returning id into s;
  insert into public.payment_plans(sale_id, installment_count, total_amount) values (s, array_length(due, 1), 100 * array_length(due, 1)) returning id into pp;
  insert into ids values (k || '_sale', s);
  for n in 1..array_length(due, 1) loop
    insert into public.installments(payment_plan_id, installment_number, due_date, amount)
    values (pp, n, pg_temp.today() + due[n], 100) returning id into i;
    insert into ids values (k || '_i' || n, i);
  end loop;
end $$;
select pg_temp.mk('a', array[-60, -30, 30]);
select pg_temp.mk('b', array[20]);
select pg_temp.mk('c', array[-10]);
select pg_temp.mk('d', array[20]);
select pg_temp.mk('e', array[-5, 5]);
select pg_temp.mk('f', array[-3]);
select pg_temp.mk('g', array[-2]);
-- H: partial payment before the due date, FINAL payment after it (not advance). I: both payments before the due date (advance).
select pg_temp.mk('h', array[-5]);
select pg_temp.mk('i', array[10]);

create function pg_temp.pay(p_key text, p_set text, p_sale text, p_amount numeric, p_method text, p_on int, p_apps jsonb) returns void language plpgsql as $$
declare v_apps jsonb;
begin
  select jsonb_agg(jsonb_build_object('installment_id', pg_temp.id(e.key), 'amount_applied', e.value::numeric)) into v_apps
  from jsonb_each_text(p_apps) e;
  insert into ids values (p_key, public.settlement_add_payment(pg_temp.id(p_set), pg_temp.id(p_sale || '_sale'), p_amount, p_method, v_apps, pg_temp.today() + p_on));
end $$;

-- Settlement 1: A pays 150 (installment 1 in full, half of 2), B, D, G pay in full, E pays 200 for both installments.
insert into ids values ('s1', public.settlement_open(pg_temp.id('campaign'), pg_temp.id('collector')));
select pg_temp.pay('pa1', 's1', 'a', 150, 'cash', -1, '{"a_i1": 100, "a_i2": 50}');
select pg_temp.pay('pb', 's1', 'b', 100, 'cash', -5, '{"b_i1": 100}');
select pg_temp.pay('pd', 's1', 'd', 100, 'cash', -3, '{"d_i1": 100}');
select pg_temp.pay('pe', 's1', 'e', 200, 'transfer', -1, '{"e_i1": 100, "e_i2": 100}');
select pg_temp.pay('pg', 's1', 'g', 100, 'cash', -2, '{"g_i1": 100}');
select pg_temp.pay('ph1', 's1', 'h', 40, 'cash', -20, '{"h_i1": 40}');
select pg_temp.pay('pi1', 's1', 'i', 40, 'cash', -1, '{"i_i1": 40}');

create function pg_temp.st(k text) returns text language sql stable as $$ select status from public.installments where id = pg_temp.id(k) $$;
select is(pg_temp.st('a_i1'), 'pending', 'a payment waiting in an open settlement does not change the status');
select public.settlement_close(pg_temp.id('s1'));
select is((pg_temp.st('a_i1'), pg_temp.st('a_i2'), pg_temp.st('a_i3'))::text, '(paid,pending,pending)', 'the close pays what is covered; a partial payment stays pending');
select is((pg_temp.st('e_i1'), pg_temp.st('e_i2'), pg_temp.st('b_i1'))::text, '(paid,paid,paid)', 'one payment covering several installments pays them all');

-- After the close: annul B and E payments, change D's method, annul the paid installment of G.
select public.payment_annul(pg_temp.id('pb'), 'san194 annul b');
select public.payment_annul(pg_temp.id('pe'), 'san194 annul e');
select public.payment_correct_method(pg_temp.id('pd'), 'transfer', 'san194 method');
update public.installments set status = 'annulled' where id = pg_temp.id('g_i1');
select is((pg_temp.st('b_i1'), pg_temp.st('e_i1'), pg_temp.st('e_i2'))::text, '(pending,pending,pending)', 'an annulled payment sends its installments back to pending');
select is(pg_temp.st('d_i1'), 'paid', 'a method correction keeps the installment paid');

-- Settlement 2: A completes installment 2 and pays installment 3 in advance; F pays 60 of 100. Settlement 3 stays open (C).
insert into ids values ('s2', public.settlement_open(pg_temp.id('campaign'), pg_temp.id('collector')));
select pg_temp.pay('pa2', 's2', 'a', 150, 'cash', 0, '{"a_i2": 50, "a_i3": 100}');
select pg_temp.pay('pf', 's2', 'f', 60, 'cash', 0, '{"f_i1": 60}');
select pg_temp.pay('ph2', 's2', 'h', 60, 'cash', 0, '{"h_i1": 60}');
select pg_temp.pay('pi2', 's2', 'i', 60, 'cash', -2, '{"i_i1": 60}');
select public.settlement_close(pg_temp.id('s2'));
select is((pg_temp.st('a_i2'), pg_temp.st('a_i3'), pg_temp.st('f_i1'))::text, '(paid,paid,pending)', 'a second payment completes the partial installment; a short payment stays pending');
insert into ids values ('s3', public.settlement_open(pg_temp.id('campaign'), pg_temp.id('collector')));
select pg_temp.pay('pc', 's3', 'c', 100, 'cash', 0, '{"c_i1": 100}');
select is(pg_temp.st('c_i1'), 'pending', 'an open settlement leaves its installments pending');

-- 1. Cross-consistency: stored status = derived from the confirmed applications, for EVERY installment.
create function pg_temp.expected(p_id uuid) returns text language sql stable as $$
  select case when i.status = 'annulled' then 'annulled'
    when coalesce((select sum(pi.amount_applied) from public.payment_installments pi join public.payments p on p.id = pi.payment_id
      where pi.installment_id = i.id and p.status = 'confirmed'), 0) >= i.amount then 'paid' else 'pending' end
  from public.installments i where i.id = p_id $$;
select is((select count(*)::int from public.installments where status <> pg_temp.expected(id)), 0, 'stored status equals the recomputed one in every installment');
select is((select count(*)::int from public.installments), 12, 'the dataset has 12 installments');
select is((select string_agg(status || ':' || n, ',' order by status) from (select status, count(*) n from public.installments group by 1) t),
  'annulled:1,paid:6,pending:5', 'stored statuses are only pending, paid and annulled (6 paid, 5 pending, 1 annulled)');
-- The helper is idempotent on every installment and repairs a desynchronised one.
select is((select count(*)::int from public.installments where public.installment_recompute_status(id) <> status), 0, 'recomputing changes nothing when the stored status is right');
set constraints all immediate;
alter table public.installments disable trigger installments_guard_update;
update public.installments set status = 'paid' where id = pg_temp.id('f_i1');
select is(public.installment_recompute_status(pg_temp.id('f_i1')), 'pending', 'the helper repairs a stored status that no longer matches the payments');
alter table public.installments enable trigger installments_guard_update;
select is(public.installment_recompute_status(pg_temp.id('g_i1')), 'annulled', 'an annulled installment stays annulled');
select throws_ok($$select public.installment_recompute_status('00000000-0000-0000-0000-000000000000')$$, 'P0002', null, 'an unknown installment fails');

-- 2. The stored values and the computed ones.
select ok((select pg_get_constraintdef(oid) from pg_constraint where conname = 'installments_status_check') !~ 'overdue', 'the CHECK does not list overdue');
select ok((select pg_get_constraintdef(oid) from pg_constraint where conname = 'installments_status_check') !~ 'paid_advance', 'the CHECK does not list paid_advance');
select is(public.installment_is_advance('paid', pg_temp.today() - 5, public.installment_last_payment_date(pg_temp.id('h_i1'))), false,
  'a partial payment before the due date followed by the final payment after it is NOT advance (the last payment counts)');
select is(public.installment_is_advance('paid', pg_temp.today() + 10, public.installment_last_payment_date(pg_temp.id('i_i1'))), true,
  'every payment before the due date: advance');
select throws_ok($$update public.installments set status = 'overdue' where id = pg_temp.id('f_i1')$$, '23514', null, 'overdue is not storable');
select throws_ok($$update public.installments set status = 'paid_advance' where id = pg_temp.id('d_i1')$$, '23514', null, 'paid_advance is not storable');
select is(public.installment_is_overdue('pending', pg_temp.today() - 1), true, 'pending and due yesterday is overdue');
select is(public.installment_is_overdue('pending', pg_temp.today()), false, 'due today is not overdue yet (Buenos Aires)');
select is(public.installment_is_overdue('paid', pg_temp.today() - 30), false, 'a paid installment is never overdue');
select is(public.installment_is_overdue('annulled', pg_temp.today() - 30), false, 'an annulled installment is never overdue');
select is(public.installment_is_advance('paid', pg_temp.today() + 1, pg_temp.today()), true, 'paid before the due date is advance');
select is(public.installment_is_advance('paid', pg_temp.today(), pg_temp.today()), false, 'paid on the due date is not advance');
select is(public.installment_is_advance('pending', pg_temp.today() + 1, pg_temp.today()), false, 'a pending installment is not advance');
select is(public.installment_is_advance('paid', pg_temp.today() + 1, null), false, 'without a confirmed payment date it is not advance');
select is((select string_agg(public.installment_display_status(i.status, i.due_date, public.installment_last_payment_date(i.id)), ',' order by k.k)
  from ids k join public.installments i on i.id = k.id where k.k ~ '^[a-i]_i[0-9]$'),
  'paid,paid,paid_advance,pending,overdue,paid_advance,overdue,pending,overdue,annulled,paid,paid_advance'::text,
  'display statuses of the dataset (a1, a2 paid late; a3 and d paid in advance; c, e1 and f overdue; b and e2 pending; g annulled)');

-- 3. Readers agree with the helpers: report_installments buckets and the portal.
select is((select string_agg(bucket || ':' || installment_count, ',' order by bucket) from public.report_installments(pg_temp.id('campaign'))),
  'advance:3,overdue:3,paid:3,pending:2', 'report_installments: 3 advance, 3 overdue, 3 paid, 2 pending (annulled leaves)');
set local role authenticated;
select pg_temp.act(2);
select is((select overdue_count from public.portal_my_sales(pg_temp.id('campaign')) limit 1) is not null, true, 'the collector reads its sales');
select is((select sum(overdue_count)::int from public.portal_my_sales(pg_temp.id('campaign'))), 3, 'portal_my_sales counts the same 3 overdue installments');
select is((select string_agg(status, ',' order by installment_number) from public.portal_my_sale_installments(pg_temp.id('a_sale'))),
  'paid,paid,paid_advance', 'the portal shows the computed paid_advance for sale A');
select is((select string_agg(status, ',' order by installment_number) from public.portal_my_sale_installments(pg_temp.id('e_sale'))),
  'overdue,pending', 'the portal shows the computed overdue (e1) and pending (e2)');
reset role;
select pg_temp.act(1);

-- 4. Guards over pg_proc.
select ok(not (has_function_privilege('anon', 'public.installment_recompute_status(uuid)', 'execute')
    or has_function_privilege('authenticated', 'public.installment_recompute_status(uuid)', 'execute')
    or has_function_privilege('service_role', 'public.installment_recompute_status(uuid)', 'execute')),
  'no API role can execute the recompute helper');
select is((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where proname = 'installment_recompute_status'), true,
  'the helper is SECURITY DEFINER with an empty search_path');
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' and p.proname <> 'installment_recompute_status'
             and p.prosrc ~* 'update\s+(public\.)?installments'), '',
  'no function other than installment_recompute_status updates installments');
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' and p.prosrc ~* 'paid_advance'
             and p.proname not in ('installment_display_status')), '',
  'paid_advance is only a computed display value (installment_display_status), never compared or stored by another function');
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' and p.prosrc ~* 'status\s*(=|in)\s*\(?\s*''overdue'''
             and p.proname not in ('installment_display_status')), '',
  'no function compares a status with overdue (it is computed with installment_is_overdue)');

-- 5. payments: draft <=> no settlement (a rejected draft is annulled and never had one).
set constraints all immediate;
alter table public.payments disable trigger user;
select throws_ok(format($$insert into public.payments(campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date, status, created_by)
  values (%L, %L, %L, %L, %L, 10, 'cash', current_date, 'draft', 'b8900000-0000-0000-0000-000000000001')$$,
  pg_temp.id('campaign'), pg_temp.id('f_sale'), pg_temp.id('collector'), pg_temp.id('buyer'), pg_temp.id('s3')),
  '23514', null, 'a draft cannot have a settlement');
select throws_ok(format($$insert into public.payments(campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date, status, created_by)
  values (%L, %L, %L, %L, null, 10, 'cash', current_date, 'confirmed', 'b8900000-0000-0000-0000-000000000001')$$,
  pg_temp.id('campaign'), pg_temp.id('f_sale'), pg_temp.id('collector'), pg_temp.id('buyer')),
  '23514', null, 'a confirmed payment needs a settlement');
select lives_ok(format($$insert into public.payments(campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date, status, created_by)
  values (%L, %L, %L, %L, null, 10, 'cash', current_date, 'draft', 'b8900000-0000-0000-0000-000000000001')$$,
  pg_temp.id('campaign'), pg_temp.id('f_sale'), pg_temp.id('collector'), pg_temp.id('buyer')),
  'a draft without a settlement is valid');
select lives_ok(format($$insert into public.payments(campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date, status, created_by, annulled_by, annulled_at, annulment_reason)
  values (%L, %L, %L, %L, null, 10, 'cash', current_date, 'annulled', 'b8900000-0000-0000-0000-000000000001', 'b8900000-0000-0000-0000-000000000001', now(), 'rejected draft')$$,
  pg_temp.id('campaign'), pg_temp.id('f_sale'), pg_temp.id('collector'), pg_temp.id('buyer')),
  'a rejected draft (annulled, never in a settlement) is valid');
alter table public.payments enable trigger user;
select is((select count(*)::int from public.payments where status in ('confirmed', 'annulled', 'adjusted', 'pending_in_settlement') and settlement_id is null and status <> 'annulled'), 0,
  'every real payment of the dataset (confirmed, annulled, adjusted, pending) keeps its settlement');
select is((select count(*)::int from public.payments where status = 'annulled' and settlement_id is not null), 2,
  'payments annulled after the close keep their settlement (B and E)');

select * from finish();
rollback;
