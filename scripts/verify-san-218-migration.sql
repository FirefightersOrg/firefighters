-- SAN-218 legacy-data check. Run by scripts/verify-san-218-migration.sh against a database reset to the migration
-- BEFORE 20270164000000. Inserts legacy-shaped payments, applies the migration (spliced in at the "-- MIGRATION"
-- marker), asserts counts and sums, prints a report and rolls everything back.
\set ON_ERROR_STOP on
begin;
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users (id, email) values ('a2180000-0000-0000-0000-0000000000f1', 'san218-verify@example.com');
insert into public.profiles (id, auth_user_id, full_name, email, status)
values ('b2180000-0000-0000-0000-0000000000f1', 'a2180000-0000-0000-0000-0000000000f1', 'SAN-218 verify', 'san218-verify@example.com', 'active');
insert into public.collectors (id, display_name) values ('d2180000-0000-0000-0000-0000000000f1', 'Cobrador 218');
insert into public.buyers (id, type, first_name) values ('e2180000-0000-0000-0000-0000000000f1', 'individual', 'Legacy');
insert into public.campaigns (id, name, simple_bond_value, installment_count, installment_value, barcode_mode, starts_at, ends_at)
values ('c2180000-0000-0000-0000-0000000000f1', 'SAN-218 open', 150, 2, 75, 'base_number', current_date - 100, current_date + 365),
       ('c2180000-0000-0000-0000-0000000000f2', 'SAN-218 closed', 150, 2, 75, 'base_number', current_date - 100, current_date + 365);
update public.campaigns set status = 'active' where id::text like 'c2180000-0000-0000-0000-0000000000f%';
insert into public.settlements (id, campaign_id, collector_id, settlement_number, created_by) values
 ('a3180000-0000-0000-0000-0000000000f1', 'c2180000-0000-0000-0000-0000000000f1', 'd2180000-0000-0000-0000-0000000000f1', 1, 'b2180000-0000-0000-0000-0000000000f1'),
 ('a3180000-0000-0000-0000-0000000000f2', 'c2180000-0000-0000-0000-0000000000f2', 'd2180000-0000-0000-0000-0000000000f1', 1, 'b2180000-0000-0000-0000-0000000000f1');

-- Eight sales of 150 (100 + 50): 1..7 in the open campaign, 8 in the one that will be closed.
create temp table v218(k text primary key, id uuid not null);
do $$
declare n int; camp uuid; b uuid; s uuid; pp uuid; i1 uuid; i2 uuid;
begin
  for n in 1..8 loop
    camp := case when n = 8 then 'c2180000-0000-0000-0000-0000000000f2' else 'c2180000-0000-0000-0000-0000000000f1' end;
    insert into public.bonds (campaign_id, kind, origin, commercial_unit_count, total_value) values (camp, 'simple', 'printed', 1, 150) returning id into b;
    insert into public.bond_numbers (campaign_id, bond_id, number_value, number_kind) values (camp, b, 2180 + n, 'base');
    update public.bonds set commercial_status = 'delivered_to_collector', current_collector_id = 'd2180000-0000-0000-0000-0000000000f1' where id = b;
    update public.bonds set commercial_status = 'sold', current_buyer_id = 'e2180000-0000-0000-0000-0000000000f1' where id = b;
    insert into public.sales (campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, sold_at, created_by)
    values (camp, b, 'e2180000-0000-0000-0000-0000000000f1', 'd2180000-0000-0000-0000-0000000000f1', 'installments', 150, now() - interval '40 days', 'b2180000-0000-0000-0000-0000000000f1') returning id into s;
    insert into public.payment_plans (sale_id, installment_count, total_amount) values (s, 2, 150) returning id into pp;
    insert into public.installments (payment_plan_id, installment_number, due_date, amount) values (pp, 1, current_date - 20, 100) returning id into i1;
    insert into public.installments (payment_plan_id, installment_number, due_date, amount) values (pp, 2, current_date - 10, 50) returning id into i2;
    insert into v218 values ('s' || n, s), ('a' || n, i1), ('b' || n, i2), ('c' || n, camp);
  end loop;
end $$;

-- Legacy payments by status: pending in the settlement, then moved on as settlement_close / corrections leave them.
create function pg_temp.pay(pk text, n int, method text, amount_a numeric, amount_b numeric, final_status text, draft boolean default false)
returns void language plpgsql as $$
declare p uuid; total numeric := amount_a + coalesce(amount_b, 0); set_id uuid;
begin
  set_id := case when n = 8 then 'a3180000-0000-0000-0000-0000000000f2'::uuid else 'a3180000-0000-0000-0000-0000000000f1'::uuid end;
  insert into public.payments (campaign_id, sale_id, collector_id, buyer_id, settlement_id, amount, payment_method, payment_date, status, created_by, submitted_by_collector)
  values ((select id from v218 where v218.k = 'c' || n), (select id from v218 where v218.k = 's' || n), 'd2180000-0000-0000-0000-0000000000f1', 'e2180000-0000-0000-0000-0000000000f1',
    case when draft then null else set_id end, total, method, current_date - 5, case when draft then 'draft' else 'pending_in_settlement' end,
    'b2180000-0000-0000-0000-0000000000f1', draft)
  returning id into p;
  insert into public.payment_installments (payment_id, installment_id, amount_applied) values (p, (select id from v218 where v218.k = 'a' || n), amount_a);
  if amount_b is not null then
    insert into public.payment_installments (payment_id, installment_id, amount_applied) values (p, (select id from v218 where v218.k = 'b' || n), amount_b);
  end if;
  if final_status in ('confirmed', 'adjusted') then update public.payments set status = 'confirmed' where id = p; end if;
  if final_status = 'adjusted' then
    perform set_config('app.payment_correction', p::text, true);
    update public.payments set status = 'adjusted' where id = p;
  end if;
  if final_status = 'annulled' then
    update public.payments set status = 'annulled', annulled_by = 'b2180000-0000-0000-0000-0000000000f1', annulled_at = now(), annulment_reason = 'SAN-218 verify' where id = p;
  end if;
  insert into v218 values (pk, p);
