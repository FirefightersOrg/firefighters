begin;
select plan(54);
-- SAN-228: a failed automated event is reprocessed by a resend or by hand; processed and ignored events are unchanged.
insert into auth.users(id,email) select ('a2280000-0000-0000-0000-00000000000' || n)::uuid, 'san228-' || n || '@example.com' from generate_series(1,2) n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2280000-0000-0000-0000-00000000000' || n)::uuid, ('a2280000-0000-0000-0000-00000000000' || n)::uuid, 'SAN228', 'san228-' || n || '@example.com', 'active' from generate_series(1,2) n;
insert into public.user_roles(user_id,role_id) select ('b2280000-0000-0000-0000-00000000000' || v.n)::uuid,r.id from (values (1,'admin'),(2,'operator')) v(n,name) join public.roles r on r.name=v.name;

create function pg_temp.ing(ref text, payload jsonb, verification text default 'authenticated', currency text default 'ARS', direction text default 'in', op text default null, req text default null) returns jsonb
language sql as $$ select public.movement_ingest('email',ref,100,currency,now(),'instant',direction,op,case when op is not null then 'BOMBEROS' end,null,null,payload,'{}',verification,'transfer',null,null,coalesce(req,ref||'-'||md5(payload::text||coalesce(verification,'')||currency||direction))) $$;

-- 1. failed (invalid verification), payer keys never stored
select is((pg_temp.ing('san228-a','{"k":1,"payer":{"tax_id":"20123456786"},"payer_cuil":"20123456786"}','bogus')->>'failed')::boolean,true,'first delivery fails');
select is((select status from public.ingestion_events where source_ref='san228-a'),'failed','event is failed');
select is((select error from public.ingestion_events where source_ref='san228-a'),'invalid verification or collector','error stored');
select ok((select not (payload ?| array['payer','payer_cuil','payer_cuit','payer_tax_id']) from public.ingestion_events where source_ref='san228-a'),'payer keys not stored on a failed event');
create temp table h1 as select payload_hash from public.ingestion_events where source_ref='san228-a';

-- 2. same content resent, now valid: reprocessed
select is((pg_temp.ing('san228-a','{"k":1,"payer":{"tax_id":"20123456786"},"payer_cuil":"20123456786"}','authenticated',req=>'san228-a-r1')->>'created')::boolean,true,'same-content resend of a failed event creates the movement');
select is((select status from public.ingestion_events where source_ref='san228-a'),'processed','event processed');
select is((select movement_id from public.ingestion_events where source_ref='san228-a'),(select id from public.received_movements where source_ref='san228-a'),'event linked to the movement');
select is((select error from public.ingestion_events where source_ref='san228-a'),null,'error cleared');
select ok((select not (payload ?| array['payer','payer_cuil','payer_cuit','payer_tax_id']) from public.ingestion_events where source_ref='san228-a'),'payer keys not stored after reprocess');
select ok((select payer_account_id is not null from public.received_movements where source_ref='san228-a'),'payer account linked on a resend (original payload)');
select is((select count(*)::int from public.audit_log where action='ingestion.reprocess' and request_id='san228-a-r1'),1,'reprocess audited with request id');
select is((select old_value->>'payload_hash' from public.audit_log where action='ingestion.reprocess' and request_id='san228-a-r1'),(select payload_hash from h1),'audit keeps the previous hash');
select is((select old_value->>'error' from public.audit_log where action='ingestion.reprocess' and request_id='san228-a-r1'),'invalid verification or collector','audit keeps the previous error');
select is((select old_value->>'status' from public.audit_log where action='ingestion.reprocess' and request_id='san228-a-r1'),'failed','audit keeps the previous status');
select ok((select not (coalesce(old_value::text,'')||coalesce(new_value::text,'') ~ '(payer|20123456786)') from public.audit_log where action='ingestion.reprocess' and request_id='san228-a-r1'),'audit row holds no payer data');

-- 3. processed: identical resend is a replay, other content is refused
select is((pg_temp.ing('san228-a','{"k":1,"payer":{"tax_id":"20123456786"},"payer_cuil":"20123456786"}','authenticated',req=>'san228-a-r2')->>'replay')::boolean,true,'processed identical resend is a replay');
select throws_ok($$select pg_temp.ing('san228-a','{"k":2}')$$,'22023','source reference reused with different content','processed other content refused');
select is((select count(*)::int from public.audit_log where action='ingestion.reprocess' and entity_id=(select id::text from public.ingestion_events where source_ref='san228-a')),1,'replays add no reprocess audit');

-- 4. failed, resent with other content, passes
select is((pg_temp.ing('san228-b','{"k":1}','authenticated','USD')->>'created')::boolean,false,'USD does not create');
select is((select status from public.ingestion_events where source_ref='san228-b'),'failed','USD fails');
select is((pg_temp.ing('san228-b','{"k":2}','authenticated','ARS')->>'created')::boolean,true,'other content resend creates the movement');
select isnt((select payload_hash from public.ingestion_events where source_ref='san228-b'),(select encode(extensions.digest(convert_to('{"k": 1}','UTF8'),'sha256'),'hex')),'new hash stored');

