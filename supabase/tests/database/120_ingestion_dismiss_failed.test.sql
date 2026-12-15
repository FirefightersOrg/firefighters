begin;
select plan(40);
-- SAN-229: the admin dismisses a failed automated event; a dismissed event is final and a resend of it creates nothing.
insert into auth.users(id,email) select ('a2290000-0000-0000-0000-00000000000' || n)::uuid, 'san229-' || n || '@example.com' from generate_series(1,2) n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2290000-0000-0000-0000-00000000000' || n)::uuid, ('a2290000-0000-0000-0000-00000000000' || n)::uuid, 'SAN229', 'san229-' || n || '@example.com', 'active' from generate_series(1,2) n;
insert into public.user_roles(user_id,role_id) select ('b2290000-0000-0000-0000-00000000000' || v.n)::uuid,r.id from (values (1,'admin'),(2,'operator')) v(n,name) join public.roles r on r.name=v.name;

create function pg_temp.ing(ref text, payload jsonb, verification text default 'authenticated', currency text default 'ARS', req text default null) returns jsonb
language sql as $$ select public.movement_ingest('email',ref,100,currency,now(),'instant','in',null,null,null,null,payload,'{}',verification,'transfer',null,null,coalesce(req,ref||'-'||md5(payload::text||coalesce(verification,'')||currency))) $$;

-- failed events: a (will be dismissed, with payer data in the payload), b (processed), c (failed, dismissed then resent with other content)
select is((pg_temp.ing('san229-a','{"k":1,"payer":{"tax_id":"20123456786"},"payer_cuil":"20123456786"}','bogus')->>'failed')::boolean,true,'a fails');
select is((pg_temp.ing('san229-b','{"k":1}')->>'created')::boolean,true,'b is processed');
select is((pg_temp.ing('san229-c','{"k":1}','authenticated','USD')->>'failed')::boolean,null,'c fails (USD)');
select is((select status from public.ingestion_events where source_ref='san229-c'),'failed','c is failed');

create temp table ev229 as select source_ref ref, id from public.ingestion_events;
grant select on ev229 to authenticated;
-- permissions and validation (authenticated)
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a2290000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),'sin arreglo',gen_random_uuid()::text)$$,'42501',null,'operator denied');
select set_config('request.jwt.claims','{"sub":"a2290000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),null,gen_random_uuid()::text)$$,'22023',null,'null reason refused');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),'   ',gen_random_uuid()::text)$$,'22023',null,'blank reason refused');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),repeat('x',501),gen_random_uuid()::text)$$,'22023',null,'reason over 500 refused');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),'ok',null)$$,'22023',null,'null request id refused');
select throws_ok($$select public.ingestion_event_dismiss(gen_random_uuid(),'ok',gen_random_uuid()::text)$$,'P0002',null,'unknown event');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-b'),'ok',gen_random_uuid()::text)$$,'55000',null,'a processed event cannot be dismissed');
select is((select status from public.ingestion_events where source_ref='san229-b'),'processed','processed event untouched');
select is((select count(*)::int from public.audit_log where action='ingestion.dismiss'),0,'refusals leave no audit');

-- the dismissal
select is((public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),'  El banco avisó que fue un error  ','11111111-1111-1111-1111-111111111111')->>'replay')::boolean,false,'dismissal done');
select is((select count(*)::int from public.ingestion_events_failed() f where f.event_id=(select id from pg_temp.ev229 where ref='san229-a')),0,'reader skips a dismissed event');
select is((select total_count from public.ingestion_events_failed() limit 1),1::bigint,'reader total counts only failed events (c)');
select is((public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),'otro motivo','11111111-1111-1111-1111-111111111111')->>'replay')::boolean,true,'same request id is a replay');
select throws_ok($$select public.ingestion_event_dismiss((select id from pg_temp.ev229 where ref='san229-a'),'otro','22222222-2222-2222-2222-222222222222')$$,'55000',null,'already dismissed, other request id: refused');
reset role;
select is((select status from public.ingestion_events where source_ref='san229-a'),'dismissed','status dismissed');
select is((select count(*)::int from public.audit_log where action='ingestion.dismiss' and request_id='11111111-1111-1111-1111-111111111111'),1,'one audit row for the request id');
select is((select reason from public.audit_log where action='ingestion.dismiss'),'El banco avisó que fue un error','audit keeps the trimmed reason');
select is((select old_value->>'error' from public.audit_log where action='ingestion.dismiss'),'invalid verification or collector','audit keeps the previous error');
select is((select actor_user_id from public.audit_log where action='ingestion.dismiss'),'b2290000-0000-0000-0000-000000000001'::uuid,'audit has the actor');
select ok((select not (coalesce(old_value::text,'')||coalesce(new_value::text,'') ~ '(payer|20123456786)') from public.audit_log where action='ingestion.dismiss'),'audit holds no payer data');
select ok((select not (payload ?| array['payer','payer_cuil','payer_cuit','payer_tax_id']) from public.ingestion_events where source_ref='san229-a'),'no payer keys on the dismissed event');

-- guard: only failed -> dismissed; dismissed is final
select throws_ok($$update public.ingestion_events set status='dismissed' where source_ref='san229-b'$$,'55000',null,'guard: processed cannot become dismissed');
select throws_ok($$update public.ingestion_events set status='failed' where source_ref='san229-a'$$,'55000',null,'guard: dismissed cannot go back');
select throws_ok($$update public.ingestion_events set status='received' where source_ref='san229-a'$$,'55000',null,'guard: dismissed cannot be reopened');
select throws_ok($$update public.ingestion_events set source_ref='x' where source_ref='san229-a'$$,'23001',null,'source_ref immutable');
select throws_ok($$update public.ingestion_events set received_at=now()-interval '1 day' where source_ref='san229-a'$$,'23001',null,'received_at immutable');

-- a resend of a dismissed event: replay, no movement, whatever the content (even one that would pass)
select is((pg_temp.ing('san229-a','{"k":1}','authenticated')->>'replay')::boolean,true,'resend of a dismissed event is a replay');
select is((pg_temp.ing('san229-a','{"k":99}','authenticated')->>'created')::boolean,false,'other content does not create either');
select is((select count(*)::int from public.received_movements where source_ref='san229-a'),0,'no movement for a dismissed event');
select is((select status from public.ingestion_events where source_ref='san229-a'),'dismissed','still dismissed');
select is((select count(*)::int from public.audit_log where action='ingestion.reprocess' and entity_id=(select id from pg_temp.ev229 where ref='san229-a')::text),0,'no reprocess audit for a dismissed event');

-- #255 follow-up: same request id, other content, after a failed reprocess
select is((pg_temp.ing('san229-c','{"k":2}','authenticated','USD',req=>'san229-c-r1')->>'failed')::boolean,null,'c reprocessed, fails again');
select is((pg_temp.ing('san229-c','{"k":2}','authenticated','USD',req=>'san229-c-r1')->>'replay')::boolean,true,'same request id and same content: replay');
select throws_ok($$select pg_temp.ing('san229-c','{"k":3}','authenticated','ARS',req=>'san229-c-r1')$$,'22023','request id reused with different content','same request id with other content is refused');
select is((select status from public.ingestion_events where source_ref='san229-c'),'failed','c stays failed after the refusal');
select is((pg_temp.ing('san229-c','{"k":3}','authenticated','ARS',req=>'san229-c-r2')->>'created')::boolean,true,'a new request id processes the corrected content');
select * from finish();
rollback;