end $$;
select pg_temp.pay('p1', 1, 'cash', 100, null, 'confirmed');
select pg_temp.pay('p2', 2, 'transfer', 100, 50, 'confirmed');
select pg_temp.pay('p3', 3, 'cash', 100, 50, 'confirmed');
select pg_temp.pay('p4', 4, 'cash', 100, null, 'pending_in_settlement');
select pg_temp.pay('p5', 5, 'cash', 100, null, 'annulled');
select pg_temp.pay('p6', 6, 'transfer', 100, null, 'adjusted');
select pg_temp.pay('p7', 7, 'cash', 100, null, 'draft', true);
select pg_temp.pay('p8', 8, 'cash', 100, null, 'confirmed');
update public.campaigns set status = 'closing' where id = 'c2180000-0000-0000-0000-0000000000f2';
update public.campaigns set status = 'closed' where id = 'c2180000-0000-0000-0000-0000000000f2';

create temp table before_payments as
  select id, status, amount, payment_method, payment_date, settlement_id, counts_from_date from public.payments;
create temp table before_installments as select payment_id, installment_id, amount_applied from public.payment_installments;

-- MIGRATION

\echo ''
\echo 'SAN-218 report'
select k as payment, p.status, p.amount, m.source, m.status as movement_status,
  (select sum(a.amount) from public.movement_allocations a where a.payment_id = p.id and a.status = 'applied') as applied
from v218 join public.payments p on p.id = v218.id left join public.received_movements m on m.id = p.received_movement_id
where k like 'p%' order by k;
select * from public.movement_legacy_reconcile_internal() where campaign_id = 'c2180000-0000-0000-0000-0000000000f1';

do $$
declare bad int;
begin
  -- the three confirmed payments of the open campaign, and only them
  if (select count(*) from public.received_movements m join v218 on v218.id = (select p.id from public.payments p where p.received_movement_id = m.id)
      where m.source = 'legacy' and v218.k in ('p1','p2','p3')) <> 3 then raise exception 'SAN-218 verify: expected 3 legacy movements'; end if;
  if exists (select 1 from public.payments p join v218 on v218.id = p.id where v218.k in ('p4','p5','p6','p7','p8') and p.received_movement_id is not null)
    then raise exception 'SAN-218 verify: pending, annulled, adjusted, draft or closed-campaign payment got a movement'; end if;
  -- each movement: gross = payment amount = applied allocations, confirmed, paid on the payment day
  select count(*) into bad from public.payments p join public.received_movements m on m.id = p.received_movement_id
    where m.source = 'legacy' and (m.gross_amount <> p.amount or m.status <> 'confirmed' or m.method <> p.payment_method
      or (m.paid_at at time zone 'America/Argentina/Buenos_Aires')::date <> p.payment_date
      or (select coalesce(sum(a.amount),0) from public.movement_allocations a where a.payment_id = p.id and a.status = 'applied') <> p.amount);
  if bad > 0 then raise exception 'SAN-218 verify: % legacy movement(s) do not match their payment', bad; end if;
  -- the payments themselves did not change, and neither did their installments
  select count(*) into bad from before_payments b join public.payments p on p.id = b.id
    where (b.status, b.amount, b.payment_method, b.payment_date, b.settlement_id, b.counts_from_date)
      is distinct from (p.status, p.amount, p.payment_method, p.payment_date, p.settlement_id, p.counts_from_date);
  if bad > 0 then raise exception 'SAN-218 verify: % payment(s) changed', bad; end if;
  if (select count(*) from public.payment_installments) <> (select count(*) from before_installments)
    then raise exception 'SAN-218 verify: payment installments changed'; end if;
  -- the deploy run is audited once, the legacy path stays on, and the reconciliation flags what is left
  if (select count(*) from public.audit_log where action = 'movement.legacy_backfill' and reason = 'SAN-218 migration 20270164000000') <> 1
    then raise exception 'SAN-218 verify: expected one audit row for the deploy run'; end if;
  if not (select legacy_payments_enabled from public.movement_settings) then raise exception 'SAN-218 verify: the legacy path must start on'; end if;
  if (select (without_movement, pending_in_settlement, collector_drafts, ok) from public.movement_legacy_reconcile_internal()
      where campaign_id = 'c2180000-0000-0000-0000-0000000000f1') is distinct from (0::bigint, 1::bigint, 1::bigint, false)
    then raise exception 'SAN-218 verify: reconciliation should flag the pending payment and the draft'; end if;
  if exists (select 1 from public.movement_legacy_reconcile_internal() where campaign_id = 'c2180000-0000-0000-0000-0000000000f2')
    then raise exception 'SAN-218 verify: a closed campaign is not reconciled'; end if;
end $$;
\echo 'SAN-218 checks passed.'
rollback;
