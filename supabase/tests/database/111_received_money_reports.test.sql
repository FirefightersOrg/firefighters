begin;
select plan(88);
-- SAN-216 (S1-15, part 2): received-money reports. Users: 1 operator (movement.view only), 2 treasurer (both),
-- 3 collector (neither), 4 read-only (report.view_financial only), 5 admin (both).
insert into auth.users(id,email) select ('a2160000-0000-0000-0000-00000000000'||n)::uuid,'san216-'||n||'@example.com' from generate_series(1,5)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2160000-0000-0000-0000-00000000000'||n)::uuid,('a2160000-0000-0000-0000-00000000000'||n)::uuid,'SAN216 '||n,'san216-'||n||'@example.com','active' from generate_series(1,5)n;
insert into public.user_roles(user_id,role_id) select ('b2160000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'operator'),(2,'treasurer'),(3,'collector'),(4,'read-only'),(5,'admin'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','other','ca','cb','buyer','b1','b2','s1','s2','p1','p2','i1','i2','i3','m-un','m-id','m-old','m-other','m-c1','m-c2','m-cash1','m-cash2','m-cashb','set1','set2']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns text language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2160000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant select,insert on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
select pg_temp.id(k),'SAN216 '||k,100,2,50,'base_number',now()-interval '100 days',now()+interval '1 year' from unnest(array['c','other'])k;
update public.campaigns set status='active' where id in (pg_temp.id('c'),pg_temp.id('other'));
insert into public.commission_rules(campaign_id,rule_type,percentage,valid_from)
values(pg_temp.id('c'),'installment_first',10,pg_temp.day()-60),(pg_temp.id('c'),'installment_last',20,pg_temp.day()-60);
insert into public.collectors(id,display_name) values(pg_temp.id('ca'),'Ana Cobradora'),(pg_temp.id('cb'),'Beto Cobrador');
insert into public.buyers(id,type,first_name,last_name,phone) values(pg_temp.id('buyer'),'individual','Rosa','Paz','123');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status)
select pg_temp.id(k),pg_temp.id('c'),'simple','printed',1,100,'available' from unnest(array['b1','b2'])k;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b1'),77,'base'),(pg_temp.id('c'),pg_temp.id('b2'),88,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by)
select pg_temp.id(s),pg_temp.id('c'),pg_temp.id(b),pg_temp.id('buyer'),pg_temp.id('ca'),'installments',100,'b2160000-0000-0000-0000-000000000001' from (values('s1','b1'),('s2','b2'))v(s,b);
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('p1'),pg_temp.id('s1'),2,100),(pg_temp.id('p2'),pg_temp.id('s2'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount)
values(pg_temp.id('i1'),pg_temp.id('p1'),1,pg_temp.day()-20,50),(pg_temp.id('i2'),pg_temp.id('p1'),2,pg_temp.day()-10,50),(pg_temp.id('i3'),pg_temp.id('p2'),1,pg_temp.day()+30,100);

-- Inbox movements: one without campaign (9 days), one in c with a proposal (1 day), one in c (40 days), one in another campaign.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values(pg_temp.id('m-un'),'manual','216-un','transfer',80,now()-interval '9 days','instant'),
      (pg_temp.id('m-id'),'manual','216-id','transfer',30,now()-interval '1 day','instant'),
      (pg_temp.id('m-old'),'manual','216-old','transfer',25,now()-interval '40 days','instant'),
      (pg_temp.id('m-other'),'manual','216-other','transfer',40,now()-interval '3 days','instant');
update public.received_movements set campaign_id=pg_temp.id('c') where id in (pg_temp.id('m-id'),pg_temp.id('m-old'));
update public.received_movements set campaign_id=pg_temp.id('other') where id=pg_temp.id('m-other');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m-id'),'installment',pg_temp.id('s2'),pg_temp.id('i3'),pg_temp.id('p2'),10,'proposed','manual');

-- Two transfers confirmed into payments (50 each, paid 5 and 8 days ago); the first is rendered, the second stays unsettled.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,collector_id)
values(pg_temp.id('m-c1'),'manual','216-c1','transfer',50,now()-interval '5 days','instant',pg_temp.id('ca')),
      (pg_temp.id('m-c2'),'manual','216-c2','transfer',50,now()-interval '8 days','instant',pg_temp.id('ca'));
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m-c1'),'installment',pg_temp.id('s1'),pg_temp.id('i1'),pg_temp.id('p1'),50,'proposed','manual'),
      (pg_temp.id('m-c2'),'installment',pg_temp.id('s1'),pg_temp.id('i2'),pg_temp.id('p1'),50,'proposed','manual');
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.movement_confirm(pg_temp.id('m-c1'),'216-c1')$$,'confirm first transfer');
select lives_ok($$select public.movement_confirm(pg_temp.id('m-c2'),'216-c2')$$,'confirm second transfer');
reset role;
insert into ids(k,id) select 'pay1',id from public.payments where received_movement_id=pg_temp.id('m-c1');
insert into ids(k,id) select 'pay2',id from public.payments where received_movement_id=pg_temp.id('m-c2');
-- Render the first payment: open a settlement, attach it, close it.
set local role authenticated;
insert into ids(k,id) values('settlement',public.settlement_open(pg_temp.id('c'),pg_temp.id('ca'),null,'216-open'));
select lives_ok($$select public.settlement_attach_confirmed_payments(pg_temp.id('settlement'),array[pg_temp.id('pay1')],'216-attach')$$,'attach the first payment');
select pg_temp.act(2);
select lives_ok($$select public.settlement_close(pg_temp.id('settlement'),'216-close')$$,'close the settlement (renders the payment)');
reset role;
-- Cash held by a collector: 3 days (not overdue), 45 days (overdue), and one of another collector.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,collector_id,custody,registered_at)
values(pg_temp.id('m-cash1'),'collector_cash','216-cash1','cash',40,now()-interval '4 days','instant',pg_temp.id('ca'),'collector',now()-interval '3 days'),
      (pg_temp.id('m-cash2'),'collector_cash','216-cash2','cash',30,now()-interval '46 days','instant',pg_temp.id('ca'),'collector',now()-interval '45 days'),
      (pg_temp.id('m-cashb'),'collector_cash','216-cashb','cash',20,now()-interval '3 days','instant',pg_temp.id('cb'),'collector',now()-interval '2 days');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m-cash1'),'installment',pg_temp.id('s2'),pg_temp.id('i3'),pg_temp.id('p2'),40,'proposed','manual'),
      (pg_temp.id('m-cash2'),'installment',pg_temp.id('s2'),pg_temp.id('i3'),pg_temp.id('p2'),30,'proposed','manual'),
      (pg_temp.id('m-cashb'),'installment',pg_temp.id('s2'),pg_temp.id('i3'),pg_temp.id('p2'),20,'proposed','manual');


