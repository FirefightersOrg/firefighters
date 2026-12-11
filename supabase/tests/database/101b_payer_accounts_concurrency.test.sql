-- SAN-212: lock order between the payer upsert (ingest / movement_set_payer: payer row, then installments)
-- and movement_confirm (installments, then the link). Confirming must not wait on a payer row lock held by
-- an ingest, otherwise two movements of the same payer deadlock.
begin;
select plan(9);
create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('san212a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('san212b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_exec('san212a',$q$
set session_replication_role=replica;
insert into auth.users(id,email) values('a2129999-0000-0000-0000-000000000001','san212-race@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values('b2129999-0000-0000-0000-000000000001','a2129999-0000-0000-0000-000000000001','race','san212-race@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b2129999-0000-0000-0000-000000000001',id from public.roles where name='operator';
insert into auth.users(id,email) values('a2129999-0000-0000-0000-000000000002','san212-race2@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values('b2129999-0000-0000-0000-000000000002','a2129999-0000-0000-0000-000000000002','race2','san212-race2@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b2129999-0000-0000-0000-000000000002',id from public.roles where name='treasurer';
insert into public.buyers(id,type,first_name) values('e2129999-0000-0000-0000-000000000002','individual','raceF');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values('f2129999-0000-0000-0000-000000000002','c2129999-0000-0000-0000-000000000001','simple','printed',1,100);
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values('12129999-0000-0000-0000-000000000002','c2129999-0000-0000-0000-000000000001','f2129999-0000-0000-0000-000000000002','e2129999-0000-0000-0000-000000000002','d2129999-0000-0000-0000-000000000001','installments',100,'b2129999-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values('22129999-0000-0000-0000-000000000002','12129999-0000-0000-0000-000000000002',1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values('32129999-0000-0000-0000-000000000002','22129999-0000-0000-0000-000000000002',1,'2026-01-01',100);
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode) values('c2129999-0000-0000-0000-000000000001','race',100,1,100,'base_number');
insert into public.collectors(id,display_name) values('d2129999-0000-0000-0000-000000000001','race');
insert into public.buyers(id,type,first_name) values('e2129999-0000-0000-0000-000000000001','individual','race');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values('f2129999-0000-0000-0000-000000000001','c2129999-0000-0000-0000-000000000001','simple','printed',1,100);
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values('12129999-0000-0000-0000-000000000001','c2129999-0000-0000-0000-000000000001','f2129999-0000-0000-0000-000000000001','e2129999-0000-0000-0000-000000000001','d2129999-0000-0000-0000-000000000001','installments',100,'b2129999-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values('22129999-0000-0000-0000-000000000001','12129999-0000-0000-0000-000000000001',1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values('32129999-0000-0000-0000-000000000001','22129999-0000-0000-0000-000000000001',1,'2026-01-01',100);
insert into public.payer_accounts(id,tax_id) values('52129999-0000-0000-0000-000000000001','20111111116');
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,status,payer_account_id) values('42129999-0000-0000-0000-000000000001','manual','212-race-a','transfer',100,now(),'instant','identified','52129999-0000-0000-0000-000000000001');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values('42129999-0000-0000-0000-000000000001','installment','12129999-0000-0000-0000-000000000001','32129999-0000-0000-0000-000000000001','22129999-0000-0000-0000-000000000001',100,'proposed','manual');
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,status,payer_account_id) values('42129999-0000-0000-0000-000000000002','manual','212-race-b','transfer',100,now(),'instant','identified','52129999-0000-0000-0000-000000000001');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values('42129999-0000-0000-0000-000000000002','installment','12129999-0000-0000-0000-000000000002','32129999-0000-0000-0000-000000000002','22129999-0000-0000-0000-000000000002',100,'proposed','manual');
set session_replication_role=origin;
$q$);
select extensions.dblink_connect('san212c',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_exec('san212b',$q$set request.jwt.claims='{"sub":"a2129999-0000-0000-0000-000000000001","role":"authenticated"}'$q$);
-- A is an ingest in progress: it holds the payer row (the upsert) and will lock installments next.
select extensions.dblink_exec('san212a','begin');
select * from extensions.dblink('san212a',$q$select public.payer_account_upsert('20111111116',null,null,null)$q$) as t(id uuid);
-- B confirms a movement of the same payer: it locks the installment, then records the link.
select extensions.dblink_exec('san212b','set role authenticated');
select extensions.dblink_send_query('san212b',$q$select public.movement_confirm('42129999-0000-0000-0000-000000000001','212-race-confirm')$q$);
create function pg_temp.wait_done() returns boolean language plpgsql as $$
begin
  for n in 1..100 loop
    if extensions.dblink_is_busy('san212b') = 0 then return true; end if;
    perform pg_sleep(0.05);
  end loop;
  return false;
end $$;
select ok(pg_temp.wait_done(),'confirm is not blocked by the payer row lock held by an ingest');
select is((select result->>'status' from extensions.dblink_get_result('san212b',false) as t(result jsonb)),'confirmed','confirm completes');
select * from extensions.dblink_get_result('san212b',false) as t(result jsonb);
-- A now locks the installment B already released: no deadlock.
select lives_ok($$select * from extensions.dblink('san212a',$q$select 1 from public.installments where id='32129999-0000-0000-0000-000000000001' for update$q$) as t(x int)$$,'the ingest then locks installments without deadlock');
select extensions.dblink_exec('san212a','commit');
select is((select confirmed_count from public.payer_account_buyers where payer_account_id='52129999-0000-0000-0000-000000000001' and buyer_id='e2129999-0000-0000-0000-000000000001'),1,'link recorded');
-- Scenario 2: a link of the same payer and buyer written (uncommitted) by payer_link while a confirmation
-- learns the same link. The confirmation waits for the row, never deadlocks, and reinforces it.
select extensions.dblink_exec('san212c',$q$set request.jwt.claims='{"sub":"a2129999-0000-0000-0000-000000000002","role":"authenticated"}'$q$);
select extensions.dblink_exec('san212c','set role authenticated');
select extensions.dblink_exec('san212c','begin');
select * from extensions.dblink('san212c',$q$select public.payer_link('52129999-0000-0000-0000-000000000001','e2129999-0000-0000-0000-000000000002','212-race-link')$q$) as t(x text);
create temp table race_b_pid as select pid from extensions.dblink('san212b','select pg_backend_pid()') as t(pid int);
select extensions.dblink_send_query('san212b',$q$select public.movement_confirm('42129999-0000-0000-0000-000000000002','212-race-confirm-2')$q$);
create function pg_temp.wait_lock() returns boolean language plpgsql as $$
begin
  for n in 1..100 loop
    if exists (select 1 from pg_stat_activity where pid=(select pid from race_b_pid) and wait_event_type='Lock') then return true; end if;
    perform pg_sleep(0.05);
  end loop;
  return false;
end $$;
select ok(pg_temp.wait_lock(),'the confirmation waits for the uncommitted link row of payer_link');
select extensions.dblink_exec('san212c','commit');
select ok(pg_temp.wait_done(),'and completes once payer_link commits (no deadlock)');
select is((select result->>'status' from extensions.dblink_get_result('san212b',false) as t(result jsonb)),'confirmed','second confirmation completes');
select * from extensions.dblink_get_result('san212b',false) as t(result jsonb);
select is((select confirmed_count from public.payer_account_buyers where payer_account_id='52129999-0000-0000-0000-000000000001' and buyer_id='e2129999-0000-0000-0000-000000000002'),1,'link written by payer_link is reinforced by the confirmation');
select extensions.dblink_exec('san212c','reset role');
select extensions.dblink_exec('san212b','reset role');
select extensions.dblink_exec('san212a',$q$
set session_replication_role=replica;
delete from public.audit_log where request_id in ('212-race-confirm','212-race-confirm-2','212-race-link') or entity_id in ('42129999-0000-0000-0000-000000000001','42129999-0000-0000-0000-000000000002','52129999-0000-0000-0000-000000000001');
delete from public.payer_account_buyers where payer_account_id='52129999-0000-0000-0000-000000000001';
delete from public.payment_installments where payment_id in (select id from public.payments where received_movement_id in ('42129999-0000-0000-0000-000000000001','42129999-0000-0000-0000-000000000002'));
delete from public.movement_allocations where movement_id in ('42129999-0000-0000-0000-000000000001','42129999-0000-0000-0000-000000000002');
delete from public.payments where received_movement_id in ('42129999-0000-0000-0000-000000000001','42129999-0000-0000-0000-000000000002');
delete from public.received_movements where id in ('42129999-0000-0000-0000-000000000001','42129999-0000-0000-0000-000000000002');
delete from public.payer_accounts where id='52129999-0000-0000-0000-000000000001';
delete from public.installments where id in ('32129999-0000-0000-0000-000000000001','32129999-0000-0000-0000-000000000002');
delete from public.payment_plans where id in ('22129999-0000-0000-0000-000000000001','22129999-0000-0000-0000-000000000002');
delete from public.sales where id in ('12129999-0000-0000-0000-000000000001','12129999-0000-0000-0000-000000000002');
delete from public.bonds where id in ('f2129999-0000-0000-0000-000000000001','f2129999-0000-0000-0000-000000000002');
delete from public.buyers where id in ('e2129999-0000-0000-0000-000000000001','e2129999-0000-0000-0000-000000000002');
delete from public.collectors where id='d2129999-0000-0000-0000-000000000001';
delete from public.campaigns where id='c2129999-0000-0000-0000-000000000001';
delete from public.user_roles where user_id in ('b2129999-0000-0000-0000-000000000001','b2129999-0000-0000-0000-000000000002');
delete from public.profiles where id in ('b2129999-0000-0000-0000-000000000001','b2129999-0000-0000-0000-000000000002');
delete from auth.users where id in ('a2129999-0000-0000-0000-000000000001','a2129999-0000-0000-0000-000000000002');
set session_replication_role=origin;
$q$);
select ok(not exists (select 1 from public.payer_accounts where id='52129999-0000-0000-0000-000000000001'),'fixture cleaned');
select extensions.dblink_disconnect('san212a');
select extensions.dblink_disconnect('san212b');
select extensions.dblink_disconnect('san212c');
select * from finish();
rollback;