-- 5. failed again stays failed with the new error; a retry with the same request id is a replay
select is((pg_temp.ing('san228-c','{"k":1}','bogus')->>'failed')::boolean,true,'c fails');
select is((pg_temp.ing('san228-c','{"k":2}','authenticated','USD',req=>'san228-c-r1')->>'created')::boolean,false,'c fails again');
select is((select error from public.ingestion_events where source_ref='san228-c'),'unsupported currency','new error stored');
select is((select status from public.ingestion_events where source_ref='san228-c'),'failed','still failed');
select is((pg_temp.ing('san228-c','{"k":2}','authenticated','USD',req=>'san228-c-r1')->>'replay')::boolean,true,'same request id is a replay');
select is((select count(*)::int from public.audit_log where action='ingestion.reprocess' and request_id='san228-c-r1'),1,'one audit row per request id');
select is((select count(*)::int from public.received_movements where source_ref='san228-c'),0,'no movement created');

-- 6. ignored is unchanged
select is((pg_temp.ing('san228-d','{"k":1}','authenticated','ARS','out')->>'created')::boolean,false,'out is ignored');
select throws_ok($$select pg_temp.ing('san228-d','{"k":2}','authenticated','ARS','out')$$,'22023','source reference reused with different content','ignored other content refused');

-- 7. guard
select throws_ok($$update public.ingestion_events set source_ref='x' where source_ref='san228-c'$$,'23001',null,'source_ref immutable even when failed');
select throws_ok($$update public.ingestion_events set received_at=now()-interval '1 day' where source_ref='san228-c'$$,'23001',null,'received_at immutable even when failed');
select throws_ok($$update public.ingestion_events set payload_hash=repeat('a',64) where source_ref='san228-a'$$,'23001',null,'hash immutable once processed');
select throws_ok($$update public.ingestion_events set payload_hash=repeat('a',64) where source_ref='san228-d'$$,'23001',null,'hash immutable when ignored');
select lives_ok($$update public.ingestion_events set payload_hash=repeat('a',64) where source_ref='san228-c'$$,'hash changes while failed');

-- 8. manual reprocess: failed by an invalid verification; the cause is fixed on the stored intake
select is((pg_temp.ing('san228-m','{"k":1,"payer":{"tax_id":"20123456786"}}','bogus')->>'failed')::boolean,true,'m fails');
select throws_ok($$select public.ingestion_event_reprocess((select id from public.ingestion_events where source_ref='san228-m'),'san228-m-r1')$$,'42501',null,'postgres has no profile: denied');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a2280000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select throws_ok($$select public.ingestion_event_reprocess((select id from public.ingestion_events where source_ref='san228-m'),'san228-m-r1')$$,'42501',null,'operator without ingestion.view denied');
select set_config('request.jwt.claims','{"sub":"a2280000-0000-0000-0000-000000000001","role":"authenticated"}',true);
reset role;
update public.ingestion_events set intake = jsonb_set(intake,'{verification}','"authenticated"') where source_ref='san228-m';
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a2280000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select throws_ok($$select public.ingestion_event_reprocess((select id from public.ingestion_events where source_ref='san228-m'),' ')$$,'22023',null,'blank request refused');
select is((public.ingestion_event_reprocess((select id from public.ingestion_events where source_ref='san228-m'),'san228-m-r1')->>'created')::boolean,true,'admin reprocesses by hand');
select is((public.ingestion_event_reprocess((select id from public.ingestion_events where source_ref='san228-m'),'san228-m-r1')->>'replay')::boolean,true,'same request id is a replay');
select throws_ok($$select public.ingestion_event_reprocess((select id from public.ingestion_events where source_ref='san228-m'),'san228-m-r2')$$,'55000',null,'a processed event is not reprocessed');
reset role;
select is((select status from public.ingestion_events where source_ref='san228-m'),'processed','manual: processed');
select is((select payload_hash from public.ingestion_events where source_ref='san228-m'),encode(extensions.digest(convert_to('{"k": 1, "payer": {"tax_id": "20123456786"}}','UTF8'),'sha256'),'hex'),'manual: original hash kept') ;
select ok((select payer_account_id is null from public.received_movements where source_ref='san228-m'),'manual: payer account not linked');
select ok((select not (payload ?| array['payer','payer_cuil','payer_cuit','payer_tax_id']) from public.ingestion_events where source_ref='san228-m'),'manual: no payer keys');
select is((select actor_user_id from public.audit_log where action='ingestion.reprocess_requested' and request_id='san228-m-r1'),'b2280000-0000-0000-0000-000000000001'::uuid,'manual request audited with the actor');
-- 9. the reader of the inbox: failed events only, no payer data, same permissions
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a2280000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select is((select count(*)::int from public.ingestion_events_failed() f where f.event_id=(select id from public.ingestion_events where source_ref='san228-c')),1,'reader lists a failed event');
select is((select count(*)::int from public.ingestion_events_failed() f where f.event_id=(select id from public.ingestion_events where source_ref='san228-a')),0,'reader skips a processed event');
select is((select can_reprocess from public.ingestion_events_failed() f where f.event_id=(select id from public.ingestion_events where source_ref='san228-c')),true,'the event has its intake');
select is((select count(*)::int from public.ingestion_events_failed() f where f::text ~* '(payer|20123456786)'),0,'reader returns no payer data');
select set_config('request.jwt.claims','{"sub":"a2280000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select throws_ok($$select * from public.ingestion_events_failed()$$,'42501',null,'operator denied');
reset role;
select ok(not has_function_privilege('anon','public.ingestion_event_reprocess(uuid,text)','execute') and not has_function_privilege('service_role','public.ingestion_event_reprocess(uuid,text)','execute') and has_function_privilege('authenticated','public.ingestion_event_reprocess(uuid,text)','execute'),'grants');
select * from finish();
rollback;