-- Legacy payments (SAN-218), built as the legacy path leaves them: a collector with no cash movements, one sale of 100.
-- L1 (60) is pending in a settlement that is closed (so it is confirmed and rendered); L2 (40) is confirmed in an open
-- settlement. Both then get their `legacy` movement from movement_backfill_legacy().
insert into ids(k) select unnest(array['cc','b3','s3','p3','i4','lset1','lset2','l1','l2']);
insert into public.collectors(id,display_name) values(pg_temp.id('cc'),'Carla Legacy');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status)
values(pg_temp.id('b3'),pg_temp.id('c'),'simple','printed',1,100,'available');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b3'),99,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by)
values(pg_temp.id('s3'),pg_temp.id('c'),pg_temp.id('b3'),pg_temp.id('buyer'),pg_temp.id('cc'),'installments',100,'b2160000-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('p3'),pg_temp.id('s3'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('i4'),pg_temp.id('p3'),1,pg_temp.day()-5,100);
insert into public.settlements(id,campaign_id,collector_id,settlement_number,created_by) values
 (pg_temp.id('lset1'),pg_temp.id('c'),pg_temp.id('cc'),101,'b2160000-0000-0000-0000-000000000001'),
 (pg_temp.id('lset2'),pg_temp.id('c'),pg_temp.id('cc'),102,'b2160000-0000-0000-0000-000000000001');
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by)
values(pg_temp.id('l1'),pg_temp.id('c'),pg_temp.id('s3'),pg_temp.id('cc'),pg_temp.id('buyer'),pg_temp.id('lset1'),60,'cash',pg_temp.day()-5,'pending_in_settlement','b2160000-0000-0000-0000-000000000001'),
      (pg_temp.id('l2'),pg_temp.id('c'),pg_temp.id('s3'),pg_temp.id('cc'),pg_temp.id('buyer'),pg_temp.id('lset2'),40,'cash',pg_temp.day()-2,'pending_in_settlement','b2160000-0000-0000-0000-000000000001');
