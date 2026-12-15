begin;
select plan(4);
-- SAN-228: two simultaneous resends of a failed event never create two movements. The event row is locked FOR UPDATE
-- (before any movement), so the second resend waits and then sees the first one's result. Rows are committed through
-- dblink, so the file cleans its leftovers before and after.
create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('i228a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('i228b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_exec('i228a',$q$set session_replication_role = replica; delete from public.ingestion_events where source_ref = 'san228-race'; delete from public.audit_log where request_id like 'san228-race%'; delete from public.received_movements where source_ref = 'san228-race'; set session_replication_role = origin$q$);
-- the event fails first (committed)
select * from extensions.dblink('i228a',$q$select public.movement_ingest('email','san228-race',100,'ARS',now(),'instant','in',null,null,null,null,'{"k":1}','{}','bogus','transfer',null,null,'san228-race-0')::text$q$) as q(result text);
select is((select status from extensions.dblink('i228a',$q$select status from public.ingestion_events where source_ref='san228-race'$q$) as q(status text)),'failed','the event starts failed');
select extensions.dblink_exec('i228a','begin');
-- A holds the event row (it is in the window of a reprocess: it has locked the event and has not updated it yet).
select * from extensions.dblink('i228a',$q$select id from public.ingestion_events where source_ref='san228-race' for update$q$) as q(id uuid);
create temp table i228_pid as select pid from extensions.dblink('i228b','select pg_backend_pid()') as q(pid int);
select extensions.dblink_send_query('i228b',$q$select public.movement_ingest('email','san228-race',100,'ARS',now(),'instant','in',null,null,null,null,'{"k":1}','{}','authenticated','transfer',null,null,'san228-race-2')$q$);
create function pg_temp.i228_wait() returns boolean language plpgsql as $$
declare pid_b int; begin
 select pid into pid_b from i228_pid;
 for i in 1..200 loop
   if exists (select 1 from pg_stat_activity where pid=pid_b and wait_event_type='Lock') then return true; end if;
   perform pg_sleep(0.05);
 end loop;
 return false;
end $$;
select ok(pg_temp.i228_wait(),'the second resend waits while the first holds the event row');
-- A finishes its reprocess; the second resend must not have read the stale failed row.
select * from extensions.dblink('i228a',$q$select public.movement_ingest('email','san228-race',100,'ARS',now(),'instant','in',null,null,null,null,'{"k":1}','{}','authenticated','transfer',null,null,'san228-race-1')$q$) as q(result jsonb);
select extensions.dblink_exec('i228a','commit');
select is((result->>'replay')::boolean,true,'the second resend sees the processed event') from extensions.dblink_get_result('i228b') as q(result jsonb);
select is((select count(*)::int from extensions.dblink('i228a',$q$select id from public.received_movements where source_ref='san228-race'$q$) as q(id uuid)),1,'two resends produce one movement');
select extensions.dblink_exec('i228a',$q$set session_replication_role = replica; delete from public.ingestion_events where source_ref = 'san228-race'; delete from public.audit_log where request_id like 'san228-race%'; delete from public.received_movements where source_ref = 'san228-race'; set session_replication_role = origin$q$);
select extensions.dblink_disconnect('i228a');
select extensions.dblink_disconnect('i228b');
select * from finish();
rollback;
