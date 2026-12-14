begin;
select plan(4);
-- SAN-207 race, moved out of 097 (SAN-221): it commits rows through dblink, so it lives in a concurrency
-- file and cleans leftovers of a previous failed run before starting.
create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('san207a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('san207b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
-- SAN-221: clean any leftover of a previous failed run first.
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
select * from finish();
rollback;
