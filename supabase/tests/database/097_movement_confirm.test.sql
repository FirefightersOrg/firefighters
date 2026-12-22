begin;
select plan(43);
insert into auth.users(id,email) select ('a2070000-0000-0000-0000-00000000000'||n)::uuid,'san207-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2070000-0000-0000-0000-00000000000'||n)::uuid,('a2070000-0000-0000-0000-00000000000'||n)::uuid,'SAN207','san207-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2070000-0000-0000-0000-00000000000'||v.n)::uuid,r.id from (values(1,'operator'),(2,'treasurer'),(3,'collector'),(4,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null);
insert into ids select k,gen_random_uuid() from unnest(array['c','buyer','collector','b1','b2','s1','s2','p1','p2','i1','i2','i3','m1','m2','m3','m4','m5','m6','m7','m8']) k;
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.act(int) returns text language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2070000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant execute on function pg_temp.id(text),pg_temp.act(int) to authenticated;
grant select on ids to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values(pg_temp.id('c'),'SAN207',100,2,50,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.buyers(id,type,first_name) values(pg_temp.id('buyer'),'individual','SAN207');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'SAN207');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) select pg_temp.id(k),pg_temp.id('c'),'simple','printed',1,100,'available' from unnest(array['b1','b2'])k;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b1'),123,'base'),(pg_temp.id('c'),pg_temp.id('b2'),456,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) select pg_temp.id(s),pg_temp.id('c'),pg_temp.id(b),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b2070000-0000-0000-0000-000000000001' from (values('s1','b1'),('s2','b2'))v(s,b);
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('p1'),pg_temp.id('s1'),2,100),(pg_temp.id('p2'),pg_temp.id('s2'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('i1'),pg_temp.id('p1'),1,'2026-01-01',50),(pg_temp.id('i2'),pg_temp.id('p1'),2,'2026-02-01',50),(pg_temp.id('i3'),pg_temp.id('p2'),1,'2026-01-01',100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) select pg_temp.id(k),'manual','san207-'||k,'transfer',100,now(),'instant' from unnest(array['m1','m2','m3','m4','m5','m6','m7','m8'])k;

insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m1'),'installment',pg_temp.id('s1'),pg_temp.id('i1'),pg_temp.id('p1'),50,'proposed','manual'),
(pg_temp.id('m1'),'installment',pg_temp.id('s1'),pg_temp.id('i2'),pg_temp.id('p1'),50,'proposed','manual');
select pg_temp.act(3);
set local role authenticated;
select throws_ok($$select public.movement_confirm(pg_temp.id('m1'),'denied-collector')$$,'42501',null,'collector denied');
select pg_temp.act(4);
select throws_ok($$select public.movement_confirm(pg_temp.id('m1'),'denied-reader')$$,'42501',null,'reader denied');
select pg_temp.act(1);
select lives_ok($$select public.movement_confirm(pg_temp.id('m1'),'confirm-one')$$,'operator confirms');
reset role;
select is((select count(*) from public.payments where received_movement_id=pg_temp.id('m1')),1::bigint,'one payment per sale');
select is((select count(*) from public.payment_installments where payment_id=(select id from public.payments where received_movement_id=pg_temp.id('m1'))),2::bigint,'both applications created');
select is((select count(*) from public.movement_allocations where movement_id=pg_temp.id('m1') and status='applied' and payment_id is not null),2::bigint,'allocations applied');
select is((select count(*) from public.installments where id in (pg_temp.id('i1'),pg_temp.id('i2')) and status='paid'),2::bigint,'installments paid');
select is((select status from public.received_movements where id=pg_temp.id('m1')),'confirmed','movement confirmed');
select ok((select status='confirmed' and settlement_id is null and collector_id=pg_temp.id('collector') and buyer_id=pg_temp.id('buyer') and paid_at=(select paid_at from public.received_movements where id=pg_temp.id('m1')) and payment_date=(paid_at at time zone 'America/Argentina/Buenos_Aires')::date and counts_from_date=payment_date and confirmed_at is not null and confirmed_by='b2070000-0000-0000-0000-000000000001' from public.payments where received_movement_id=pg_temp.id('m1')),'payment fields');
select is((select count(*) from public.audit_log where request_id='confirm-one' and action in ('movement.confirm','payment.create')),2::bigint,'both audit rows');
select is((select count(*) from public.collector_ledger_entries where campaign_id=pg_temp.id('c')),0::bigint,'no ledger entries');
set local role authenticated;
select is(public.movement_confirm(pg_temp.id('m1'),'confirm-one'), public.movement_confirm(pg_temp.id('m1'),'confirm-one'), 'replay returns the same result');
select throws_ok($$select public.movement_confirm(pg_temp.id('m1'),'confirm-again')$$,'22023',null,'confirmed movement refused');
select throws_ok($$select public.movement_confirm(pg_temp.id('m2'),'unidentified')$$,'22023',null,'unidentified movement refused');
select throws_ok($$update public.received_movements set needs_review=true where id=pg_temp.id('m2')$$,'42501',null,'direct movement DML denied');
select throws_ok($$insert into public.payments(campaign_id,amount,payment_method,status,created_by) values(pg_temp.id('c'),1,'cash','draft','b2070000-0000-0000-0000-000000000001')$$,'42501',null,'direct payment DML denied');
reset role;
select is((select count(*) from public.payments where received_movement_id=pg_temp.id('m1')),1::bigint,'replay creates nothing');
select is((select count(*) from public.audit_log where request_id in ('denied-collector','denied-reader','confirm-again','unidentified')),0::bigint,'denials create no audit rows');

insert into ids select k,gen_random_uuid() from unnest(array['b3','s3','p3','i4','cash']) k;
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(pg_temp.id('b3'),pg_temp.id('c'),'simple','printed',1,100,'available');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b3'),789,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(pg_temp.id('s3'),pg_temp.id('c'),pg_temp.id('b3'),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b2070000-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('p3'),pg_temp.id('s3'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('i4'),pg_temp.id('p3'),1,'2026-01-01',100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,collector_id,custody) values(pg_temp.id('cash'),'collector_cash','san207-cash','cash',20,now()-interval '2 days','instant',pg_temp.id('collector'),'collector');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values
(pg_temp.id('cash'),'installment',pg_temp.id('s2'),pg_temp.id('i3'),pg_temp.id('p2'),20,'proposed','manual'),
(pg_temp.id('m3'),'installment',pg_temp.id('s2'),pg_temp.id('i3'),pg_temp.id('p2'),30,'proposed','manual'),
(pg_temp.id('m3'),'installment',pg_temp.id('s3'),pg_temp.id('i4'),pg_temp.id('p3'),40,'proposed','manual'),
(pg_temp.id('m5'),'installment',pg_temp.id('s3'),pg_temp.id('i4'),pg_temp.id('p3'),10,'proposed','manual');
update public.received_movements set needs_review=true where id=pg_temp.id('m5');
set local role authenticated;
select lives_ok($$select public.movement_confirm(pg_temp.id('cash'),'cash-confirm')$$,'cash confirms');
select lives_ok($$select public.movement_confirm(pg_temp.id('m3'),'two-sales')$$,'two sales confirm');
select throws_ok($$select public.movement_confirm(pg_temp.id('m5'),'review-denied')$$,'22023',null,'review required refuses confirmation');
reset role;
select is((select counts_from_date from public.payments where received_movement_id=pg_temp.id('cash')),(now() at time zone 'America/Argentina/Buenos_Aires')::date,'cash counts from registration');
select is((select count(*) from public.payments where received_movement_id=pg_temp.id('m3')),2::bigint,'one payment for each sale');
select is((select status from public.received_movements where id=pg_temp.id('m3')),'partially_applied','remainder remains');
select is((select count(*) from public.audit_log where request_id='review-denied'),0::bigint,'review denial writes no audit');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values(pg_temp.id('m3'),'installment',pg_temp.id('s3'),pg_temp.id('i4'),pg_temp.id('p3'),10,'proposed','manual');
set local role authenticated;
-- SAN-221 (design 5.8): a later batch on a sale the movement already paid creates its own payment.
select lives_ok($$select public.movement_confirm(pg_temp.id('m3'),'repeat-sale')$$,'a second batch on the same sale is confirmed');
reset role;
select is((select count(*) from public.payments where received_movement_id=pg_temp.id('m3') and sale_id=pg_temp.id('s3') and status='confirmed'),2::bigint,'with its own payment for that sale');
select is((select count(*) from public.payments where received_movement_id=pg_temp.id('m5')),0::bigint,'review denial writes no payment');
select ok(not has_function_privilege('anon','public.movement_confirm(uuid,text)','execute') and not has_function_privilege('service_role','public.movement_confirm(uuid,text)','execute') and has_function_privilege('authenticated','public.movement_confirm(uuid,text)','execute'),'RPC grants');

insert into ids select k,gen_random_uuid() from unnest(array['b4','pending_movement']) k;
update public.collectors set user_profile_id='b2070000-0000-0000-0000-000000000003' where id=pg_temp.id('collector');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(pg_temp.id('b4'),pg_temp.id('c'),'simple','printed',1,100,'available');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b4'),987,'base');
select pg_temp.act(1);
select public.bond_deliver(pg_temp.id('c'),pg_temp.id('collector'),array[pg_temp.id('b4')]);
select pg_temp.act(3);
insert into ids(k,id) values('pending_sale',public.portal_sale_submit(pg_temp.id('c'),pg_temp.id('b4'),null,'full_payment',p_request_id=>'pending-sale',p_new_buyer=>'{"first_name":"Pending Buyer","last_name":"Prueba","phone":"1234"}'));
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values(pg_temp.id('pending_movement'),'manual','san207-pending','transfer',100,now(),'instant');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
select pg_temp.id('pending_movement'),'installment',pg_temp.id('pending_sale'),i.id,p.id,100,'proposed','manual' from public.payment_plans p join public.installments i on i.payment_plan_id=p.id where p.sale_id=pg_temp.id('pending_sale');
select pg_temp.act(2);
set local role authenticated;
select throws_ok($$select public.movement_confirm(pg_temp.id('pending_movement'),'pending-denied')$$,'42501',null,'pending sale needs sale.create');
reset role;
select is((select status from public.sales where id=pg_temp.id('pending_sale')),'pending','denied sale remains pending');
select is((select count(*) from public.audit_log where request_id='pending-denied'),0::bigint,'pending denial has no audit');
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_confirm(pg_temp.id('pending_movement'),'pending-confirm')$$,'operator confirms pending sale');
reset role;
select is((select status from public.sales where id=pg_temp.id('pending_sale')),'active','sale becomes active');

