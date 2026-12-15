begin;
select plan(5);
-- SAN-229: a dismissal racing a source resend of the same failed event: exactly one wins and nothing is duplicated. The
-- event row is locked FOR UPDATE by both, so they run one after the other. Committed through dblink (style of 118b).
create extension if not exists dblink with schema extensions;
select extensions.dblink_connect('d229a',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_connect('d229b',format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()));
select extensions.dblink_exec('d229a',$q$set session_replication_role = replica; delete from public.ingestion_events where source_ref = 'san229-race'; delete from public.audit_log where request_id like 'san229-race%' or action = 'ingestion.dismiss' and new_value->>'source_ref' = 'san229-race'; delete from public.received_movements where source_ref = 'san229-race'; set session_replication_role = origin$q$);
select extensions.dblink_exec('d229a',$q$insert into auth.users(id,email) values ('a2290000-0000-0000-0000-000000000009','san229-race@example.com') on conflict do nothing; insert into public.profiles(id,auth_user_id,full_name,email,status) values ('b2290000-0000-0000-0000-000000000009','a2290000-0000-0000-0000-000000000009','SAN229','san229-race@example.com','active') on conflict do nothing; insert into public.user_roles(user_id,role_id) select 'b2290000-0000-0000-0000-000000000009',id from public.roles where name='admin' on conflict do nothing$q$);
select * from extensions.dblink('d229a',$q$select public.movement_ingest('email','san229-race',100,'ARS',now(),'instant','in',null,null,null,null,'{"k":1}','{}','bogus','transfer',null,null,'san229-race-0')::text$q$) as q(result text);
select is((select status from extensions.dblink('d229a',$q$select status from public.ingestion_events where source_ref='san229-race'$q$) as q(status text)),'failed','the event starts failed');
-- A runs the real dismissal (as the admin) in an open transaction: it holds the event row until it commits.
select extensions.dblink_exec('d229a','begin');
select extensions.dblink_exec('d229a','set local role authenticated');
select * from extensions.dblink('d229a',$q$select set_config('request.jwt.claims','{"sub":"a2290000-0000-0000-0000-000000000009","role":"authenticated"}',true)$q$) as q(c text);
select * from extensions.dblink('d229a',$q$select public.ingestion_event_dismiss((select id from public.ingestion_events where source_ref='san229-race'),'no se arregla','22222222-2222-2222-2222-222222222229')::text$q$) as q(r text);
create temp table d229_pid as select pid from extensions.dblink('d229b','select pg_backend_pid()') as q(pid int);
select extensions.dblink_send_query('d229b',$q$select public.movement_ingest('email','san229-race',100,'ARS',now(),'instant','in',null,null,null,null,'{"k":1}','{}','authenticated','transfer',null,null,'san229-race-2')$q$);
create function pg_temp.d229_wait() returns boolean language plpgsql as $$
declare pid_b int; begin
 select pid into pid_b from d229_pid;
 for i in 1..200 loop
   if exists (select 1 from pg_stat_activity where pid=pid_b and wait_event_type='Lock') then return true; end if;
   perform pg_sleep(0.05);
 end loop;
 return false;
end $$;
select ok(pg_temp.d229_wait(),'the resend waits while the dismissal holds the event row');
-- A commits the dismissal; the resend must see `dismissed`, not the stale failed row.
select extensions.dblink_exec('d229a','commit');
select is((select status from extensions.dblink('d229a',$q$select status from public.ingestion_events where source_ref='san229-race'$q$) as q(status text)),'dismissed','the dismissal won');
select is((result->>'replay')::boolean and not (result->>'created')::boolean,true,'the resend is a replay: it did not read the stale failed row') from extensions.dblink_get_result('d229b') as q(result jsonb);
select is((select count(*)::int from extensions.dblink('d229a',$q$select id from public.received_movements where source_ref='san229-race'$q$) as q(id uuid)),0,'no movement was created');
select extensions.dblink_exec('d229a',$q$set session_replication_role = replica; delete from public.ingestion_events where source_ref = 'san229-race'; delete from public.audit_log where request_id like 'san229-race%' or request_id = '22222222-2222-2222-2222-222222222229'; delete from public.received_movements where source_ref = 'san229-race'; set session_replication_role = origin$q$);
select extensions.dblink_exec('d229a',$q$set session_replication_role = replica; delete from public.user_roles where user_id='b2290000-0000-0000-0000-000000000009'; delete from public.profiles where id='b2290000-0000-0000-0000-000000000009'; delete from auth.users where id='a2290000-0000-0000-0000-000000000009'$q$);
select extensions.dblink_disconnect('d229a');
select extensions.dblink_disconnect('d229b');
select * from finish();
rollback;
