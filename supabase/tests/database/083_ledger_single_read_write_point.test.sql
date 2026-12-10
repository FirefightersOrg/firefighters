-- SAN-189: one read point (ledger_signed_amount) and one write point (ledger_insert_entry) for
-- collector_ledger_entries.affects_balance. Every reader returns the SAME balance on a dataset with balance entries,
-- reference (memo) entries, memo annulments (method change after the close) and an annulled entry; the helper computes
-- the flag; pg_proc guards fail when a new function reads the ledger without the primitive or inserts around the helper.
begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(35);

-- Users: 1 admin (actor), 2 collector linked to the collector below (portal reader).
insert into auth.users(id, email)
select ('a8300000-0000-0000-0000-00000000000' || n)::uuid, 'san189-' || n || '@example.com' from generate_series(1, 2) n;
insert into public.profiles(id, auth_user_id, full_name, email, status)
select ('b8300000-0000-0000-0000-00000000000' || n)::uuid, ('a8300000-0000-0000-0000-00000000000' || n)::uuid,
  'SAN189 ' || n, 'san189-' || n || '@example.com', 'active' from generate_series(1, 2) n;
insert into public.user_roles(user_id, role_id)
select ('b8300000-0000-0000-0000-00000000000' || v.n)::uuid, r.id
from (values (1, 'admin'), (2, 'collector')) v(n, name) join public.roles r on r.name = v.name;
create function pg_temp.act(n int) returns void language sql as $$
  select set_config('request.jwt.claims', format('{"sub":"a8300000-0000-0000-0000-00000000000%s","role":"authenticated"}', n), true) $$;
grant execute on function pg_temp.act(int) to authenticated;
select pg_temp.act(1);

create temp table ids(k text primary key, id uuid);
grant select on ids to authenticated;
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where k = $1 $$;
grant execute on function pg_temp.id(text) to authenticated;

with x as (insert into public.campaigns(name, simple_bond_value, installment_count, installment_value, barcode_mode)
  values ('SAN189', 100, 1, 100, 'base_number') returning id) insert into ids select 'campaign', id from x;
with x as (insert into public.collectors(display_name, user_profile_id) values ('SAN189 collector', 'b8300000-0000-0000-0000-000000000002') returning id)
  insert into ids select 'collector', id from x;
with x as (insert into public.buyers(type, first_name) values ('individual', 'SAN189 buyer') returning id) insert into ids select 'buyer', id from x;
insert into public.commission_rules(campaign_id, rule_type, percentage, valid_from)
values (pg_temp.id('campaign'), 'cash_full_payment', 10, current_date - 10);

