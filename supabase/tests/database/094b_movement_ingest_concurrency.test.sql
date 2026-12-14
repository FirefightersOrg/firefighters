begin;
select plan(3);
-- SAN-205 race, moved out of 094 (SAN-221): it commits rows through dblink, so it lives in a concurrency
-- file and cleans leftovers of a previous failed run before starting.
-- Independent transactions prove concurrent sources serialize on the operation key.
create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('m205a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('m205b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
-- SAN-221: clean any leftover of a previous failed run first.
select extensions.dblink_exec('m205a',$q$set session_replication_role = replica; delete from public.ingestion_events where source_ref in ('san205-race-a','san205-race-b'); delete from public.audit_log where request_id in ('san205-race-a','san205-race-b'); delete from public.received_movements where source_ref in ('san205-race-a','san205-race-b'); set session_replication_role = origin$q$);
select extensions.dblink_exec('m205a','begin');
select * from extensions.dblink('m205a',$q$select public.movement_ingest('email','san205-race-a',100,'ARS',now(),'instant','in','race205','BOMBEROS',null,null,'{}','{}','unverified','transfer',null,null,'san205-race-a')$q$) as q(result jsonb);
create temp table m205_pid as select pid from extensions.dblink('m205b','select pg_backend_pid()') as q(pid int);
select extensions.dblink_send_query('m205b',$q$select public.movement_ingest('bank_statement','san205-race-b',100,'ARS',now(),'instant','in','race205','BOMBEROS',null,null,'{}','{}','authenticated','transfer',null,null,'san205-race-b')$q$);
create function pg_temp.m205_wait() returns boolean language plpgsql as $$
declare pid_b int; begin
 select pid into pid_b from m205_pid;
 for i in 1..200 loop
   if exists (select 1 from pg_stat_activity where pid=pid_b and wait_event_type='Lock') then return true; end if;
   perform pg_sleep(0.05);
 end loop;
 return false;
end $$;
select ok(pg_temp.m205_wait(),'concurrent source waits for operation lock');
select extensions.dblink_exec('m205a','commit');
select is((result->>'created')::boolean,false,'second source corroborates') from extensions.dblink_get_result('m205b') as q(result jsonb);
select is((select count(*)::int from public.received_movements where source_ref in ('san205-race-a','san205-race-b')),1,'race produces one movement');
select extensions.dblink_exec('m205a',$q$set session_replication_role = replica; delete from public.ingestion_events where source_ref in ('san205-race-a','san205-race-b'); delete from public.audit_log where request_id in ('san205-race-a','san205-race-b'); delete from public.received_movements where source_ref in ('san205-race-a','san205-race-b'); set session_replication_role = origin$q$);
select extensions.dblink_disconnect('m205a');
select extensions.dblink_disconnect('m205b');
select * from finish();
rollback;
