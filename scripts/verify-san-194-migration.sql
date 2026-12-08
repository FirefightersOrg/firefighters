-- SAN-194 legacy-data check. Run by scripts/verify-san-194-migration.sh against a database reset to the migration
-- BEFORE 20270142000000 (so settlement_close still writes paid_advance). Everything is rolled back at the end.
-- The shell script splices the migration file in at the "-- MIGRATION" marker line.
begin;
set local time zone 'America/Argentina/Buenos_Aires';

-- Legacy fixtures through the real functions of the previous version.
insert into auth.users(id, email) values ('a1940000-0000-0000-0000-000000000001', 'san194-legacy@example.com');
insert into public.profiles(id, auth_user_id, full_name, email, status)
values ('b1940000-0000-0000-0000-000000000001', 'a1940000-0000-0000-0000-000000000001', 'SAN194 legacy', 'san194-legacy@example.com', 'active');
insert into public.user_roles(user_id, role_id) select 'b1940000-0000-0000-0000-000000000001', id from public.roles where name = 'admin';
select set_config('request.jwt.claims', '{"sub":"a1940000-0000-0000-0000-000000000001","role":"authenticated"}', true);

create temp table ids(k text primary key, id uuid);
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where k = $1 $$;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'America/Argentina/Buenos_Aires')::date $$;

with x as (insert into public.campaigns(name, simple_bond_value, installment_count, installment_value, barcode_mode)
  values ('SAN194 legacy', 100, 1, 100, 'base_number') returning id) insert into ids select 'campaign', id from x;
with x as (insert into public.collectors(display_name) values ('Cobrador 194') returning id) insert into ids select 'collector', id from x;
with x as (insert into public.buyers(type, first_name) values ('individual', 'Comprador 194') returning id) insert into ids select 'buyer', id from x;
insert into public.commission_rules(campaign_id, rule_type, percentage, valid_from)
values (pg_temp.id('campaign'), 'cash_full_payment', 10, current_date - 100), (pg_temp.id('campaign'), 'installment_first', 20, current_date - 100);

create function pg_temp.mk(k text, due int) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid;
begin
  insert into public.bonds(campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
  values (pg_temp.id('campaign'), 'simple', 'printed', 1, 100, 'available') returning id into b;
  insert into public.sales(campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, created_by, sold_at)
  values (pg_temp.id('campaign'), b, pg_temp.id('buyer'), pg_temp.id('collector'), 'installments', 100,
    'b1940000-0000-0000-0000-000000000001', now() - interval '90 days') returning id into s;
  insert into public.payment_plans(sale_id, installment_count, total_amount) values (s, 1, 100) returning id into pp;
  insert into public.installments(payment_plan_id, installment_number, due_date, amount)
  values (pp, 1, pg_temp.today() + due, 100) returning id into i;
  insert into ids values (k || '_sale', s), (k || '_inst', i);
end $$;
-- over: legacy overdue (due -10); adv: paid_advance (paid today, due +20); late: paid (due -5); pend: pending; waiting:
-- payment in an open settlement; annul: paid then payment annulled (back to pending by correction);
-- draft / rejected: collector-style drafts (the rejected one annulled without a settlement).
select pg_temp.mk('over', -10);
select pg_temp.mk('adv', 20);
select pg_temp.mk('late', -5);
select pg_temp.mk('pend', 15);
select pg_temp.mk('annul', 10);
select pg_temp.mk('draft', 10);
select pg_temp.mk('rej', 10);

update public.installments set status = 'overdue' where id = pg_temp.id('over_inst');

insert into ids values ('s1', public.settlement_open(pg_temp.id('campaign'), pg_temp.id('collector')));
insert into ids values
  ('p_adv', public.settlement_add_payment(pg_temp.id('s1'), pg_temp.id('adv_sale'), 100, 'cash',
    jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id('adv_inst'), 'amount_applied', 100)), pg_temp.today() - 3)),
  ('p_late', public.settlement_add_payment(pg_temp.id('s1'), pg_temp.id('late_sale'), 100, 'cash',
    jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id('late_inst'), 'amount_applied', 100)), pg_temp.today())),
  ('p_annul', public.settlement_add_payment(pg_temp.id('s1'), pg_temp.id('annul_sale'), 100, 'transfer',
    jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id('annul_inst'), 'amount_applied', 100)), pg_temp.today()));
select public.settlement_close(pg_temp.id('s1'));
select public.payment_annul(pg_temp.id('p_annul'), 'legacy annul');
insert into ids values ('s2', public.settlement_open(pg_temp.id('campaign'), pg_temp.id('collector')));
insert into ids values ('p_wait', public.settlement_add_payment(pg_temp.id('s2'), pg_temp.id('pend_sale'), 40, 'cash',
  jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id('pend_inst'), 'amount_applied', 40)), pg_temp.today()));
-- A draft (no settlement) and a rejected draft (annulled, no settlement), as the collector portal leaves them.
insert into public.payments(campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date, status, created_by, submitted_by_collector)
values (pg_temp.id('campaign'), pg_temp.id('draft_sale'), pg_temp.id('collector'), pg_temp.id('buyer'), null, 30, 'cash', pg_temp.today(), 'draft',
  'b1940000-0000-0000-0000-000000000001', true);
with x as (insert into public.payments(campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date, status, created_by, submitted_by_collector)
  values (pg_temp.id('campaign'), pg_temp.id('rej_sale'), pg_temp.id('collector'), pg_temp.id('buyer'), null, 30, 'cash', pg_temp.today(), 'draft',
    'b1940000-0000-0000-0000-000000000001', true) returning id)
insert into ids select 'p_rej', id from x;
update public.payments set status = 'annulled', annulled_by = 'b1940000-0000-0000-0000-000000000001', annulled_at = now(), annulment_reason = 'rejected'
where id = pg_temp.id('p_rej');

