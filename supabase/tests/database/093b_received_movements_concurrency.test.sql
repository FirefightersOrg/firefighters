begin;
select plan(2);
-- SAN-203 race, moved out of 093 (SAN-221): it commits rows through dblink, so it lives in a concurrency file
-- and cleans any leftover of a previous failed run before starting.
-- A real race: both writers reserve against the same movement, so the second must wait
-- for the first transaction and then reject the over-allocation.
create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('m203a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('m203b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_exec('m203a',$$set session_replication_role = replica; delete from public.movement_allocations where movement_id='72030000-0000-0000-0000-000000000001'; delete from public.received_movements where id='72030000-0000-0000-0000-000000000001'; set session_replication_role = origin$$);
select extensions.dblink_exec('m203a',$$insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values ('72030000-0000-0000-0000-000000000001','manual','san203-concurrency','cash',100,now(),'instant')$$);
select extensions.dblink_exec('m203a','begin');
select extensions.dblink_exec('m203a',$$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values ('72030000-0000-0000-0000-000000000001','not_applicable',70,'proposed','manual','first')$$);
create temp table m203_pid as select pid from extensions.dblink('m203b','select pg_backend_pid()') as q(pid int);
select extensions.dblink_send_query('m203b',$$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values ('72030000-0000-0000-0000-000000000001','not_applicable',70,'proposed','manual','second')$$);
create function pg_temp.m203_wait() returns boolean language plpgsql as $$
declare pid_b int; begin
 select pid into pid_b from m203_pid;
 for i in 1..200 loop
   if exists (select 1 from pg_stat_activity where pid=pid_b and wait_event_type='Lock') then return true; end if;
   perform pg_sleep(0.05);
 end loop;
 return false;
end $$;
select ok(pg_temp.m203_wait(),'concurrent reservation waits for movement lock');
select extensions.dblink_exec('m203a','commit');
select * from extensions.dblink_get_result('m203b',false) as q(result text);
select ok(extensions.dblink_error_message('m203b') like '%allocation exceeds movement%','second reservation is rejected after first commits');
select extensions.dblink_exec('m203a',$$set session_replication_role = replica; delete from public.movement_allocations where movement_id='72030000-0000-0000-0000-000000000001'; delete from public.received_movements where id='72030000-0000-0000-0000-000000000001'; set session_replication_role = origin$$);
select extensions.dblink_disconnect('m203a');
select extensions.dblink_disconnect('m203b');

select * from finish();
rollback;
