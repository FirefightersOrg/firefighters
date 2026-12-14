-- SAN-218 (S1-17): legacy payments get a `legacy` movement; reconciliation blocks the cutover; the flag closes the
-- legacy settlement path and can be turned back on.
begin;
select plan(45);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2180000-0000-0000-0000-00000000000'||n)::uuid,'san218-'||n||'@example.com' from generate_series(1,3)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2180000-0000-0000-0000-00000000000'||n)::uuid,('a2180000-0000-0000-0000-00000000000'||n)::uuid,'SAN218 '||n,'san218-'||n||'@example.com','active' from generate_series(1,3)n;
insert into public.user_roles(user_id,role_id) select ('b2180000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'admin'),(2,'operator'),(3,'collector'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','closed','col','buyer','set','set-old','set-closed']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2180000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant select,insert on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
values(pg_temp.id('c'),'SAN218 open',150,2,75,'base_number',pg_temp.day()-100,pg_temp.day()+365),
      (pg_temp.id('closed'),'SAN218 closed',150,2,75,'base_number',pg_temp.day()-100,pg_temp.day()+365);
update public.campaigns set status='active' where id in (pg_temp.id('c'),pg_temp.id('closed'));
insert into public.collectors(id,display_name,user_profile_id) values(pg_temp.id('col'),'SAN218 collector','b2180000-0000-0000-0000-000000000003');
insert into public.buyers(id,type,first_name,phone,address) values(pg_temp.id('buyer'),'individual','SAN218 buyer','123','Private');
insert into public.settlements(id,campaign_id,collector_id,settlement_number,created_by) values
 (pg_temp.id('set-old'),pg_temp.id('c'),pg_temp.id('col'),1,'b2180000-0000-0000-0000-000000000001'),
 (pg_temp.id('set'),pg_temp.id('c'),pg_temp.id('col'),2,'b2180000-0000-0000-0000-000000000001'),
 (pg_temp.id('set-closed'),pg_temp.id('closed'),pg_temp.id('col'),1,'b2180000-0000-0000-0000-000000000001');
-- A sale of 150 in two installments (100 + 50) for campaign `camp`, keyed n.
create function pg_temp.sale(n int, camp text) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i1 uuid; i2 uuid;
begin
  insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id(camp),'simple','printed',1,150) returning id into b;
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id(camp),b,n,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('col') where id=b;
  update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=b;
  insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by)
  values(pg_temp.id(camp),b,pg_temp.id('buyer'),pg_temp.id('col'),'installments',150,pg_temp.day()-40,'b2180000-0000-0000-0000-000000000001') returning id into s;
  insert into public.payment_plans(sale_id,installment_count,total_amount) values(s,2,150) returning id into pp;
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,1,pg_temp.day()-29,100) returning id into i1;
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,2,pg_temp.day()-28,50) returning id into i2;
  insert into ids values('s'||n,s),('pp'||n,pp),('i'||n||'-1',i1),('i'||n||'-2',i2);
end $$;
-- A legacy payment as settlement_add_payment + settlement_close leave it: pending in a settlement, then final_status.
create function pg_temp.legacy(k text, n int, camp text, settlement text, method text, apps jsonb, final_status text) returns void language plpgsql as $$
declare p uuid; total numeric := (select sum((x->>'amount')::numeric) from jsonb_array_elements(apps) x);
begin
  insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by)
  values(pg_temp.id(camp),pg_temp.id('s'||n),pg_temp.id('col'),pg_temp.id('buyer'),pg_temp.id(settlement),total,method,pg_temp.day()-5,'pending_in_settlement','b2180000-0000-0000-0000-000000000001') returning id into p;
  insert into public.payment_installments(payment_id,installment_id,amount_applied)
    select p,pg_temp.id('i'||n||'-'||(x->>'n')),(x->>'amount')::numeric from jsonb_array_elements(apps) x;
  if final_status = 'annulled' then
    update public.payments set status='annulled',annulled_by='b2180000-0000-0000-0000-000000000001',annulled_at=now(),annulment_reason='SAN218' where id=p;
  elsif final_status <> 'pending_in_settlement' then update public.payments set status=final_status where id=p; end if;
  insert into ids values(k,p);