-- Simulate a pre-existing payment racing a proposal, bypassing only the application guard.
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m6'),'installment',pg_temp.id('s3'),pg_temp.id('i4'),pg_temp.id('p3'),30,'proposed','manual');
insert into ids select 'racing_payment',gen_random_uuid();
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,status,created_by)
values(pg_temp.id('racing_payment'),pg_temp.id('c'),pg_temp.id('s3'),pg_temp.id('collector'),pg_temp.id('buyer'),20,'cash',(now() at time zone 'America/Argentina/Buenos_Aires')::date,'draft','b2070000-0000-0000-0000-000000000001');
alter table public.payment_installments disable trigger user;
insert into public.payment_installments(payment_id,installment_id,amount_applied) values(pg_temp.id('racing_payment'),pg_temp.id('i4'),20);
alter table public.payment_installments enable trigger user;
set local role authenticated;
select throws_ok($$select public.movement_confirm(pg_temp.id('m6'),'balance-denied')$$,'22023',null,'consumed balance refused');
reset role;
select is((select count(*) from public.payments where received_movement_id=pg_temp.id('m6')),0::bigint,'balance denial creates no payment');
select is((select count(*) from public.audit_log where request_id='balance-denied'),0::bigint,'balance denial creates no audit');

-- SAN-221: suggestions of the review of #231.
reset role;
insert into ids select k,gen_random_uuid() from unnest(array['b9','s9','p9','i9','b10','s10','p10','i10','b11','s11','p11','i11','m9','m10','m11']) k;
create function pg_temp.sale221(b text,s text,pl text,i text,num int,st text default 'active') returns void language plpgsql as $$
begin
  insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(pg_temp.id(b),pg_temp.id('c'),'simple','printed',1,100,'available');
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id(b),num,'base');
  insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by,status) values(pg_temp.id(s),pg_temp.id('c'),pg_temp.id(b),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'2026-01-01','b2070000-0000-0000-0000-000000000001',st);
  insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id(pl),pg_temp.id(s),1,100);
  insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id(i),pg_temp.id(pl),1,'2026-02-01',100);
