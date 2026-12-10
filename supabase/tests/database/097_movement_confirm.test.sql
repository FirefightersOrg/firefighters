begin;
select plan(41);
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
select throws_ok($$select public.movement_confirm(pg_temp.id('m3'),'repeat-sale')$$,'22023',null,'existing movement sale payment refused');
reset role;
select is((select count(*) from public.audit_log where request_id='repeat-sale'),0::bigint,'repeat sale denial creates no audit');
select is((select count(*) from public.payments where received_movement_id=pg_temp.id('m5')),0::bigint,'review denial writes no payment');
select ok(not has_function_privilege('anon','public.movement_confirm(uuid,text)','execute') and not has_function_privilege('service_role','public.movement_confirm(uuid,text)','execute') and has_function_privilege('authenticated','public.movement_confirm(uuid,text)','execute'),'RPC grants');

insert into ids select k,gen_random_uuid() from unnest(array['b4','pending_movement']) k;
update public.collectors set user_profile_id='b2070000-0000-0000-0000-000000000003' where id=pg_temp.id('collector');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(pg_temp.id('b4'),pg_temp.id('c'),'simple','printed',1,100,'available');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b4'),987,'base');
select pg_temp.act(1);
select public.bond_deliver(pg_temp.id('c'),pg_temp.id('collector'),array[pg_temp.id('b4')]);
select pg_temp.act(3);
insert into ids(k,id) values('pending_sale',public.portal_sale_submit(pg_temp.id('c'),pg_temp.id('b4'),null,'full_payment',p_request_id=>'pending-sale',p_new_buyer=>'{"name":"Pending Buyer","phone":"1234"}'));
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

