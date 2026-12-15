begin;
select plan(17);
-- SAN-231: ingestion_event_dismiss takes a text request id (1..1000 chars, 22023) and keeps the reason in audit_log.reason.
insert into auth.users(id,email) values ('a2310000-0000-0000-0000-000000000001','san231-1@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values ('b2310000-0000-0000-0000-000000000001','a2310000-0000-0000-0000-000000000001','SAN231','san231-1@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b2310000-0000-0000-0000-000000000001',r.id from public.roles r where r.name='admin';
select is((public.movement_ingest('email','san231-a',100,'USD',now(),'instant','in',null,null,null,null,'{"k":1}','{}','authenticated','transfer',null,null,'san231-a-0')->>'failed') is null,true,'setup: event runs');
select is((select status from public.ingestion_events where source_ref='san231-a'),'failed','the event is failed');
create temp table ev231 as select id from public.ingestion_events where source_ref='san231-a';
grant select on ev231 to authenticated;

-- the signature: only the text overload exists
select has_function('public','ingestion_event_dismiss',array['uuid','text','text'],'text overload exists');
select hasnt_function('public','ingestion_event_dismiss',array['uuid','text','uuid'],'the uuid overload is gone');
select is((select count(*)::int from pg_proc where oid::regprocedure::text like 'ingestion_event_dismiss(%' or proname='ingestion_event_dismiss' and pronamespace='public'::regnamespace),1,'exactly one overload');
select ok(not has_function_privilege('anon','public.ingestion_event_dismiss(uuid,text,text)','execute') and has_function_privilege('authenticated','public.ingestion_event_dismiss(uuid,text,text)','execute'),'grants: authenticated only');

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a2310000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev231),'motivo','')$$,'22023','invalid request id','empty request id refused');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev231),'motivo','   ')$$,'22023','invalid request id','blank request id refused');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev231),'motivo',repeat('x',1001))$$,'22023','invalid request id','request id over 1000 refused');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev231),'motivo',' padded ')$$,'22023','invalid request id','untrimmed request id refused');
select is((select status from public.ingestion_events where source_ref='san231-a'),'failed','refusals leave the event failed');

-- a free-form text request id (not a uuid) works
select is((public.ingestion_event_dismiss((select id from pg_temp.ev231),'  Era un error del banco  ','req-san231-texto')->>'replay')::boolean,false,'dismissal with a text request id');
select is((public.ingestion_event_dismiss((select id from pg_temp.ev231),'otro motivo','req-san231-texto')->>'replay')::boolean,true,'same request id is an idempotent replay');
reset role;
select is((select count(*)::int from public.audit_log where action='ingestion.dismiss' and request_id='req-san231-texto'),1,'a replay writes no second audit row');
select is((select reason from public.audit_log where action='ingestion.dismiss' and request_id='req-san231-texto'),'Era un error del banco','the trimmed reason lands in audit_log.reason');
select ok((select not (new_value ? 'reason') from public.audit_log where action='ingestion.dismiss' and request_id='req-san231-texto'),'new_value no longer carries the reason');
select is((select status from public.ingestion_events where source_ref='san231-a'),'dismissed','status dismissed');
select * from finish();
rollback;