insert into public.payment_installments(payment_id,installment_id,amount_applied) values(pg_temp.id('l1'),pg_temp.id('i4'),60),(pg_temp.id('l2'),pg_temp.id('i4'),40);
select pg_temp.act(2); set local role authenticated;
select lives_ok($$select public.settlement_close(pg_temp.id('lset1'),'216-legacy-close')$$,'legacy settlement closed the legacy way (confirms and renders L1)');
reset role;
update public.payments set status='confirmed' where id=pg_temp.id('l2');
select pg_temp.act(5); set local role authenticated;
select is((select count(*)::int from public.payments where id in (pg_temp.id('l1'),pg_temp.id('l2')) and status='confirmed' and received_movement_id is null),2,'both legacy payments are confirmed without a movement');
select lives_ok($$select public.movement_backfill_legacy('216-backfill')$$,'backfill creates the legacy movements');
reset role;
select is((select count(*)::int from public.received_movements m join public.payments p on p.received_movement_id=m.id where m.source='legacy' and p.id in (pg_temp.id('l1'),pg_temp.id('l2'))),2,'one legacy movement per legacy payment');

-- Permissions: none, only movement.view, only report.view_financial, both.
create temp table readers(sig text);
insert into readers values('report_movement_inbox_aging(pg_temp.id(''c''))'),('report_cash_in_custody(pg_temp.id(''c''))'),
  ('report_settlement_delay(pg_temp.id(''c''))'),('report_confirmed_unsettled(pg_temp.id(''c''))'),('report_movement_reconciliation(pg_temp.id(''c''))');
grant select on readers to authenticated;
select pg_temp.act(3); set local role authenticated;
select throws_ok(format('select * from public.%s',sig),'42501',null,'no permission: '||sig) from readers;
select pg_temp.act(1);
select throws_ok(format('select * from public.%s',sig),'42501',null,'only movement.view: '||sig) from readers;
select pg_temp.act(4);
select throws_ok(format('select * from public.%s',sig),'42501',null,'only report.view_financial: '||sig) from readers;
select pg_temp.act(2);
select lives_ok(format('select * from public.%s',sig),'treasurer reads: '||sig) from readers;
select pg_temp.act(5);
select lives_ok(format('select * from public.%s',sig),'admin reads: '||sig) from readers;
select throws_ok($$select * from public.report_movement_inbox_aging(gen_random_uuid())$$,'P0002',null,'unknown campaign: aging');
select throws_ok($$select * from public.report_cash_in_custody(gen_random_uuid())$$,'P0002',null,'unknown campaign: custody');
select throws_ok($$select * from public.report_settlement_delay(gen_random_uuid())$$,'P0002',null,'unknown campaign: delay');
select throws_ok($$select * from public.report_confirmed_unsettled(gen_random_uuid())$$,'P0002',null,'unknown campaign: unsettled');
select throws_ok($$select * from public.report_movement_reconciliation(gen_random_uuid())$$,'P0002',null,'unknown campaign: reconciliation');
select throws_ok($$select * from public.report_movement_reconciliation(pg_temp.id('c'),0)$$,'22023',null,'invalid reconciliation limit');