-- Legacy facts before the migration.
do $$
begin
  if (select status from public.installments where id = pg_temp.id('over_inst')) <> 'overdue' then raise exception 'setup: no legacy overdue'; end if;
  if (select status from public.installments where id = pg_temp.id('adv_inst')) <> 'paid_advance' then raise exception 'setup: no legacy paid_advance'; end if;
  if (select status from public.installments where id = pg_temp.id('late_inst')) <> 'paid' then raise exception 'setup: no legacy paid'; end if;
  raise notice 'setup: legacy overdue, paid_advance, paid, pending, draft, rejected draft and settled payments in place';
end $$;
create temp table before_inst as select id, status, updated_at from public.installments;
create temp table before_pay as select id, status, settlement_id, updated_at from public.payments;

-- The fixtures queued deferred constraint triggers: ALTER TABLE in the migration needs them fired.
set constraints all immediate;

-- MIGRATION

do $$
declare
  v text;
begin
  -- Statuses: overdue -> pending, paid_advance -> paid, the rest untouched.
  foreach v in array array['over_inst:pending', 'adv_inst:paid', 'late_inst:paid', 'pend_inst:pending', 'annul_inst:pending', 'draft_inst:pending', 'rej_inst:pending'] loop
    if (select status from public.installments where id = pg_temp.id(split_part(v, ':', 1))) <> split_part(v, ':', 2) then
      raise exception 'FAIL %: got %', v, (select status from public.installments where id = pg_temp.id(split_part(v, ':', 1)));
    end if;
    raise notice 'ok  % ', v;
  end loop;
  if exists (select 1 from public.installments where status not in ('pending', 'paid', 'annulled')) then
    raise exception 'FAIL: installments with a legacy status remain';
  end if;
  raise notice 'ok  only pending / paid / annulled remain';
  if exists (select 1 from public.installments i join before_inst b using (id) where i.updated_at <> b.updated_at) then
    raise exception 'FAIL: installments.updated_at changed by the backfill';
  end if;
  raise notice 'ok  installments.updated_at unchanged';
  if (select count(*) from public.installments) <> (select count(*) from before_inst) then raise exception 'FAIL: installments lost'; end if;
  -- The legacy facts survive as computed values.
  if public.installment_display_status('paid', pg_temp.today() + 20, public.installment_last_payment_date(pg_temp.id('adv_inst'))) <> 'paid_advance' then
    raise exception 'FAIL: the former paid_advance is not advance by the computed rule (paid 3 days before the due date)';
  end if;
  raise notice 'ok  the former paid_advance computes as paid_advance (payment_date before due_date)';
  if public.installment_display_status('pending', pg_temp.today() - 10, null) <> 'overdue' then raise exception 'FAIL: the former overdue is not overdue'; end if;
  raise notice 'ok  the former overdue computes as overdue (pending and past due)';
  -- Triggers and constraints.
  if (select tgenabled from pg_trigger where tgname = 'installments_guard_update') <> 'O' then
    raise exception 'FAIL: installments_guard_update is not enabled';
  end if;
  raise notice 'ok  installments_guard_update enabled';
  if (select pg_get_constraintdef(oid) from pg_constraint where conname = 'installments_status_check') ~ 'overdue|paid_advance' then
    raise exception 'FAIL: the CHECK still allows overdue/paid_advance';
  end if;
  raise notice 'ok  installments_status_check = pending | paid | annulled';
  begin
    update public.installments set status = 'overdue' where id = pg_temp.id('pend_inst');
    raise exception 'FAIL: overdue accepted after the migration';
  exception when check_violation then raise notice 'ok  overdue is rejected after the migration'; end;
  if (select pg_get_indexdef('public.installments_open_due_idx'::regclass)) !~ 'status = ''pending''' then
    raise exception 'FAIL: partial index not rebuilt';
  end if;
  raise notice 'ok  installments_open_due_idx rebuilt on status = pending';
  -- Payments: untouched, and the new CHECK holds for every legacy state.
  if exists (select 1 from public.payments p join before_pay b using (id) where p.status <> b.status or p.settlement_id is distinct from b.settlement_id) then
    raise exception 'FAIL: payments changed';
  end if;
  if not exists (select 1 from pg_constraint where conname = 'payments_draft_settlement_consistent' and convalidated) then
    raise exception 'FAIL: the payments check is missing or not validated';
  end if;
  raise notice 'ok  payments_draft_settlement_consistent validated; % draft, % rejected draft, % confirmed, % pending_in_settlement, % annulled with settlement',
    (select count(*) from public.payments where status = 'draft'),
    (select count(*) from public.payments where status = 'annulled' and settlement_id is null),
    (select count(*) from public.payments where status = 'confirmed'),
    (select count(*) from public.payments where status = 'pending_in_settlement'),
    (select count(*) from public.payments where status = 'annulled' and settlement_id is not null);
  if (select count(*) from public.payments where status = 'draft') <> 1 or (select count(*) from public.payments where status = 'annulled' and settlement_id is null) <> 1
     or (select count(*) from public.payments where status = 'annulled' and settlement_id is not null) <> 1 then
    raise exception 'FAIL: the legacy payment states are not all present';
  end if;
  -- The writers now go through the helper: an annulment (correction) sends a paid installment back to pending.
  perform public.payment_annul(pg_temp.id('p_late'), 'post-migration annul');
  if (select status from public.installments where id = pg_temp.id('late_inst')) <> 'pending' then raise exception 'FAIL: the correction did not recompute the installment'; end if;
  raise notice 'ok  payment_apply_correction (new version) recomputes through the helper (paid -> pending)';
end $$;

rollback;