create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('san207a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('san207b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_exec('san207a',$q$
set session_replication_role=replica;
insert into auth.users(id,email) values('a2079999-0000-0000-0000-000000000001','san207-race@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values('b2079999-0000-0000-0000-000000000001','a2079999-0000-0000-0000-000000000001','race','san207-race@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b2079999-0000-0000-0000-000000000001',id from public.roles where name='operator';
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode) values('c2079999-0000-0000-0000-000000000001','race',100,1,100,'base_number');
insert into public.collectors(id,display_name) values('d2079999-0000-0000-0000-000000000001','race');
insert into public.buyers(id,type,first_name) values('e2079999-0000-0000-0000-000000000001','individual','race');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values('f2079999-0000-0000-0000-000000000001','c2079999-0000-0000-0000-000000000001','simple','printed',1,100);
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values('12079999-0000-0000-0000-000000000001','c2079999-0000-0000-0000-000000000001','f2079999-0000-0000-0000-000000000001','e2079999-0000-0000-0000-000000000001','d2079999-0000-0000-0000-000000000001','installments',100,'b2079999-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values('22079999-0000-0000-0000-000000000001','12079999-0000-0000-0000-000000000001',1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values('32079999-0000-0000-0000-000000000001','22079999-0000-0000-0000-000000000001',1,'2026-01-01',100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('42079999-0000-0000-0000-000000000001','manual','207-race-a','transfer',100,now(),'instant'),('42079999-0000-0000-0000-000000000002','manual','207-race-b','transfer',100,now(),'instant');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values('f2079999-0000-0000-0000-000000000002','c2079999-0000-0000-0000-000000000001','simple','printed',1,100);
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by,status) values('12079999-0000-0000-0000-000000000002','c2079999-0000-0000-0000-000000000001','f2079999-0000-0000-0000-000000000002','e2079999-0000-0000-0000-000000000001','d2079999-0000-0000-0000-000000000001','installments',100,'b2079999-0000-0000-0000-000000000001','pending');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values('22079999-0000-0000-0000-000000000002','12079999-0000-0000-0000-000000000002',1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values('32079999-0000-0000-0000-000000000002','22079999-0000-0000-0000-000000000002',1,'2026-01-01',100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,status) values('42079999-0000-0000-0000-000000000003','manual','207-race-c','transfer',100,now(),'instant','identified');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values('42079999-0000-0000-0000-000000000003','installment','12079999-0000-0000-0000-000000000002','32079999-0000-0000-0000-000000000002','22079999-0000-0000-0000-000000000002',100,'proposed','manual');
set session_replication_role=origin;
$q$);
select extensions.dblink_exec('san207a',$q$set request.jwt.claims='{"sub":"a2079999-0000-0000-0000-000000000001","role":"authenticated"}'$q$);
select extensions.dblink_exec('san207b',$q$set request.jwt.claims='{"sub":"a2079999-0000-0000-0000-000000000001","role":"authenticated"}'$q$);
select * from extensions.dblink('san207a',$q$select public.movement_allocate('42079999-0000-0000-0000-000000000001','12079999-0000-0000-0000-000000000001','[{"installment_id":"32079999-0000-0000-0000-000000000001","amount":100}]','207-race-allocate')$q$) as t(result text);
select extensions.dblink_exec('san207a','begin');
select * from extensions.dblink('san207a',$q$select public.movement_confirm('42079999-0000-0000-0000-000000000001','207-race-confirm')$q$) as t(result jsonb);
create temp table race_pid as select pid from extensions.dblink('san207b','select pg_backend_pid()') as t(pid int);
select extensions.dblink_send_query('san207b',$q$select public.movement_confirm('42079999-0000-0000-0000-000000000001','207-race-confirm')$q$);
create function pg_temp.wait_confirm_race() returns boolean language plpgsql as $$
begin
  for n in 1..200 loop
    if exists(select 1 from pg_stat_activity where pid=(select pid from race_pid) and wait_event_type='Lock') then return true; end if;
    perform pg_sleep(0.05);
  end loop;
  return false;
end $$;
select ok(pg_temp.wait_confirm_race(),'concurrent confirmation waits for movement lock');
select extensions.dblink_exec('san207a','commit');
select * from extensions.dblink_get_result('san207b',false) as t(result jsonb);
select is((select count(*) from public.payments where received_movement_id='42079999-0000-0000-0000-000000000001'),1::bigint,'concurrent replay creates one payment');
select is((select count(*) from public.audit_log where request_id='207-race-confirm' and action='movement.confirm'),1::bigint,'concurrent replay creates one movement audit');
-- Lock order on a pending sale: while another transaction holds the bond, the confirmation must wait
-- on the bond without having locked the sale (bond -> sale, like sale_review_internal).
select extensions.dblink_connect('san207c',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select * from extensions.dblink_get_result('san207b',false) as t(result jsonb); -- drain the previous async query
select extensions.dblink_exec('san207a','begin');
select * from extensions.dblink('san207a',$q$select 1 from public.bonds where id='f2079999-0000-0000-0000-000000000002' for update$q$) as t(x int);
select extensions.dblink_send_query('san207b',$q$select public.movement_confirm('42079999-0000-0000-0000-000000000003','207-lock-order')$q$);
select ok(pg_temp.wait_confirm_race() and (select n from extensions.dblink('san207c',$q$select count(*)::int from (select 1 from public.sales where id='12079999-0000-0000-0000-000000000002' for update skip locked) x$q$) as t(n int))=1,
  'pending-sale confirmation waits on the bond before locking the sale');
select extensions.dblink_cancel_query('san207b');
select extensions.dblink_exec('san207a','rollback');
select * from extensions.dblink_get_result('san207b',false) as t(result jsonb);
select * from extensions.dblink_get_result('san207b',false) as t(result jsonb);
select extensions.dblink_disconnect('san207c');
select extensions.dblink_exec('san207a',$q$
set session_replication_role=replica;
delete from public.audit_log where request_id in ('207-race-allocate','207-race-confirm');
delete from public.payment_installments where payment_id in (select id from public.payments where received_movement_id='42079999-0000-0000-0000-000000000001');
delete from public.movement_allocations where movement_id in ('42079999-0000-0000-0000-000000000001','42079999-0000-0000-0000-000000000002');
delete from public.payments where received_movement_id='42079999-0000-0000-0000-000000000001';
delete from public.movement_allocations where movement_id='42079999-0000-0000-0000-000000000003';
delete from public.received_movements where source_ref in ('207-race-a','207-race-b','207-race-c');
delete from public.installments where id in ('32079999-0000-0000-0000-000000000001','32079999-0000-0000-0000-000000000002');
delete from public.payment_plans where id in ('22079999-0000-0000-0000-000000000001','22079999-0000-0000-0000-000000000002');
delete from public.sales where id in ('12079999-0000-0000-0000-000000000001','12079999-0000-0000-0000-000000000002');
delete from public.bonds where id in ('f2079999-0000-0000-0000-000000000001','f2079999-0000-0000-0000-000000000002');
delete from public.buyers where id='e2079999-0000-0000-0000-000000000001';
delete from public.collectors where id='d2079999-0000-0000-0000-000000000001';
delete from public.campaigns where id='c2079999-0000-0000-0000-000000000001';
delete from public.user_roles where user_id='b2079999-0000-0000-0000-000000000001';
delete from public.profiles where id='b2079999-0000-0000-0000-000000000001';
delete from auth.users where id='a2079999-0000-0000-0000-000000000001';
set session_replication_role=origin;
$q$);
select extensions.dblink_disconnect('san207a');
select extensions.dblink_disconnect('san207b');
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
select * from finish();
rollback;