-- Three full-payment sales of 100 in one settlement: two cash, one transfer.
do $$
declare k text; b uuid; s uuid; pp uuid; i uuid;
begin
  foreach k in array array['cash1', 'cash2', 'tr1'] loop
    insert into public.bonds(campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
    values (pg_temp.id('campaign'), 'simple', 'printed', 1, 100, 'available') returning id into b;
    insert into public.sales(campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, created_by)
    values (pg_temp.id('campaign'), b, pg_temp.id('buyer'), pg_temp.id('collector'), 'full_payment', 100,
      'b8300000-0000-0000-0000-000000000001') returning id into s;
    insert into public.payment_plans(sale_id, installment_count, total_amount) values (s, 1, 100) returning id into pp;
    insert into public.installments(payment_plan_id, installment_number, due_date, amount)
    values (pp, 1, current_date - 1, 100) returning id into i;
    insert into ids values (k || '_sale', s), (k || '_installment', i);
  end loop;
end $$;
insert into ids values ('settlement', public.settlement_open(pg_temp.id('campaign'), pg_temp.id('collector')));
do $$
declare k text;
begin
  foreach k in array array['cash1', 'cash2', 'tr1'] loop
    insert into ids values (k || '_payment', public.settlement_add_payment(pg_temp.id('settlement'), pg_temp.id(k || '_sale'), 100,
      case when k like 'cash%' then 'cash' else 'transfer' end,
      jsonb_build_array(jsonb_build_object('installment_id', pg_temp.id(k || '_installment'), 'amount_applied', 100))));
  end loop;
end $$;
select public.settlement_close(pg_temp.id('settlement'));
-- A method change after the close (memo annulment + new memo + commission compensation), a manual adjustment that is
-- annulled afterwards, a manual debit and a settled amount: balance entries, memos, memo annulments and an annulled entry.
select public.payment_correct_method(pg_temp.id('cash1_payment'), 'transfer', 'was a transfer', 'san189-m1');
-- The second cash payment changes method too: the cash_settled memo is now fully compensated (status 'compensated').
select public.payment_correct_method(pg_temp.id('cash2_payment'), 'transfer', 'also a transfer', 'san189-m2');
insert into ids values ('top', public.collector_ledger_adjust(pg_temp.id('campaign'), pg_temp.id('collector'), 100, 'collector_credit', 'Top-up', 'san189-top'));
-- A balance entry that is fully compensated by a manual debit (status 'compensated').
insert into ids values ('comp', public.collector_ledger_adjust(pg_temp.id('campaign'), pg_temp.id('collector'), 4, 'collector_credit', 'Compensated', 'san189-comp'));
select public.collector_ledger_adjust(pg_temp.id('campaign'), pg_temp.id('collector'), 4, 'collector_debit', 'Offset', 'san189-comp2', pg_temp.id('comp'));
insert into ids values ('adj', public.collector_ledger_adjust(pg_temp.id('campaign'), pg_temp.id('collector'), 7, 'collector_credit', 'Bonus', 'san189-adj'));
insert into ids values ('wrong', public.collector_ledger_adjust(pg_temp.id('campaign'), pg_temp.id('collector'), 500, 'collector_credit', 'Wrong', 'san189-wrong'));
select public.collector_ledger_annul_entry(pg_temp.id('wrong'), 'typo', 'san189-annul');
select public.collector_ledger_adjust(pg_temp.id('campaign'), pg_temp.id('collector'), 2.50, 'collector_debit', 'Fine', 'san189-fine');
select public.commission_settle(pg_temp.id('campaign'), pg_temp.id('collector'), 1, 'part payout', 'san189-settle');

-- An open settlement with a pending payment (no ledger entry yet) for the settlement_totals cross-check.
do $$
declare b uuid; s uuid; pp uuid; i uuid;
begin
  insert into public.bonds(campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
  values (pg_temp.id('campaign'), 'simple', 'printed', 1, 100, 'available') returning id into b;
  insert into public.sales(campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, created_by)
  values (pg_temp.id('campaign'), b, pg_temp.id('buyer'), pg_temp.id('collector'), 'full_payment', 100,
    'b8300000-0000-0000-0000-000000000001') returning id into s;
  insert into public.payment_plans(sale_id, installment_count, total_amount) values (s, 1, 100) returning id into pp;
  insert into public.installments(payment_plan_id, installment_number, due_date, amount)
  values (pp, 1, current_date - 1, 100) returning id into i;
  insert into ids values ('settlement2', public.settlement_open(pg_temp.id('campaign'), pg_temp.id('collector')));
  perform public.settlement_add_payment(pg_temp.id('settlement2'), s, 100, 'cash',
    jsonb_build_array(jsonb_build_object('installment_id', i, 'amount_applied', 100)));
end $$;

-- 1. The dataset exercises every kind of entry ------------------------------------------------------------------
select ok((select count(*) from public.collector_ledger_entries where collector_id = pg_temp.id('collector') and not affects_balance and entry_type <> 'annulment') >= 3
      and (select count(*) from public.collector_ledger_entries where collector_id = pg_temp.id('collector') and not affects_balance and entry_type = 'annulment') = 2
      and (select count(*) from public.collector_ledger_entries where collector_id = pg_temp.id('collector') and status = 'annulled') = 1,
  'the dataset has memo entries, a memo annulment and an annulled entry');
select ok((select count(*) from public.collector_ledger_entries where collector_id = pg_temp.id('collector') and status = 'compensated' and not affects_balance) = 1
      and (select count(*) from public.collector_ledger_entries where collector_id = pg_temp.id('collector') and status = 'compensated' and affects_balance) >= 1,
  'a reference entry and a balance entry are compensated (they keep counting, offset by their compensations)');
select isnt((select sum(case when direction = 'collector_credit' then amount else -amount end) from public.collector_ledger_entries where collector_id = pg_temp.id('collector')),
  public.collector_ledger_balance(pg_temp.id('campaign'), pg_temp.id('collector')),
  'a naive sum of every entry is NOT the balance (so the readers have something to filter)');

-- 2. Every reader returns the same balance ----------------------------------------------------------------------
create temp table expected as
  select coalesce(sum(case when direction = 'collector_credit' then amount else -amount end), 0) as balance
  from public.collector_ledger_entries
  where collector_id = pg_temp.id('collector') and campaign_id = pg_temp.id('campaign') and status <> 'annulled' and affects_balance;
grant select on expected to authenticated;
select is(public.collector_ledger_balance(pg_temp.id('campaign'), pg_temp.id('collector')), (select balance from expected),
  'collector_ledger_balance = the oracle');
-- Both functions return the rows in ledger order, so the last one carries the final running balance.
select is((select (array_agg(running_balance))[count(*)] from public.collector_ledger_entries_with_balance(pg_temp.id('campaign'), pg_temp.id('collector'))),
  (select balance from expected), 'the last running_balance of collector_ledger_entries_with_balance = the oracle');
select is((select (array_agg(running_balance::numeric))[count(*)] from public.report_collector_ledger(pg_temp.id('campaign'), pg_temp.id('collector'))),
  (select balance from expected), 'the last running_balance of report_collector_ledger = the oracle');
select is((select balance::numeric from public.report_collector_accounts(pg_temp.id('campaign'), pg_temp.id('collector'))),
  (select balance from expected), 'report_collector_accounts.balance = the oracle');
select is((select credit_total::numeric - debit_total::numeric from public.report_collector_accounts(pg_temp.id('campaign'), pg_temp.id('collector'))),
  (select balance from expected), 'report_collector_accounts credit_total - debit_total = the oracle');
select is((select collector_credit_balance from public.settlement_totals(pg_temp.id('settlement'))),
  (select balance from expected) + (select commission_amount - commission_paid_amount from public.settlement_totals(pg_temp.id('settlement'))), 'settlement_totals includes confirmed payments');
select is((select collector_credit_balance from public.settlement_totals(pg_temp.id('settlement2'))),
  (select balance from expected) + (select commission_amount - commission_paid_amount from public.settlement_totals(pg_temp.id('settlement2'))),
  'settlement_totals of an open settlement = the oracle + generated - paid');
select ok((select commission_amount > 0 from public.settlement_totals(pg_temp.id('settlement2'))), 'the pending payment generates commission');
select throws_ok(format('select public.commission_settle(%L, %L, %s, ''too much'')', pg_temp.id('campaign'), pg_temp.id('collector'), (select balance from expected) + 0.01),
  '22023', 'amount cannot exceed current collector balance', 'commission_settle compares against the same balance');
select pg_temp.act(2);
set local role authenticated;
select is((select balance from public.portal_my_ledger_summary(pg_temp.id('campaign'))), (select balance from expected),
  'portal_my_ledger_summary.balance = the oracle');
select is((select running_balance from public.portal_my_ledger(pg_temp.id('campaign')) limit 1), (select balance from expected),
  'the newest portal_my_ledger running_balance = the oracle');
select is((select commission_generated + commission_adjusted - commission_settled + commission_annulments from public.portal_my_ledger_summary(pg_temp.id('campaign'))),
  (select balance from expected), 'the portal summary lines add up to the balance (no other bucket)');
reset role;
select pg_temp.act(1);

-- 3. The primitive ----------------------------------------------------------------------------------------------
select results_eq($$select public.ledger_signed_amount(s, d, 10::numeric, a) from (values
    ('recorded', 'collector_credit', true), ('recorded', 'collector_debit', true), ('compensated', 'collector_debit', true),
    ('annulled', 'collector_credit', true), ('recorded', 'collector_credit', false), ('recorded', 'collector_debit', false)) v(s, d, a)$$,
  $$values (10::numeric), (-10), (-10), (0), (0), (0)$$, 'credit adds, debit subtracts, annulled and reference entries add 0');

-- 4. The write helper -------------------------------------------------------------------------------------------
select has_function('public', 'ledger_insert_entry', 'the write helper exists');
select ok(not exists (select 1 from pg_proc p where p.proname = 'ledger_insert_entry' and p.proargnames::text ~ 'affects'),
  'the helper takes no affects_balance argument');
select ok(not (has_function_privilege('anon', 'public.ledger_insert_entry(uuid,uuid,text,text,numeric,uuid,uuid,uuid,uuid,text,uuid,timestamptz)', 'execute')
    or has_function_privilege('authenticated', 'public.ledger_insert_entry(uuid,uuid,text,text,numeric,uuid,uuid,uuid,uuid,text,uuid,timestamptz)', 'execute')
    or has_function_privilege('service_role', 'public.ledger_insert_entry(uuid,uuid,text,text,numeric,uuid,uuid,uuid,uuid,text,uuid,timestamptz)', 'execute')
    or has_function_privilege('authenticated', 'public.ledger_signed_amount(text,text,numeric,boolean)', 'execute')),
  'no API role can execute the helper or the primitive');
select is((select prosecdef and proconfig @> array['search_path=""'] from pg_proc where proname = 'ledger_insert_entry'), true,
  'the helper is SECURITY DEFINER with an empty search_path');
create function pg_temp.flag(t text, d text, orig uuid default null) returns boolean language plpgsql as $$
declare v_id uuid; v_flag boolean;
begin
  v_id := public.ledger_insert_entry(pg_temp.id('campaign'), pg_temp.id('collector'), t, d, 1,
    'b8300000-0000-0000-0000-000000000001', null, null, null, 'probe', orig);
  select affects_balance into v_flag from public.collector_ledger_entries where id = v_id;
  return v_flag;
end $$;
select is(pg_temp.flag('cash_settled', 'collector_credit'), false, 'a cash_settled entry is a reference entry');
select is(pg_temp.flag('transfer_received_by_firefighters', 'collector_credit'), false, 'a transfer_received entry is a reference entry');
select is(pg_temp.flag('commission_generated', 'collector_credit'), true, 'a commission entry affects the balance');
select is(pg_temp.flag('adjustment_in_favor_of_firefighters', 'collector_debit'), true, 'an adjustment affects the balance');
select is(pg_temp.flag('annulment', 'collector_debit'), true, 'an annulment without an original affects the balance');
select is(pg_temp.flag('annulment', 'collector_debit', (select id from public.collector_ledger_entries
    where collector_id = pg_temp.id('collector') and entry_type = 'transfer_received_by_firefighters' and status = 'recorded' order by created_at, id limit 1)), false,
  'an annulment of a reference entry inherits false from the original');
select is(pg_temp.flag('annulment', 'collector_debit', pg_temp.id('adj')), true,
  'an annulment of a balance entry inherits true from the original');
select throws_ok($$insert into public.collector_ledger_entries(campaign_id, collector_id, entry_type, direction, amount, affects_balance, created_by, original_entry_id)
  select campaign_id, collector_id, 'annulment', 'collector_debit', 1, true, created_by, id from public.collector_ledger_entries
  where collector_id = pg_temp.id('collector') and entry_type = 'transfer_received_by_firefighters' and status = 'recorded' order by created_at, id limit 1$$,
  '23514', null, 'a direct insert that passes the wrong flag for the original entry is rejected (guard trigger)');
select throws_ok($$insert into public.collector_ledger_entries(campaign_id, collector_id, entry_type, direction, amount, affects_balance, created_by)
  values (pg_temp.id('campaign'), pg_temp.id('collector'), 'cash_settled', 'collector_credit', 1, true, 'b8300000-0000-0000-0000-000000000001')$$,
  '23514', null, 'a direct insert that passes the wrong flag for the type is rejected (CHECK)');

-- 5. Guards over pg_proc ----------------------------------------------------------------------------------------
-- Only ledger_insert_entry inserts into the ledger.
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' and p.proname <> 'ledger_insert_entry'
             and p.prosrc ~* 'insert\s+into\s+(public\.)?collector_ledger_entries'), '',
  'no function other than ledger_insert_entry inserts into collector_ledger_entries');
