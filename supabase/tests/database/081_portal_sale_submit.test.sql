-- SAN-177: own pending sales, reservation, confirmation/rejection and draft payment attachment.
begin;
select plan(98);
insert into auth.users(id,email) select ('a6810000-0000-0000-0000-00000000000'||n)::uuid,'san177-'||n||'@example.com' from generate_series(1,6)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
 select ('b6810000-0000-0000-0000-00000000000'||n)::uuid,('a6810000-0000-0000-0000-00000000000'||n)::uuid,'SAN177 '||n,'san177-'||n||'@example.com','active' from generate_series(1,6)n;
insert into public.user_roles(user_id,role_id) select ('b6810000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
 from (values(1,'collector'),(2,'collector'),(3,'operator'),(4,'treasurer'),(5,'read-only'),(6,'admin'))v(n,name) join public.roles r on r.name=v.name;
create function pg_temp.act(n int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a6810000-0000-0000-0000-00000000000%s","role":"authenticated"}',n),true)$$;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['camp','ca','cb','b1','b2','b3','b4','bb','undelivered','buyer','draw']);
create function pg_temp.id(k text) returns uuid language sql stable as $$select id from ids where ids.k=$1$$;
create function pg_temp.today() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
grant execute on function pg_temp.act(int),pg_temp.id(text),pg_temp.today() to authenticated,anon;
grant select,insert on ids to authenticated,anon;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
 values(pg_temp.id('camp'),'SAN177',200,2,100,'base_number');
update public.campaigns set status='active',starts_at=(pg_temp.today()-100)::timestamp at time zone 'America/Argentina/Buenos_Aires',ends_at=pg_temp.today()+300 where id=pg_temp.id('camp');
insert into public.collectors(id,display_name,user_profile_id) values
 (pg_temp.id('ca'),'SAN177 A','b6810000-0000-0000-0000-000000000001'),(pg_temp.id('cb'),'SAN177 B','b6810000-0000-0000-0000-000000000002');
insert into public.buyers(id,type,first_name,phone,document_number) values(pg_temp.id('buyer'),'individual','Foreign buyer','1234','30000111');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status)
 select id,pg_temp.id('camp'),'simple','printed',1,200,'available' from ids where k in ('b1','b2','b3','b4','bb','undelivered');
insert into public.bond_numbers(campaign_id,bond_id,number_kind,number_value)
 select pg_temp.id('camp'),id,'base',100+row_number() over(order by k) from ids where k in ('b1','b2','b3','b4','bb','undelivered');
select pg_temp.act(6);
set local role authenticated;
select public.bond_deliver(pg_temp.id('camp'),pg_temp.id('ca'),array[pg_temp.id('b1'),pg_temp.id('b2'),pg_temp.id('b3'),pg_temp.id('b4')]);
select public.bond_deliver(pg_temp.id('camp'),pg_temp.id('cb'),array[pg_temp.id('bb')]);
-- Every public RPC is authenticated only, and every internal helper stays private.
reset role;
select is((select count(*)::int from pg_proc where pronamespace='public'::regnamespace and proname in
 ('portal_sale_submit','portal_buyer_duplicate_warning','portal_sale_buyer_choices','sale_confirm_collector_submission','sale_reject_collector_submission','campaign_pending_sale_count','portal_sale_review')
 and prosecdef and proconfig @> array['search_path=""']),7,'RPCs are definer with empty path');
select is((select count(*)::int from pg_proc p where pronamespace='public'::regnamespace and proname in
 ('portal_sale_submit','portal_buyer_duplicate_warning','portal_sale_buyer_choices','sale_confirm_collector_submission','sale_reject_collector_submission','campaign_pending_sale_count','portal_sale_review')
 and has_function_privilege('authenticated',p.oid,'execute') and not has_function_privilege('anon',p.oid,'execute') and not has_function_privilege('service_role',p.oid,'execute')),7,'explicit authenticated-only grants');
select is((select count(*)::int from pg_proc p where pronamespace='public'::regnamespace and proname in
 ('sale_register_internal','portal_payment_submit_internal','sale_review_internal','portal_bond_reservation_guard','buyer_collector_origin_guard','portal_own_installments')
 and (has_function_privilege('authenticated',p.oid,'execute') or has_function_privilege('anon',p.oid,'execute') or has_function_privilege('service_role',p.oid,'execute'))),0,'internal functions have no API execute');
select pg_temp.act(1);
set local role authenticated;
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('bb'),null,'full_payment',p_request_id=>'081-foreign',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'P0002',null,'cannot sell B bond');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('undelivered'),null,'full_payment',p_request_id=>'081-undelivered',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'P0002',null,'cannot sell undelivered bond');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),pg_temp.id('buyer'),'full_payment',p_request_id=>'081-foreign-buyer')$$,'P0002',null,'cannot choose foreign buyer');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'full_payment',p_sale_date=>pg_temp.today()+1,p_request_id=>'081-future',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'22023',null,'future date denied by shared staff logic');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'full_payment',p_sale_date=>pg_temp.today()-101,p_request_id=>'081-before-start',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'22023',null,'before campaign start denied');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'full_payment',p_first_due_date=>pg_temp.today()-1,p_request_id=>'081-before-sale',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'22023',null,'due before sale denied');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'full_payment',p_first_due_date=>pg_temp.today()+366,p_request_id=>'081-late',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'22023',null,'due after one year denied');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'full_payment',p_request_id=>'081-no-phone',p_new_buyer=>'{"first_name":"A"}')$$,'22023',null,'new buyer requires phone');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'full_payment',p_request_id=>'081-no-name',p_new_buyer=>'{"phone":"1"}')$$,'22023',null,'new buyer requires name');
select ok(public.portal_buyer_duplicate_warning('12 34',''),'phone duplicate warns without exposing buyer');
select ok(public.portal_buyer_duplicate_warning('9999','30.000.111'),'document duplicate warns');
select ok(public.portal_buyer_duplicate_warning('9999','30 000 111'),'document warning compares the normalised stored document');
select ok(not public.portal_buyer_duplicate_warning('9999','30 000 112'),'a different document does not warn');
select ok(not public.portal_buyer_duplicate_warning('9999',' . '),'a document without letters or digits does not warn');
select ok(not public.portal_buyer_duplicate_warning('98765','unique'),'distinct buyer has no warning');
insert into ids(k,id) values('s1',public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'installments',pg_temp.today()+365,pg_temp.today(),'081-submit','{"first_name":"New buyer","last_name":"Prueba","phone":"1234","address":"Home","document":"d.u p-1"}',true,'cash'));
select ok(public.portal_buyer_duplicate_warning('0000','DUP-1'),'a collector''s new buyer is stored normalised (DUP1)');
select is(public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'installments',p_request_id=>'081-submit'),pg_temp.id('s1'),'double click is idempotent even with new buyer');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b1'),null,'full_payment',p_request_id=>'081-double',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'55000',null,'second request cannot sell reserved bond');
select is((select sale_status from public.portal_my_sale(pg_temp.id('s1'))),'pending','own pending sale visible');
select is((select balance from public.portal_my_sale(pg_temp.id('s1'))),0::numeric,'pending schedule not financial debt');
select is((select count(*)::int from public.portal_my_campaign_due_installments(pg_temp.id('camp'))),0,'pending excluded from portal due');
select is((select count(*)::int from public.portal_sale_buyer_choices()),1,'new own buyer selectable despite duplicate');
select throws_ok($$select public.campaign_pending_sale_count(pg_temp.id('camp'))$$,'42501',null,'collector cannot read campaign-wide pending count');
select is((select count(*)::int from public.portal_my_campaign_buyers(pg_temp.id('camp'))),0,'pending not counted as confirmed buyer sales');
select throws_ok($$select public.sale_confirm_collector_submission(pg_temp.id('s1'),'081-deny-collector-confirm')$$,'42501',null,'collector cannot confirm');
select throws_ok($$select public.sale_reject_collector_submission(pg_temp.id('s1'),'No','081-deny-collector-reject')$$,'42501',null,'collector cannot reject');
select throws_ok($$update public.sales set status='active' where id=pg_temp.id('s1')$$,'42501',null,'direct sale writes blocked');
select throws_ok($$insert into public.buyers(type,first_name) values('individual','Escape')$$,'42501',null,'direct buyer writes blocked');
-- Reading own sales (sale.view_own) is not enough to submit one: sale.create_own is its own grant.
reset role;
create temp table _san177_rp as select rp.* from public.role_permissions rp join public.roles r on r.id=rp.role_id
  join public.permissions p on p.id=rp.permission_id where r.name='collector' and p.code='sale.create_own';