-- A. Inbox ageing: null-campaign movement included, other campaign excluded, remainders as in the inbox.
select is((select movement_count from public.report_movement_inbox_aging(pg_temp.id('c')) where age_bucket='8_15' and status='unidentified'),1::bigint,'8-15 days: the movement without campaign');
select is((select remainder_total from public.report_movement_inbox_aging(pg_temp.id('c')) where age_bucket='8_15'),'80.00','8-15 days remainder');
select is((select without_campaign_count from public.report_movement_inbox_aging(pg_temp.id('c')) where age_bucket='8_15'),1::bigint,'flags the movement without campaign');
select is((select remainder_total from public.report_movement_inbox_aging(pg_temp.id('c')) where age_bucket='0_1' and status='identified'),'20.00','0-1 days identified: remainder deducts the proposal');
select is((select movement_count from public.report_movement_inbox_aging(pg_temp.id('c')) where age_bucket='over_30' and status='unidentified'),1::bigint,'over 30 days');
select is((select sum(movement_count) from public.report_movement_inbox_aging(pg_temp.id('c')))::int,
  (select count(*)::int from public.movement_inbox(pg_temp.id('c'))),'ageing counts the same movements as the inbox');
select is((select sum(remainder_total::numeric) from public.report_movement_inbox_aging(pg_temp.id('c'))),
  (select sum(remainder) from public.movement_inbox(pg_temp.id('c'))),'ageing remainder equals the inbox remainder');
select is((select sum(movement_count) from public.report_movement_inbox_aging(pg_temp.id('other')))::int,(select count(*)::int from public.movement_inbox(pg_temp.id('other'))),'other campaign: its own movement plus the unassigned one');