end $$;
create function pg_temp.mv(k text) returns uuid language sql stable as $$select received_movement_id from public.payments where id=pg_temp.id(k)$$;
grant execute on function pg_temp.mv(text) to authenticated;
select pg_temp.sale(n,'c') from generate_series(1,6)n;
select pg_temp.sale(7,'closed');
select pg_temp.legacy('p1',1,'c','set-old','cash','[{"n":1,"amount":100}]','pending_in_settlement');
select pg_temp.legacy('p2',2,'c','set-old','transfer','[{"n":1,"amount":100},{"n":2,"amount":50}]','pending_in_settlement');
-- closed the legacy way: settlement_close confirms them
select pg_temp.act(1); set local role authenticated;
select public.settlement_close(pg_temp.id('set-old'),'218-close-old');
reset role;
select pg_temp.legacy('p3',3,'c','set','cash','[{"n":1,"amount":100}]','pending_in_settlement');
select pg_temp.legacy('p4',4,'c','set','cash','[{"n":1,"amount":100}]','annulled');
select pg_temp.legacy('p7',7,'closed','set-closed','cash','[{"n":1,"amount":100}]','confirmed');
update public.campaigns set status='closing' where id=pg_temp.id('closed');
update public.campaigns set status='closed' where id=pg_temp.id('closed');
-- a collector draft from before S1-8
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,status,created_by,submitted_by_collector)
values(gen_random_uuid(),pg_temp.id('c'),pg_temp.id('s5'),pg_temp.id('col'),pg_temp.id('buyer'),100,'cash',pg_temp.day()-3,'draft','b2180000-0000-0000-0000-000000000003',true);
insert into ids select 'p5',id from public.payments where sale_id=pg_temp.id('s5');
insert into public.payment_installments(payment_id,installment_id,amount_applied) values(pg_temp.id('p5'),pg_temp.id('i5-1'),100);
-- a payment born from a movement (S1-6): already in the register
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values(gen_random_uuid(),'manual','218-m6','transfer',100,pg_temp.day()::timestamp,'date_only');
insert into ids select 'm6',id from public.received_movements where source_ref='218-m6';
select pg_temp.act(1); set local role authenticated;
select public.movement_allocate(pg_temp.id('m6'),pg_temp.id('s6'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i6-1'),'amount',100)),'218-alloc-m6');
select public.movement_confirm(pg_temp.id('m6'),'218-confirm-m6');
reset role;
insert into ids select 'p6',id from public.payments where received_movement_id=pg_temp.id('m6');

-- Grants
select ok(not has_function_privilege('authenticated','public.movement_backfill_payment(uuid,uuid)','execute')
  and not has_function_privilege('authenticated','public.movement_backfill_legacy_internal(uuid)','execute')
  and not has_function_privilege('authenticated','public.movement_legacy_reconcile_internal()','execute'),'the backfill and reconciliation internals have no API execute');
select ok(has_function_privilege('authenticated','public.movement_backfill_legacy(text)','execute')
  and has_function_privilege('authenticated','public.movement_legacy_reconcile()','execute')
  and has_function_privilege('authenticated','public.movement_legacy_cutover(boolean,text,text)','execute'),'the three RPCs are callable by authenticated');
select ok(not has_function_privilege('anon','public.movement_backfill_legacy(text)','execute')
  and not has_function_privilege('anon','public.movement_legacy_reconcile()','execute')
  and not has_function_privilege('anon','public.movement_legacy_cutover(boolean,text,text)','execute'),'never by anon');
select is((select legacy_payments_enabled from public.movement_settings),true,'the legacy path starts enabled');

-- Permissions
select pg_temp.act(2); set local role authenticated;
select throws_ok($$select public.movement_backfill_legacy('218-op')$$,'42501',null,'operator cannot backfill');
select throws_ok($$select * from public.movement_legacy_reconcile()$$,'42501',null,'operator cannot reconcile');
select throws_ok($$select public.movement_legacy_cutover(false,'x','218-op-cut')$$,'42501',null,'operator cannot cut over');

-- Reconciliation before the backfill
select pg_temp.act(1);
select results_eq($$select confirmed_payments,without_movement,pending_in_settlement,collector_drafts,ok from public.movement_legacy_reconcile() where campaign_id=pg_temp.id('c')$$,
  $$values (3::bigint,2::bigint,1::bigint,1::bigint,false)$$,'before: two legacy payments without movement, one pending, one draft');
select is((select count(*) from public.movement_legacy_reconcile() where campaign_id=pg_temp.id('closed')),0::bigint,'a closed campaign is not reconciled');
select throws_ok($$select public.movement_legacy_cutover(false,'Cutover','218-cut-early')$$,'55000','SAN-218: 1 campaign(s) do not reconcile; the cutover is blocked','the cutover is blocked');

-- Backfill
select is(public.movement_backfill_legacy('218-bf1'),2,'backfill creates one movement per legacy confirmed payment');
select is(public.movement_backfill_legacy('218-bf2'),0,'and running it again creates none');
reset role;
select is((select count(*) from public.audit_log where action='movement.legacy_backfill' and request_id in ('218-bf1','218-bf2')),2::bigint,'each run is audited');
select results_eq($$select source,source_ref,method,gross_amount,status,custody,verification,paid_at_precision,campaign_id from public.received_movements where id=pg_temp.mv('p1')$$,
  $$select 'legacy'::text,'legacy:'||pg_temp.id('p1'),'cash'::text,100.00::numeric(12,2),'confirmed'::text,'bomberos'::text,'unverified'::text,'date_only'::text,pg_temp.id('c')$$,
  'p1: a confirmed legacy movement in custody of Bomberos');
select is((select paid_at from public.received_movements where id=pg_temp.mv('p1')),(pg_temp.day()-5)::timestamp at time zone 'America/Argentina/Buenos_Aires','paid at the start of the payment day in Buenos Aires');
select results_eq($$select status,amount,payment_date,payment_method,paid_at from public.payments where id=pg_temp.id('p1')$$,
  $$select 'confirmed'::text,100.00::numeric(12,2),pg_temp.day()-5,'cash'::text,(pg_temp.day()-5)::timestamp at time zone 'America/Argentina/Buenos_Aires'$$,
  'the payment keeps its status, amount, date and method; paid_at is set');
select results_eq($$select a.installment_id,a.amount,a.status,a.method,a.payment_id from public.movement_allocations a where a.movement_id=pg_temp.mv('p2') order by a.amount desc$$,
  $$values (pg_temp.id('i2-1'),100.00::numeric(12,2),'applied'::text,'manual'::text,pg_temp.id('p2')),(pg_temp.id('i2-2'),50.00::numeric(12,2),'applied'::text,'manual'::text,pg_temp.id('p2'))$$,
  'p2: one applied allocation per installment it paid');
select is((select status from public.received_movements where id=pg_temp.mv('p2')),'confirmed','p2: the movement is confirmed');
select ok(pg_temp.mv('p3') is null and pg_temp.mv('p4') is null and pg_temp.mv('p5') is null,'pending, annulled and draft payments get no movement');
select ok(pg_temp.mv('p7') is null,'a payment of a closed campaign gets no movement');
select is(pg_temp.mv('p6'),pg_temp.id('m6'),'a payment born from a movement keeps it');
select is((select count(*) from public.received_movements where source='legacy' and campaign_id=pg_temp.id('c')),2::bigint,'exactly two legacy movements');
select is((select count(*) from public.payment_installments pi join public.payments p on p.id=pi.payment_id where p.id in (pg_temp.id('p1'),pg_temp.id('p2'))),3::bigint,'installments untouched');

-- Still blocked: a payment pending in a settlement and a collector draft
select pg_temp.act(1); set local role authenticated;
select results_eq($$select without_movement,mismatched,pending_in_settlement,collector_drafts,ok from public.movement_legacy_reconcile() where campaign_id=pg_temp.id('c')$$,
  $$values (0::bigint,0::bigint,1::bigint,1::bigint,false)$$,'after: still a pending payment and a draft');
select throws_ok($$select public.movement_legacy_cutover(false,'Cutover','218-cut-pending')$$,'55000',null,'still blocked');
-- the draft is rejected and the settlement closes (the legacy way): the payment is confirmed without a movement
reset role;
update public.payments set status='annulled',annulled_by='b2180000-0000-0000-0000-000000000001',annulled_at=now(),annulment_reason='SAN218 rejected' where id=pg_temp.id('p5');
update public.payments set status='confirmed' where id=pg_temp.id('p3');
select pg_temp.act(1); set local role authenticated;
select results_eq($$select without_movement,pending_in_settlement,collector_drafts,ok from public.movement_legacy_reconcile() where campaign_id=pg_temp.id('c')$$,
  $$values (1::bigint,0::bigint,0::bigint,false)$$,'the closed payment has no movement yet');
select is(public.movement_backfill_legacy('218-bf3'),1,'the next backfill run gives it one');
select results_eq($$select confirmed_payments,confirmed_amount,applied_amount,without_movement,mismatched,ok from public.movement_legacy_reconcile() where campaign_id=pg_temp.id('c')$$,
  $$values (4::bigint,450.00::numeric,450.00::numeric,0::bigint,0::bigint,true)$$,'reconciled: sums match, nothing pending');

-- A mismatch blocks: an applied allocation that does not add up to its payment
reset role;
create temp table saved as select id,status from public.movement_allocations where payment_id=pg_temp.id('p2') and amount=50;
update public.movement_allocations set status='released',released_by='b2180000-0000-0000-0000-000000000001',released_at=now(),release_reason='SAN218 test' where id=(select id from saved);
select pg_temp.act(1); set local role authenticated;
select results_eq($$select mismatched,ok from public.movement_legacy_reconcile() where campaign_id=pg_temp.id('c')$$,$$values (1::bigint,false)$$,'a payment whose allocations do not add up is a mismatch');
reset role;
-- undo inside the test: rebuild the allocation as applied (a new row)
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,payment_id)
select movement_id,kind,sale_id,installment_id,payment_plan_id,amount,'proposed','manual',payment_id from public.movement_allocations where id=(select id from saved);
update public.movement_allocations set status='applied' where payment_id=pg_temp.id('p2') and status='proposed';

-- Cutover
select pg_temp.act(1); set local role authenticated;
select throws_ok($$select public.movement_legacy_cutover(false,'  ','218-cut-blank')$$,'22023',null,'a reason is required');
select is(public.movement_legacy_cutover(false,'  Todo conciliado  ','218-cut'),'{"legacy_payments_enabled": false}'::jsonb,'the cutover passes once everything reconciles');
select is(public.movement_legacy_cutover(false,'otra vez','218-cut'),'{"legacy_payments_enabled": false}'::jsonb,'a retried request is answered from its audit');
select throws_ok($$select public.movement_legacy_cutover(false,'otra vez','218-cut-2')$$,'55000',null,'turning it off twice is refused');
reset role;
select results_eq($$select legacy_payments_enabled,legacy_cutover_at is not null,legacy_cutover_by from public.movement_settings$$,
  $$values (false,true,'b2180000-0000-0000-0000-000000000001'::uuid)$$,'the flag is off with who and when');
select results_eq($$select reason,old_value,new_value from public.audit_log where action='movement.legacy_cutover' and request_id='218-cut'$$,
  $$values ('Todo conciliado','{"legacy_payments_enabled": true}'::jsonb,'{"legacy_payments_enabled": false}'::jsonb)$$,'the cutover is audited once, with the trimmed reason');

-- The legacy path is closed
select pg_temp.act(1); set local role authenticated;
select throws_ok($$select public.settlement_add_payment(pg_temp.id('set'),pg_temp.id('s4'),100,'cash',jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i4-1'),'amount_applied',100)),pg_temp.day(),'218-add-off')$$,
  '55000','legacy payments are disabled: register the money as a received movement','settlement_add_payment refuses after the cutover');
select pg_temp.act(3);
select throws_ok($$select public.settlement_add_payment(pg_temp.id('set'),pg_temp.id('s4'),100,'cash','[]'::jsonb,pg_temp.day(),'218-add-perm')$$,
  '42501',null,'the permission check still comes first');

-- Rollback: turning it back on is always allowed, even with unreconciled data
reset role;
select pg_temp.legacy('p8',4,'c','set','cash','[{"n":2,"amount":50}]','confirmed');
select pg_temp.act(1); set local role authenticated;
select is(public.movement_legacy_cutover(true,'Volver atrás','218-back'),'{"legacy_payments_enabled": true}'::jsonb,'rollback is allowed');
reset role;
select results_eq($$select legacy_payments_enabled,legacy_cutover_at,legacy_cutover_by from public.movement_settings$$,$$values (true,null::timestamptz,null::uuid)$$,'the flag is back on');
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.settlement_add_payment(pg_temp.id('set'),pg_temp.id('s4'),100,'cash',jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i4-1'),'amount_applied',100)),pg_temp.day(),'218-add-on')$$,
  'and settlement_add_payment works again');

-- A backfilled payment goes through the corrections flow like any movement payment
select lives_ok($$select public.payment_annul(pg_temp.id('p1'),'SAN218 annul','218-annul-p1')$$,'a backfilled payment can be annulled');
reset role;
select is((select status from public.payments where id=pg_temp.id('p1')),'annulled','the payment is annulled');
select is((select count(*) from public.movement_allocations where payment_id=pg_temp.id('p1') and status='applied'),0::bigint,'and its allocation is no longer applied');

-- The migration's own run: the internal function on data present at deploy
select is(public.movement_backfill_legacy_internal(null),1,'the deploy-time run backfills what is left (p8)');
select is((select created_by from public.received_movements where id=pg_temp.mv('p8')),null,'with no actor');

select * from finish();
rollback;