delete from public.role_permissions where (role_id,permission_id) in (select role_id,permission_id from _san177_rp);
set local role authenticated;
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b2'),null,'full_payment',p_request_id=>'081-no-create-own',p_new_buyer=>'{"first_name":"A","last_name":"Prueba","phone":"1"}')$$,'42501',null,'sale.view_own alone cannot submit a sale');
select throws_ok($$select public.portal_buyer_duplicate_warning('1234','')$$,'42501',null,'sale.view_own alone cannot probe duplicates');
reset role;
insert into public.role_permissions select * from _san177_rp;
set local role authenticated;
select pg_temp.act(2);
select is((select count(*)::int from public.portal_my_sale(pg_temp.id('s1'))),0,'B cannot read A pending sale');
select is((select count(*)::int from public.portal_sale_review(pg_temp.id('s1'))),0,'B cannot read review reason');
select is((select count(*)::int from public.sales where id=pg_temp.id('s1')),0,'RLS hides A pending sale');
select is((select count(*)::int from public.portal_sale_buyer_choices()),0,'B cannot see new buyer of A');
reset role;
select is((select count(*)::int from public.audit_log where request_id in ('081-foreign','081-undelivered','081-foreign-buyer','081-future','081-before-start','081-before-sale','081-late','081-no-name','081-no-phone','081-double','081-deny-collector-confirm','081-deny-collector-reject')),0,'all denied requests write no audit');
select is((select count(*)::int from public.buyers where created_by_collector=pg_temp.id('ca')),1,'failed submissions did not leave buyers');
select is((select count(*)::int from public.sales where bond_id=pg_temp.id('b1')),1,'denials did not alter reservation');
select is((select commercial_status from public.bonds where id=pg_temp.id('b1')),'delivered_to_collector','pending is not commercially sold');
select is((select count(*)::int from public.collector_ledger_entries where campaign_id=pg_temp.id('camp')),0,'no ledger on submission');
select is((select m.status from public.received_movements m join public.movement_allocations a on a.movement_id=m.id where a.sale_id=pg_temp.id('s1')),'identified','initial collection is a cash movement');
select is((select new_value->>'payment_date' from public.audit_log where request_id='081-submit' and action='payment.collector_submit'),pg_temp.today()::text,'audit includes payment date');
select is((select count(*)::int from public.audit_log where request_id='081-submit' and action='buyer.collector_create'),1,'buyer origin audited');
select pg_temp.act(3);
set local role authenticated;
select throws_ok($$select public.bond_return(pg_temp.id('camp'),array[pg_temp.id('b1')])$$,'55000',null,'cannot return reserved bond');
select throws_ok($$select public.sale_register(pg_temp.id('camp'),pg_temp.id('b1'),pg_temp.id('buyer'),'full_payment')$$,'55000',null,'staff cannot double sell pending bond');
select is(public.campaign_pending_sale_count(pg_temp.id('camp')),1::bigint,'pending count for daily work and roster');
select is((select coalesce(sum(sold_count),0) from public.report_bonds_by_collector(pg_temp.id('camp'))),0::numeric,'operational report excludes pending from sold totals');
select is((select count(*)::int from public.report_installments(pg_temp.id('camp'))),0,'installment report excludes pending');
select is((select count(*)::int from public.report_overdue_sales(pg_temp.id('camp'))),0,'overdue excludes pending');
-- Real roster generation keeps the pending bond ineligible (not_sold).
select pg_temp.act(6);
select is((select count(*)::int from public.report_payments_by_date(pg_temp.id('camp'))),0,'financial collections exclude pending drafts');
select is((select count(*)::int from public.report_collector_accounts(pg_temp.id('camp'))),0,'financial accounts exclude pending sales');
insert into ids(k,id) values('roster_draw',public.draw_create(pg_temp.id('camp'),'monthly','Pending exclusion',pg_temp.today()+30,
 (pg_temp.today()+25)::timestamp at time zone 'America/Argentina/Buenos_Aires',1,'{}'::jsonb));