-- Every function that reads the ledger sums the primitive, except this explicit list (they do not compute a balance).
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' and p.prosrc ~* 'collector_ledger_entries'
             and p.prosrc !~* 'ledger_signed_amount'
             and p.proname not in (
               'audit_log_resolve_campaign',                    -- finds the campaign of an audited entry
               'collector_ledger_annul_entry',                  -- annuls one entry
               'collector_ledger_entries_guard_insert',         -- trigger: validates a new entry and its original
               'collector_ledger_entries_guard_update',         -- trigger: history is immutable
               'collector_ledger_entries_mark_compensated',     -- trigger: marks the original compensated
               'collector_ledger_uncompensated',                -- what is left of one entry (SAN-108)
               'commission_ledger_check_references',            -- trigger helper: references of a new entry
               'commission_ledger_forbid_delete',               -- trigger: no deletes
               'ledger_compensation_target',                    -- the entry a compensation offsets
               'ledger_insert_entry',                           -- the write point
               'settlement_corrections_guard_insert'            -- trigger of settlement corrections
             )), '',
  'every function that reads the ledger uses ledger_signed_amount, or is in the explicit exceptions list');
-- Nobody writes the filter by hand any more: after removing the primitive's calls and the ordering key
-- (`case when affects_balance then 0 else 1 end`), a function may not use affects_balance as a condition
-- (not / and / or / where / when / if, `= x`, `is true`, `<> x`). Only the primitive and the insert guard do.
create function pg_temp.hand_written(src text) returns boolean language sql immutable as $$
  select regexp_replace(regexp_replace(src, 'ledger_signed_amount\s*\([^)]*\)', '', 'gi'),
           'case\s+when\s+(\w+\.)?affects_balance\s+then\s+0\s+else\s+1\s+end', '', 'gi')
    ~* '(\m(not|and|or|where|when|if|elsif)\s+(\w+\.)?\w*affects_balance\M)|(\maffects_balance\s*(=|<>|!=|is\M))|(=\s*(\w+\.)?affects_balance\M)'
$$;
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' and pg_temp.hand_written(p.prosrc)
             and p.proname not in ('ledger_signed_amount', 'collector_ledger_entries_guard_insert')), '',
  'no function uses affects_balance as a condition by hand (only the primitive and the insert guard)');
-- And no function that sums the primitive also filters by hand (no exceptions).
select is((select coalesce(string_agg(p.proname, ', ' order by p.proname), '') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.prokind = 'f' and p.prosrc ~* 'ledger_signed_amount'
             and p.proname <> 'ledger_signed_amount' and pg_temp.hand_written(p.prosrc)), '',
  'a function that uses the primitive never filters affects_balance by hand as well');
select hasnt_function('public', 'portal_ledger_affects_balance_expr', 'the portal pg_attribute shim is gone');
select is((select count(*)::int from pg_proc p where p.proname = 'portal_my_ledger_summary' and p.proargnames::text ~ 'other_movements'), 0,
  'the dead other_movements bucket is gone');

select * from finish();
rollback;