end $$;
select pg_temp.sale221('b9','s9','p9','i9',901);
select pg_temp.sale221('b10','s10','p10','i10',902,'pending');
select pg_temp.sale221('b11','s11','p11','i11',903);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
 (pg_temp.id('m9'),'manual','san221-m9','transfer',100,'2026-11-10 12:00-03','instant'),
 (pg_temp.id('m10'),'manual','san221-m10','transfer',100,'2026-11-10 12:00-03','instant'),
 (pg_temp.id('m11'),'manual','san221-m11','transfer',100,'2026-11-10 21:30-03','instant');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values
 (pg_temp.id('m9'),'installment',pg_temp.id('s9'),pg_temp.id('i9'),pg_temp.id('p9'),100,'proposed','manual'),
 (pg_temp.id('m10'),'installment',pg_temp.id('s10'),pg_temp.id('i10'),pg_temp.id('p10'),100,'proposed','manual'),
 (pg_temp.id('m11'),'installment',pg_temp.id('s11'),pg_temp.id('i11'),pg_temp.id('p11'),100,'proposed','manual');
update public.sales set status='annulled' where id=pg_temp.id('s9');
select set_config('app.sale_review',pg_temp.id('s10')::text,true);
update public.sales set status='rejected',reviewed_by='b2070000-0000-0000-0000-000000000001',reviewed_at=now(),rejection_reason='SAN221' where id=pg_temp.id('s10');
select set_config('app.sale_review','',true);
select pg_temp.act(1); set local role authenticated;
select throws_ok($$select public.movement_confirm(pg_temp.id('m9'),'221-annulled')$$,'22023',null,'a movement proposed to an annulled sale is not confirmed');
select throws_ok($$select public.movement_confirm(pg_temp.id('m10'),'221-rejected')$$,'22023',null,'nor one proposed to a rejected sale');
select lives_ok($$select public.movement_confirm(pg_temp.id('m11'),'221-late-evening')$$,'a transfer paid at 21:30 in Buenos Aires is confirmed');
reset role;
select is((select payment_date from public.payments where received_movement_id=pg_temp.id('m11')),date '2026-11-10','its payment date is the Buenos Aires day (00:30 UTC is already the 11th)');
select is((select count(*) from public.payments where received_movement_id in (pg_temp.id('m9'),pg_temp.id('m10'))),0::bigint,'the refused confirmations created no payment');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision,collector_id,custody) values('collector_cash','san221-cash-late','cash',100,now(),now()-interval '1 hour','instant',pg_temp.id('collector'),'collector')$$,'23514',null,'cash cannot be declared after it was registered');

select * from finish();
rollback;