select lives_ok($$select public.draw_generate_roster(pg_temp.id('roster_draw'))$$,'generate real roster with pending sale');
select is((select count(*)::int from public.draw_roster_entries e join public.draw_rosters r on r.id=e.draw_roster_id
 where r.draw_id=pg_temp.id('roster_draw') and e.bond_id=pg_temp.id('b1') and e.eligible),0,'pending not eligible in real roster');
select pg_temp.act(3);
-- Operator confirmation and immutable audit.
select lives_ok($$select public.sale_confirm_collector_submission(pg_temp.id('s1'),'081-confirm')$$,'operator can confirm');
select is((select status from public.sales where id=pg_temp.id('s1')),'active','sale active after confirmation');
select is((select commercial_status from public.bonds where id=pg_temp.id('b1')),'sold','bond sold only after confirmation');
select throws_ok($$select public.sale_confirm_collector_submission(pg_temp.id('s1'),'081-confirm-twice')$$,'55000',null,'repeated confirmation denied');
reset role;
select is((select count(*)::int from public.audit_log where request_id='081-confirm' and action='sale.collector_confirm' and entity_type='sale' and actor_user_id='b6810000-0000-0000-0000-000000000003'),1,'confirmation audited with actor/request');
-- Rejection: independent sale with a draft collection.
select pg_temp.act(1);
set local role authenticated;
insert into ids(k,id) values('s2',public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b2'),null,'full_payment',p_request_id=>'081-reject-submit',p_new_buyer=>'{"first_name":"Reject buyer","last_name":"Prueba","phone":"2"}',p_collect_initial=>true));
select pg_temp.act(3);
select throws_ok($$select public.sale_reject_collector_submission(pg_temp.id('s2'),' ','081-empty-reject')$$,'22023',null,'rejection needs reason');
select pg_temp.act(6);
select lives_ok($$select public.sale_reject_collector_submission(pg_temp.id('s2'),' Payment not verified ','081-reject')$$,'admin rejects cash with movement.reject');
select is((select status from public.sales where id=pg_temp.id('s2')),'rejected','sale rejected');
reset role;
select is((select m.status from public.received_movements m where m.id in (select movement_id from public.movement_allocations where sale_id=pg_temp.id('s2'))),'not_applicable','cash declaration rejected atomically');
select is((select commercial_status from public.bonds where id=pg_temp.id('b2')),'delivered_to_collector','rejected bond remains with collector, available');
select is((select count(*)::int from public.audit_log where request_id='081-reject' and reason='Payment not verified'),3,'sale, allocation release and disposition audited');
select pg_temp.act(1);
set local role authenticated;
select is((select rejection_reason from public.portal_sale_review(pg_temp.id('s2'))),'Payment not verified','collector sees rejection reason');
select lives_ok($$insert into ids(k,id) values('s3',public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b2'),null,'full_payment',p_request_id=>'081-resubmit',p_new_buyer=>'{"first_name":"Next buyer","last_name":"Prueba","phone":"3"}',p_collect_initial=>true))$$,'freed bond can be sold again');
-- Treasurer/read-only cannot confirm/reject; their denied requests leave state and audit untouched.
select pg_temp.act(4);
select is(public.campaign_pending_sale_count(pg_temp.id('camp')),1::bigint,'treasurer can read pending count');
select throws_ok($$select public.sale_confirm_collector_submission(pg_temp.id('s3'),'081-deny-treasurer-confirm')$$,'42501',null,'treasurer lacks sale.create');
select throws_ok($$select public.sale_reject_collector_submission(pg_temp.id('s3'),'No','081-deny-treasurer-reject')$$,'42501',null,'treasurer cannot reject');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b3'),null,'full_payment',p_request_id=>'081-deny-treasurer-submit')$$,'42501',null,'treasurer cannot submit as collector');
select pg_temp.act(5);
select is(public.campaign_pending_sale_count(pg_temp.id('camp')),1::bigint,'read-only can read pending count');
select throws_ok($$select public.sale_confirm_collector_submission(pg_temp.id('s3'),'081-deny-read-confirm')$$,'42501',null,'read-only cannot confirm');
select throws_ok($$select public.sale_reject_collector_submission(pg_temp.id('s3'),'No','081-deny-read-reject')$$,'42501',null,'read-only cannot reject');
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b3'),null,'full_payment',p_request_id=>'081-deny-read-submit')$$,'42501',null,'read-only cannot submit');
select pg_temp.act(3);
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b3'),null,'full_payment',p_request_id=>'081-deny-operator-submit')$$,'42501',null,'operator cannot use collector submission');
reset role;
select is((select count(*)::int from public.audit_log where request_id like '081-deny-%' or request_id in ('081-empty-reject','081-confirm-twice')),0,'denied role operations have no audit writes');
select is((select status from public.sales where id=pg_temp.id('s3')),'pending','denials preserve pending sale');
set local role anon;
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b3'),null,'full_payment',p_request_id=>'081-deny-anon')$$,'42501',null,'anon cannot submit');
select throws_ok($$select public.sale_confirm_collector_submission(pg_temp.id('s3'),'081-deny-anon-confirm')$$,'42501',null,'anon cannot confirm');
select throws_ok($$select public.sale_reject_collector_submission(pg_temp.id('s3'),'No','081-deny-anon-reject')$$,'42501',null,'anon cannot reject');
reset role;
-- Attach confirms with sale.create; close remains the only payment confirmation.
select pg_temp.act(3);
set local role authenticated;
insert into ids(k,id) values('settlement',public.settlement_open(pg_temp.id('camp'),pg_temp.id('ca')));
insert into ids(k,id) select 'movement',movement_id from public.movement_allocations where sale_id=pg_temp.id('s3');
select public.movement_confirm(pg_temp.id('movement'),'081-confirm-movement');
insert into ids(k,id) select 'payment',id from public.payments where received_movement_id=pg_temp.id('movement');
select lives_ok($$select public.settlement_attach_confirmed_payments(pg_temp.id('settlement'),array[pg_temp.id('payment')],'081-attach')$$,'attach confirms pending sale');
select is((select status from public.sales where id=pg_temp.id('s3')),'active','attach made sale active');
select is((select status from public.payments where id=pg_temp.id('payment')),'confirmed','cash is confirmed before close');
reset role;
select is((select count(*)::int from public.audit_log where request_id='081-confirm-movement' and action='sale.collector_confirm' and entity_type='sale'),1,'attach confirmation audited');
select is((select count(*)::int from public.audit_log where request_id in ('081-deny-anon-confirm','081-deny-anon-reject','081-deny-anon')),0,'anon denials no audit');
select is((select count(*)::int from public.sales where bond_id=pg_temp.id('b3')),0,'denied role submissions leave no sale');
-- Existing own buyer path and inactive/unlinked collector denials.
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$insert into ids(k,id) values('s4',public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b4'),
 (select buyer_id from public.sales where id=pg_temp.id('s3')),'full_payment',p_request_id=>'081-existing-buyer'))$$,'collector can reuse an own buyer');
select is((select buyer_id from public.sales where id=pg_temp.id('s4')),
 (select buyer_id from public.sales where id=pg_temp.id('s3')),'reusing buyer creates no replacement buyer');
reset role;
update public.collectors set status='inactive' where id=pg_temp.id('ca');
set local role authenticated;
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b3'),null,'full_payment',p_request_id=>'081-deny-inactive')$$,'42501',null,'inactive collector cannot submit');
reset role;
update public.collectors set status='active' where id=pg_temp.id('ca');
select pg_temp.act(6);
set local role authenticated;
select throws_ok($$select public.portal_sale_submit(pg_temp.id('camp'),pg_temp.id('b3'),null,'full_payment',p_request_id=>'081-deny-admin-submit')$$,'42501',null,'admin without linked collector cannot submit as collector');
reset role;
select is((select count(*)::int from public.audit_log where request_id in ('081-deny-inactive','081-deny-admin-submit')),0,'inactive/unlinked denials leave no audit');
select is((select count(*)::int from public.sales where bond_id=pg_temp.id('b3')),0,'inactive/unlinked denials leave bond available');
-- Annulled-only buyers must not leak via the new choice RPC.
select pg_temp.act(6);
set local role authenticated;
select public.movement_dispose((select movement_id from public.movement_allocations where sale_id=pg_temp.id('s1')),'not_applicable',null,'Fixture cleanup',null,'081-fixture-cleanup');
reset role;
update public.sales set status='annulled' where id=pg_temp.id('s1');
select pg_temp.act(1);
set local role authenticated;
select is((select count(*)::int from public.portal_sale_buyer_choices() where display_name='New buyer'),0,'annulled-only buyer name/phone hidden');
select is((select count(*)::int from public.portal_my_buyers(pg_temp.id('camp')) where display_name='New buyer'),0,'existing buyer RPC also hides annulled-only buyer');
reset role;
insert into public.buyers(type,first_name,phone,created_by_collector,created_by)
 select 'individual','Bulk081'||lpad(n::text,4,'0'),'7'||n,pg_temp.id('ca'),'b6810000-0000-0000-0000-000000000001' from generate_series(1,1001)n;
select pg_temp.act(1);
set local role authenticated;
select is((select count(*)::int from public.portal_sale_buyer_choices('Bulk081',1000)),1,'buyer choices page beyond 1000 is not truncated');
select is((select total_count from public.portal_sale_buyer_choices('Bulk081',1000) limit 1),1001::bigint,'buyer choice total spans every page');
select * from finish();
rollback;