-- B. Cash in custody.
select is((select movement_count from public.report_cash_in_custody(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),2::bigint,'custody count of the collector');
select is((select total_amount from public.report_cash_in_custody(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),'70.00','custody total');
select is((select oldest_days_held from public.report_cash_in_custody(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),45,'oldest days held');
select is((select overdue_count from public.report_cash_in_custody(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),1::bigint,'overdue follows the settings threshold');
select is((select overdue_count from public.report_cash_in_custody(pg_temp.id('c')) where collector_id=pg_temp.id('cb')),0::bigint,'other collector not overdue');
select is((select collector_name from public.report_cash_in_custody(pg_temp.id('c')) order by collector_name limit 1),'Ana Cobradora','collector names, ordered');

-- C. Settlement delay: paid 5 days ago, rendered today.
select is((select payment_count from public.report_settlement_delay(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),1::bigint,'only the rendered payment of the collector');
select is((select average_days from public.report_settlement_delay(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),5.0::numeric,'average delay in Buenos Aires days');
select is((select max_days from public.report_settlement_delay(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),5,'max delay');
select is((select total_amount from public.report_settlement_delay(pg_temp.id('c')) where collector_id=pg_temp.id('ca')),'50.00','delay amount');

-- Legacy payments stay in the delay report: they are real rendered settlements and paid_at is the declared payment_date.
select is((select payment_count from public.report_settlement_delay(pg_temp.id('c')) where collector_id=pg_temp.id('cc')),1::bigint,'the rendered legacy payment counts in the delay');
select is((select max_days from public.report_settlement_delay(pg_temp.id('c')) where collector_id=pg_temp.id('cc')),5,'legacy delay from the declared payment date');
select is((select total_amount from public.report_settlement_delay(pg_temp.id('c')) where collector_id=pg_temp.id('cc')),'60.00','the unrendered legacy payment does not count');
-- Legacy movements are not in the inbox ageing nor in the cash in custody.
select is((select sum(movement_count) from public.report_movement_inbox_aging(pg_temp.id('c')))::int,6,'ageing: only the 6 pending movements, no legacy one');
select is((select count(*)::int from public.report_cash_in_custody(pg_temp.id('c')) where collector_id=pg_temp.id('cc')),0,'custody: legacy movements are held by Bomberos');

-- D. Confirmed and unsettled: the second payment (paid 8 days ago, confirmed today). Estimate equals the settlement's.
select is((select payment_count from public.report_confirmed_unsettled(pg_temp.id('c'))),1::bigint,'one unsettled payment');
select is((select total_amount from public.report_confirmed_unsettled(pg_temp.id('c'))),'50.00','unsettled amount');
select is((select oldest_age_days from public.report_confirmed_unsettled(pg_temp.id('c'))),0,'age counts from confirmed_at');
select is((select estimated_commission from public.report_confirmed_unsettled(pg_temp.id('c'))),'10.00','estimated commission: last installment at 20 percent');
insert into ids(k,id) values('settlement2',public.settlement_open(pg_temp.id('c'),pg_temp.id('ca'),null,'216-open2'));
select is((select estimated_commission from public.report_confirmed_unsettled(pg_temp.id('c'))),
  (select sum(estimated_commission)::numeric(14,2)::text from public.settlement_attachable_payments(pg_temp.id('settlement2'))),'estimate equals what settlement_attachable_payments computes');
select is((select count(*)::int from public.settlement_attachable_payments(pg_temp.id('settlement2')) where payment_id=pg_temp.id('pay2')),1,'the unsettled payment is the attachable one');

select is((select count(*)::int from public.report_confirmed_unsettled(pg_temp.id('c')) where collector_id=pg_temp.id('cc')),0,'unsettled: legacy payments are in a settlement');

-- E. Reconciliation: consistent movements produce no rows, only the total.
select is((select count(*)::int from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='movement'),0,'no differences yet');
select is((select movement_count from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='total'),9::bigint,'total counts every movement of the campaign, legacy ones included');
select is((select applied_installments from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='total'),'200.00','total applied installments (legacy ones included)');
select is((select gross_amount from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='total'),'345.00','total gross');
-- Break one movement behind the triggers: applied allocation 40 against a 50 payment.
reset role;
set local session_replication_role = replica;
update public.movement_allocations set amount=40 where movement_id=pg_temp.id('m-c2') and status='applied';
set local session_replication_role = origin;
select pg_temp.act(2); set local role authenticated;
select is((select count(*)::int from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='movement'),1,'one movement with a difference');
select is((select movement_id from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='movement'),pg_temp.id('m-c2'),'the broken movement');
select is((select payment_difference from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='movement'),'10.00','live payments minus applied allocations');
select is((select allocation_difference from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='movement'),'10.00','unexplained remainder on a confirmed movement');
select is((select bond_numbers from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='movement'),array[77],'bond numbers, not payer data');
select is((select payment_difference from public.report_movement_reconciliation(pg_temp.id('c')) where row_kind='total'),'10.00','total payment difference');

-- Grants, and no payer data in any return type.
reset role;
select ok(has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE') and not has_function_privilege('service_role',f,'EXECUTE'),'RPC grant: '||f)
from unnest(array['public.report_movement_inbox_aging(uuid)','public.report_cash_in_custody(uuid)','public.report_settlement_delay(uuid)',
  'public.report_confirmed_unsettled(uuid)','public.report_movement_reconciliation(uuid,integer)']) f;
select ok(not has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE') and not has_function_privilege('service_role',f,'EXECUTE'),'internal helper revoked: '||f)
from unnest(array['public.payment_estimated_commission(uuid)','public.report_require_movements(uuid)']) f;
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname in ('report_movement_inbox_aging','report_cash_in_custody','report_settlement_delay','report_confirmed_unsettled','report_movement_reconciliation')
    and exists (select 1 from unnest(p.proargnames) a where a ~* 'payer|concept|payload|collector_note|holder|tax_id|cbu|alias')),0,'no payer column in any report return type');
select is((select count(*)::int from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname like 'report\_%' and p.proname in ('report_movement_inbox_aging','report_cash_in_custody','report_settlement_delay','report_confirmed_unsettled','report_movement_reconciliation')
    and (not p.prosecdef or p.provolatile<>'s' or p.proconfig is distinct from array['search_path=""'])),0,'stable security definer with an empty search_path');
select * from finish();
rollback;
