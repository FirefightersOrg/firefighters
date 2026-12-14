begin;
select plan(3);
-- SAN-206 race, moved out of 095 (SAN-221): it commits rows through dblink, so it lives in a concurrency
-- file and cleans leftovers of a previous failed run before starting.
-- Independent transactions verify that competing reservations serialize on the installment.
create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('san206a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('san206b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
-- SAN-221: clean any leftover of a previous failed run first.
select extensions.dblink_exec('san206a',$q$
set session_replication_role=replica;
delete from public.audit_log where request_id in ('206-race-a','206-race-b');
delete from public.movement_allocations where movement_id in ('42069999-0000-0000-0000-000000000001','42069999-0000-0000-0000-000000000002');
delete from public.received_movements where source_ref in ('206-race-a','206-race-b');
delete from public.installments where id='32069999-0000-0000-0000-000000000001';
delete from public.payment_plans where id='22069999-0000-0000-0000-000000000001';
delete from public.sales where id='12069999-0000-0000-0000-000000000001';
delete from public.bonds where id='f2069999-0000-0000-0000-000000000001';
delete from public.buyers where id='e2069999-0000-0000-0000-000000000001';
delete from public.collectors where id='d2069999-0000-0000-0000-000000000001';
delete from public.campaigns where id='c2069999-0000-0000-0000-000000000001';
delete from public.user_roles where user_id='b2069999-0000-0000-0000-000000000001';
delete from public.profiles where id='b2069999-0000-0000-0000-000000000001';
delete from auth.users where id='a2069999-0000-0000-0000-000000000001';
set session_replication_role=origin;
$q$);
select extensions.dblink_exec('san206a',$q$
set session_replication_role=replica;
insert into auth.users(id,email) values('a2069999-0000-0000-0000-000000000001','san206-race@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values('b2069999-0000-0000-0000-000000000001','a2069999-0000-0000-0000-000000000001','race','san206-race@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b2069999-0000-0000-0000-000000000001',id from public.roles where name='operator';
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode) values('c2069999-0000-0000-0000-000000000001','race',100,1,100,'base_number');
insert into public.collectors(id,display_name) values('d2069999-0000-0000-0000-000000000001','race');
insert into public.buyers(id,type,first_name) values('e2069999-0000-0000-0000-000000000001','individual','race');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values('f2069999-0000-0000-0000-000000000001','c2069999-0000-0000-0000-000000000001','simple','printed',1,100);
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values('12069999-0000-0000-0000-000000000001','c2069999-0000-0000-0000-000000000001','f2069999-0000-0000-0000-000000000001','e2069999-0000-0000-0000-000000000001','d2069999-0000-0000-0000-000000000001','installments',100,'b2069999-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values('22069999-0000-0000-0000-000000000001','12069999-0000-0000-0000-000000000001',1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values('32069999-0000-0000-0000-000000000001','22069999-0000-0000-0000-000000000001',1,'2026-01-01',100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('42069999-0000-0000-0000-000000000001','manual','206-race-a','transfer',100,now(),'instant'),('42069999-0000-0000-0000-000000000002','manual','206-race-b','transfer',100,now(),'instant');
set session_replication_role=origin;
$q$);
select extensions.dblink_exec('san206a',$q$set request.jwt.claims='{"sub":"a2069999-0000-0000-0000-000000000001","role":"authenticated"}'$q$);
select extensions.dblink_exec('san206b',$q$set request.jwt.claims='{"sub":"a2069999-0000-0000-0000-000000000001","role":"authenticated"}'$q$);
select extensions.dblink_exec('san206a','begin');
select * from extensions.dblink('san206a',$q$select public.movement_allocate('42069999-0000-0000-0000-000000000001','12069999-0000-0000-0000-000000000001','[{"installment_id":"32069999-0000-0000-0000-000000000001","amount":100}]','206-race-a')$q$) as t(result text);
create temp table race_pid as select pid from extensions.dblink('san206b','select pg_backend_pid()') as t(pid int);
select extensions.dblink_send_query('san206b',$q$select public.movement_allocate('42069999-0000-0000-0000-000000000002','12069999-0000-0000-0000-000000000001','[{"installment_id":"32069999-0000-0000-0000-000000000001","amount":100}]','206-race-b')$q$);
create function pg_temp.wait_race() returns boolean language plpgsql as $$
begin
  for n in 1..200 loop
    if exists(select 1 from pg_stat_activity where pid=(select pid from race_pid) and wait_event_type='Lock') then return true; end if;
    perform pg_sleep(0.05);
  end loop;
  return false;
end $$;
select ok(pg_temp.wait_race(),'competing allocation waits for installment lock');
select extensions.dblink_exec('san206a','commit');
select * from extensions.dblink_get_result('san206b',false) as t(result text);
select is((select count(*)::int from public.movement_allocations where movement_id in ('42069999-0000-0000-0000-000000000001','42069999-0000-0000-0000-000000000002')),1,'only one reservation succeeds');
select is((select count(*)::int from public.audit_log where request_id='206-race-b'),0,'failed competing reservation is not audited');
select extensions.dblink_exec('san206a',$q$
set session_replication_role=replica;
delete from public.audit_log where request_id in ('206-race-a','206-race-b');
delete from public.movement_allocations where movement_id in ('42069999-0000-0000-0000-000000000001','42069999-0000-0000-0000-000000000002');
delete from public.received_movements where source_ref in ('206-race-a','206-race-b');
delete from public.installments where id='32069999-0000-0000-0000-000000000001';
delete from public.payment_plans where id='22069999-0000-0000-0000-000000000001';
delete from public.sales where id='12069999-0000-0000-0000-000000000001';
delete from public.bonds where id='f2069999-0000-0000-0000-000000000001';
delete from public.buyers where id='e2069999-0000-0000-0000-000000000001';
delete from public.collectors where id='d2069999-0000-0000-0000-000000000001';
delete from public.campaigns where id='c2069999-0000-0000-0000-000000000001';
delete from public.user_roles where user_id='b2069999-0000-0000-0000-000000000001';
delete from public.profiles where id='b2069999-0000-0000-0000-000000000001';
delete from auth.users where id='a2069999-0000-0000-0000-000000000001';
set session_replication_role=origin;
$q$);
select extensions.dblink_disconnect('san206a');
select extensions.dblink_disconnect('san206b');
select * from finish();
rollback;
