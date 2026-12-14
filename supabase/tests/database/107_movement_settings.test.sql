-- SAN-217 (S1-16): movement settings (thresholds and windows), audited, one row, wired to the claim window.
begin;
select plan(103);
insert into auth.users(id,email) select ('a2170000-0000-0000-0000-00000000000'||n)::uuid,'san217-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2170000-0000-0000-0000-00000000000'||n)::uuid,('a2170000-0000-0000-0000-00000000000'||n)::uuid,'SAN217','san217-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2170000-0000-0000-0000-00000000000'||v.n)::uuid,r.id from (values(1,'admin'),(2,'treasurer'),(3,'collector'),(4,'operator'))v(n,name) join public.roles r on r.name=v.name;
create function pg_temp.act(int) returns text language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2170000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant execute on function pg_temp.act(int) to authenticated, anon;

-- Structure, defaults, grants.
select is((select count(*) from public.movement_settings),1::bigint,'one seeded row');
select is((select row(claim_expiry_days,cash_max_days_without_settlement,match_window_hours,amount_tolerance) from public.movement_settings)::text,row(7,30,24,0.00::numeric(12,2))::text,'defaults keep the current behaviour');
select throws_ok($$insert into public.movement_settings(id) values (false)$$,'23514',null,'the id must be true');
select throws_ok($$insert into public.movement_settings(id) values (true)$$,'23505',null,'a second row is impossible');
select throws_ok($$delete from public.movement_settings$$,'23001',null,'delete forbidden');
select throws_ok($$truncate public.movement_settings$$,'23001',null,'truncate forbidden');
select throws_ok($$update public.movement_settings set claim_expiry_days = 0$$,'23514',null,'claim expiry below 1 rejected');
select throws_ok($$update public.movement_settings set cash_max_days_without_settlement = 366$$,'23514',null,'cash days above 365 rejected');
select throws_ok($$update public.movement_settings set match_window_hours = 169$$,'23514',null,'window above 168 hours rejected');
select throws_ok($$update public.movement_settings set amount_tolerance = -1$$,'23514',null,'negative tolerance rejected');
select throws_ok($$update public.movement_settings set created_at = now() - interval '1 day'$$,null,null,'created_at is immutable');
select ok((select relrowsecurity from pg_class where oid='public.movement_settings'::regclass),'RLS enabled');
select is(public.movement_claim_window(),interval '24 hours','claim window defaults to 24 hours');
select is(public.movement_claim_expiry_days(),7,'claim expiry reader');
select is(public.movement_amount_tolerance(),0.00::numeric,'tolerance reader');
select is((select count(*) from pg_proc p where p.pronamespace='public'::regnamespace and p.proname in ('movement_claim_window','movement_claim_expiry_days','movement_amount_tolerance','movement_settings_get','movement_settings_update') and p.prosecdef and p.proconfig @> array['search_path=""']),5::bigint,'all functions security definer with empty search_path');
select ok(not has_function_privilege('anon','public.movement_settings_get()','execute') and not has_function_privilege('anon','public.movement_settings_update(integer,integer,integer,numeric,text,text)','execute'),'anon cannot execute');
select ok(has_function_privilege('authenticated','public.movement_settings_get()','execute') and has_function_privilege('authenticated','public.movement_settings_update(integer,integer,integer,numeric,text,text)','execute'),'authenticated can execute the RPCs');
select ok(not has_function_privilege('authenticated','public.movement_claim_window()','execute') and not has_function_privilege('service_role','public.movement_claim_window()','execute') and not has_function_privilege('authenticated','public.movement_claim_expiry_days()','execute') and not has_function_privilege('authenticated','public.movement_amount_tolerance()','execute'),'internal readers are not executable by API roles');
select ok(not has_table_privilege('anon','public.movement_settings','select') and not has_table_privilege('authenticated','public.movement_settings','insert') and not has_table_privilege('authenticated','public.movement_settings','update') and not has_table_privilege('service_role','public.movement_settings','update'),'table is read-only for API roles');

-- Permissions.
set local role anon;
select throws_ok($$select public.movement_settings_get()$$,'42501',null,'anon cannot read');
select throws_ok($$select public.movement_settings_update(5,20,12,0,'Motivo','r-anon')$$,'42501',null,'anon cannot update');
reset role;
select pg_temp.act(3); set local role authenticated;
select throws_ok($$select public.movement_settings_get()$$,'42501',null,'collector cannot read');
select throws_ok($$select public.movement_settings_update(5,20,12,0,'Motivo','r-col')$$,'42501',null,'collector cannot update');
select is((select count(*) from public.movement_settings),0::bigint,'collector sees no row through RLS');
reset role;
select pg_temp.act(2); set local role authenticated;
select is((public.movement_settings_get())->>'match_window_hours','24','treasurer (movement.view) can read');
select throws_ok($$select public.movement_settings_update(5,20,12,0,'Motivo','r-tre')$$,'42501',null,'treasurer cannot update');
select is((select count(*) from public.movement_settings),1::bigint,'treasurer reads the row');
reset role;
select pg_temp.act(4); set local role authenticated;
select throws_ok($$select public.movement_settings_update(5,20,12,0,'Motivo','r-op')$$,'42501',null,'operator cannot update');
reset role;

-- Admin updates: validation, audit, idempotency.
select pg_temp.act(1); set local role authenticated;
select throws_ok($$select public.movement_settings_update(0,20,12,0,'Motivo','r-v1')$$,'22023',null,'expiry 0 rejected');
select throws_ok($$select public.movement_settings_update(5,366,12,0,'Motivo','r-v2')$$,'22023',null,'cash days 366 rejected');
select throws_ok($$select public.movement_settings_update(5,20,0,0,'Motivo','r-v3')$$,'22023',null,'window 0 rejected');
select throws_ok($$select public.movement_settings_update(5,20,12,0.005,'Motivo','r-v4')$$,'22023',null,'sub-cent tolerance rejected');
select throws_ok($$select public.movement_settings_update(5,20,12,101,'Motivo','r-v5')$$,'22023',null,'tolerance above 100 rejected');
select throws_ok($$select public.movement_settings_update(null,20,12,0,'Motivo','r-v6')$$,'22023',null,'null value rejected');
select throws_ok($$select public.movement_settings_update(5,20,12,0,'Motivo',' ')$$,'22023',null,'blank request id rejected');
select throws_ok($$select public.movement_settings_update(5,20,12,0,null,'r-n1')$$,'22023',null,'missing reason rejected');
select throws_ok($$select public.movement_settings_update(5,20,12,0,'',  'r-n2')$$,'22023',null,'empty reason rejected');
select throws_ok($$select public.movement_settings_update(5,20,12,0,E'  \n\t ','r-n3')$$,'22023',null,'whitespace reason rejected');
select throws_ok($$select public.movement_settings_update(5,20,12,0,repeat('x',1001),'r-n4')$$,'22023',null,'reason over 1000 characters rejected');
select is((select count(*) from public.audit_log where action='movement_settings.update'),0::bigint,'rejected calls leave no audit row');
select is((public.movement_settings_update(5,20,2,0.50,'Prueba','r-ok'))->>'match_window_hours','2','admin updates');
reset role;
select is((select row(claim_expiry_days,cash_max_days_without_settlement,match_window_hours,amount_tolerance,updated_by) from public.movement_settings)::text,row(5,20,2,0.50::numeric(12,2),'b2170000-0000-0000-0000-000000000001'::uuid)::text,'values and actor stored');
select ok((select old_value->>'match_window_hours'='24' and new_value->>'match_window_hours'='2' and reason='Prueba' and actor_user_id='b2170000-0000-0000-0000-000000000001' from public.audit_log where action='movement_settings.update' and request_id='r-ok'),'audit row with old, new, reason, actor and request id');
select pg_temp.act(1); set local role authenticated;
select is((public.movement_settings_update(9,9,9,9,'Motivo','r-ok'))->>'match_window_hours','2','replay returns the first result');
reset role;
select is((select count(*) from public.audit_log where action='movement_settings.update' and request_id='r-ok'),1::bigint,'replay writes no second audit row');
select is((select claim_expiry_days from public.movement_settings),5,'replay changes nothing');
select is(public.movement_claim_window(),interval '2 hours','claim window follows the setting');

-- The claim match follows the window: a movement 3 hours before the claimed time.
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values('c2170000-0000-0000-0000-000000000001','SAN217',300,6,50,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id='c2170000-0000-0000-0000-000000000001';
insert into public.collectors(id,display_name,user_profile_id) values('d2170000-0000-0000-0000-000000000001','SAN217','b2170000-0000-0000-0000-000000000003');
insert into public.buyers(id,type,first_name) values('e2170000-0000-0000-0000-000000000001','individual','SAN217');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values('f2170000-0000-0000-0000-000000000001','c2170000-0000-0000-0000-000000000001','simple','printed',1,300,'available');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values('c2170000-0000-0000-0000-000000000001','f2170000-0000-0000-0000-000000000001',1,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values('a3170000-0000-0000-0000-000000000001','c2170000-0000-0000-0000-000000000001','f2170000-0000-0000-0000-000000000001','e2170000-0000-0000-0000-000000000001','d2170000-0000-0000-0000-000000000001','installments',300,'b2170000-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values('a4170000-0000-0000-0000-000000000001','a3170000-0000-0000-0000-000000000001',6,300);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) select ('a5170000-0000-0000-0000-00000000000'||n)::uuid,'a4170000-0000-0000-0000-000000000001',n,date '2026-01-01'+n*30,50 from generate_series(1,6)n;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('a6170000-0000-0000-0000-000000000001','manual','san217-w','transfer',50,now()-interval '3 hours','instant');
select pg_temp.act(3); set local role authenticated;
select is(public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000001","amount":50}]'::jsonb,null,50,now(),'claim-narrow')->>'status','open','2 hour window: a movement 3 hours away does not match');
reset role;
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.movement_settings_update(5,20,6,0.50,'Motivo','r-wide')$$,'admin widens the window to 6 hours');
reset role;
select pg_temp.act(3); set local role authenticated;
select is(public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000002","amount":50}]'::jsonb,null,50,now(),'claim-wide')->>'status','matched','6 hour window: the same movement matches');
reset role;

-- Cash ageing limit follows the setting (was an immutable 30).
select is((select provolatile::text from pg_proc where oid='public.movement_cash_overdue_days()'::regprocedure),'s','cash overdue days is stable now');
select ok(not has_function_privilege('authenticated','public.movement_cash_overdue_days()','execute') and not has_function_privilege('anon','public.movement_cash_overdue_days()','execute') and not has_function_privilege('service_role','public.movement_cash_overdue_days()','execute'),'cash overdue days has no grants');
select is(public.movement_cash_overdue_days(),20,'cash overdue days reads the setting (20 after the first update)');
insert into public.received_movements(id,campaign_id,source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision,collector_id,custody)
values('a6170000-0000-0000-0000-000000000009','c2170000-0000-0000-0000-000000000001','collector_cash','san217-old','cash',10,now()-interval '12 days',now()-interval '10 days','date_only','d2170000-0000-0000-0000-000000000001','collector');
select pg_temp.act(2); set local role authenticated;
select is((select overdue from public.movement_cash_in_custody('c2170000-0000-0000-0000-000000000001') where movement_id='a6170000-0000-0000-0000-000000000009'),false,'10 days held is not overdue with a 20 day limit');
reset role;
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.movement_settings_update(5,5,6,0.50,'Cash limit','r-cash5')$$,'admin sets the cash limit to 5 days');
reset role;
select pg_temp.act(2); set local role authenticated;
select is((select overdue from public.movement_cash_in_custody('c2170000-0000-0000-0000-000000000001') where movement_id='a6170000-0000-0000-0000-000000000009'),true,'movement_cash_in_custody: 10 days held is overdue with a 5 day limit');
reset role;
select pg_temp.act(3); set local role authenticated;
select is((select overdue from public.portal_my_cash_in_custody() where movement_id='a6170000-0000-0000-0000-000000000009'),true,'portal_my_cash_in_custody follows the setting');
reset role;
select is((select overdue from public.movement_cash_custody_rows() where movement_id='a6170000-0000-0000-0000-000000000009'),true,'custody rows follow the setting');

-- movement_claim_submit validates against other reservations (same number as the portal path).
select pg_temp.act(3); set local role authenticated;
select throws_ok($$select public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000001","amount":50}]'::jsonb,'OVERRES1',null,null,'claim-over-open')$$,'23514',null,'an open claim already reserves the installment');
select throws_ok($$select public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000002","amount":50}]'::jsonb,'OVERRES2',null,null,'claim-over-matched')$$,'23514',null,'a matched claim (proposed allocation) already reserves the installment');
select is(public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000003","amount":30}]'::jsonb,'PART1',null,null,'claim-part1')->>'status','open','a partial claim fits');
select throws_ok($$select public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000003","amount":30}]'::jsonb,'PART2',null,null,'claim-part2')$$,'23514',null,'the remainder (20) does not fit another 30');
select is(public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000003","amount":20}]'::jsonb,'PART3',null,null,'claim-part3')->>'status','open','the exact remainder fits');
select is(public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000003","amount":20}]'::jsonb,'PART3',null,null,'claim-part3')->>'replay','true','a replay is not re-validated against its own reservation');
reset role;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,collector_id) values('a6170000-0000-0000-0000-000000000002','manual','san217-prop','transfer',50,now()-interval '30 days','instant','d2170000-0000-0000-0000-000000000001');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by)
values('a6170000-0000-0000-0000-000000000002','installment','a3170000-0000-0000-0000-000000000001','a5170000-0000-0000-0000-000000000004','a4170000-0000-0000-0000-000000000001',50,'proposed','manual','b2170000-0000-0000-0000-000000000001');
select pg_temp.act(3); set local role authenticated;
select throws_ok($$select public.movement_claim_submit('a3170000-0000-0000-0000-000000000001','[{"installment_id":"a5170000-0000-0000-0000-000000000004","amount":50}]'::jsonb,'OVERRES4',null,null,'claim-over-proposal')$$,'23514',null,'a live proposed allocation (cash or manual) reserves the installment');
reset role;
select is((select count(*) from public.movement_claims where request_id in ('claim-over-open','claim-over-matched','claim-part2','claim-over-proposal')),0::bigint,'rejected claims leave no row');

-- portal_transfer_claim_submit without its own capacity pre-check: movement_claim_submit decides, with the carve-out.
reset role;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account)
values('a6170000-0000-0000-0000-000000000003','manual','san217-pn','transfer',50,now(),'instant','PORTALNOTICE','BOMBEROS');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by)
values('a6170000-0000-0000-0000-000000000003','installment','a3170000-0000-0000-0000-000000000001','a5170000-0000-0000-0000-000000000005','a4170000-0000-0000-0000-000000000001',50,'proposed','manual','b2170000-0000-0000-0000-000000000001');
select pg_temp.act(3); set local role authenticated;
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000001',50,'[{"installment_id":"a5170000-0000-0000-0000-000000000005","amount_applied":50}]'::jsonb,'PORTALNOTICE',null,'pn-already')->>'status','matched','a portal notice for a movement already proposed to the installment is accepted');
reset role;
select is((select match_note from public.movement_claims where request_id='pn-already'),'already_allocated','the notice ends already_allocated');
select is((select count(*) from public.movement_allocations where movement_id='a6170000-0000-0000-0000-000000000003'),1::bigint,'exactly one allocation, nothing duplicated');
select pg_temp.act(3); set local role authenticated;
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000001',20,'[{"installment_id":"a5170000-0000-0000-0000-000000000003","amount_applied":20}]'::jsonb,'PORTALOVER',null,'pn-over')$$,'23514','payment applications exceed installment amount','a portal notice over the capacity reserved by another claim is still refused with the same message');
reset role;

-- The carve-out of movement_claim_submit gives back only what the matcher keeps: a UNIQUE movement with the operation number and
-- the claimed amount, whose live allocations are all on this sale, and only its proposals on the claimed installment.
reset role;
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values('f2170000-0000-0000-0000-000000000002','c2170000-0000-0000-0000-000000000001','simple','printed',1,300,'available');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values('c2170000-0000-0000-0000-000000000001','f2170000-0000-0000-0000-000000000002',2,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values('a3170000-0000-0000-0000-000000000002','c2170000-0000-0000-0000-000000000001','f2170000-0000-0000-0000-000000000002','e2170000-0000-0000-0000-000000000001','d2170000-0000-0000-0000-000000000001','installments',300,'b2170000-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values('a4170000-0000-0000-0000-000000000002','a3170000-0000-0000-0000-000000000002',6,300);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) select ('a5170000-0000-0000-0000-00000000010'||n)::uuid,'a4170000-0000-0000-0000-000000000002',n,date '2026-01-01'+n*30,50 from generate_series(1,6)n;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values
 ('a6170000-0000-0000-0000-000000000011','manual','san217-cv1','transfer',50,now(),'instant','CARVE1','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000012','manual','san217-cv2a','transfer',50,now(),'instant','CARVE2','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000013','manual','san217-cv2b','transfer',50,now(),'instant','CARVE2','ALIAS'),
 ('a6170000-0000-0000-0000-000000000014','manual','san217-cv3','transfer',50,now(),'instant','CARVE3','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000015','manual','san217-occ3','transfer',50,now(),'instant','OCC3','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000016','manual','san217-cv4','transfer',50,now(),'instant','CARVE4','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000017','manual','san217-occ5','transfer',50,now(),'instant','OCC5','BOMBEROS');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by) values
 ('a6170000-0000-0000-0000-000000000011','installment','a3170000-0000-0000-0000-000000000002','a5170000-0000-0000-0000-000000000101',  'a4170000-0000-0000-0000-000000000002',50,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000012','installment','a3170000-0000-0000-0000-000000000002','a5170000-0000-0000-0000-000000000102','a4170000-0000-0000-0000-000000000002',50,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000014','installment','a3170000-0000-0000-0000-000000000001','a5170000-0000-0000-0000-000000000006','a4170000-0000-0000-0000-000000000001',50,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000015','installment','a3170000-0000-0000-0000-000000000002','a5170000-0000-0000-0000-000000000103','a4170000-0000-0000-0000-000000000002',50,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000016','installment','a3170000-0000-0000-0000-000000000002','a5170000-0000-0000-0000-000000000104','a4170000-0000-0000-0000-000000000002',50,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000017','installment','a3170000-0000-0000-0000-000000000002','a5170000-0000-0000-0000-000000000105','a4170000-0000-0000-0000-000000000002',50,'proposed','manual','b2170000-0000-0000-0000-000000000001');
select pg_temp.act(3); set local role authenticated;
-- (a) a different amount: the matcher would not use the movement, so its proposal is not given back (installment occupied)
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000002',30,'[{"installment_id":"a5170000-0000-0000-0000-000000000101","amount_applied":30}]'::jsonb,'CARVE1',null,'cv-a')$$,'23514','payment applications exceed installment amount','different amount than the movement: refused, nothing over-reserved');
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000002',50,'[{"installment_id":"a5170000-0000-0000-0000-000000000101","amount_applied":50}]'::jsonb,'CARVE1',null,'cv-a-ok')->>'status','matched','the same amount as the movement is accepted (already allocated)');
-- (b) two movements with the same operation number: ambiguous, no carve-out
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000002',50,'[{"installment_id":"a5170000-0000-0000-0000-000000000102","amount_applied":50}]'::jsonb,'CARVE2',null,'cv-b')$$,'23514',null,'two candidates with the operation number: no carve-out');
-- (c) the candidate is proposed to ANOTHER sale
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000002',50,'[{"installment_id":"a5170000-0000-0000-0000-000000000103","amount_applied":50}]'::jsonb,'CARVE3',null,'cv-c')$$,'23514',null,'candidate proposed to another sale: no carve-out while this installment is occupied');
-- (c2) the candidate is proposed to ANOTHER installment of this sale, the claimed one is occupied by another movement
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000002',50,'[{"installment_id":"a5170000-0000-0000-0000-000000000105","amount_applied":50}]'::jsonb,'CARVE4',null,'cv-c2')$$,'23514',null,'candidate proposed to another installment: only proposals on the claimed installment are given back');
reset role;
select is((select count(*) from public.movement_claims where request_id in ('cv-a','cv-b','cv-c','cv-c2')),0::bigint,'refused notices leave no claim');
select is((select match_note from public.movement_claims where request_id='cv-a-ok'),'already_allocated','the accepted notice ends already_allocated');
select is((select count(*) from public.movement_allocations where movement_id='a6170000-0000-0000-0000-000000000011'),1::bigint,'and the movement keeps exactly one allocation');

-- Carve-out guard and post-condition: no live claim on the candidate, and the claim must end already_allocated.
reset role;
insert into auth.users(id,email) values('a2170000-0000-0000-0000-000000000005','san217-5@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values('b2170000-0000-0000-0000-000000000005','a2170000-0000-0000-0000-000000000005','SAN217','san217-5@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b2170000-0000-0000-0000-000000000005',id from public.roles where name='collector';
insert into public.collectors(id,display_name,user_profile_id) values('d2170000-0000-0000-0000-000000000002','SAN217 B','b2170000-0000-0000-0000-000000000005');
create function pg_temp.mk(n int, col text, amount numeric) returns void language plpgsql as $$
declare bid uuid := ('f2170000-0000-0000-0000-00000000030'||n)::uuid; sid uuid := ('a3170000-0000-0000-0000-00000000030'||n)::uuid; pid uuid := ('a4170000-0000-0000-0000-00000000030'||n)::uuid;
begin
  insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(bid,'c2170000-0000-0000-0000-000000000001','simple','printed',1,300,'available');
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values('c2170000-0000-0000-0000-000000000001',bid,30+n,'base');
  insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(sid,'c2170000-0000-0000-0000-000000000001',bid,'e2170000-0000-0000-0000-000000000001',col::uuid,'installments',amount*6,'b2170000-0000-0000-0000-000000000001');
  insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pid,sid,6,amount*6);
  insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) select ('a5170000-0000-0000-0000-00000000'||(case n when 1 then '30' when 2 then '32' else '33' end)||'0'||g)::uuid,pid,g,date '2026-01-01'+g*30,amount from generate_series(1,6) g;
end $$;
-- sale 301: collector A, installments of 77; sale 302: collector B; sale 303: collector A, installments of 50
select pg_temp.mk(1,'d2170000-0000-0000-0000-000000000001',77);
select pg_temp.mk(2,'d2170000-0000-0000-0000-000000000002',77);
select pg_temp.mk(3,'d2170000-0000-0000-0000-000000000001',50);
create function pg_temp.room(g text) returns numeric language sql stable as $$ select public.movement_installment_open(('a5170000-0000-0000-0000-00000000'||$1)::uuid) - public.portal_installment_claimed(('a5170000-0000-0000-0000-00000000'||$1)::uuid) $$;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values
 ('a6170000-0000-0000-0000-000000000021','manual','san217-y1','transfer',77,now(),'instant','OPY1','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000022','manual','san217-y2','transfer',154,now(),'instant','OPY2','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000023','manual','san217-y3','transfer',77,now(),'instant','OPY3','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000024','manual','san217-y4','transfer',71,now(),'instant','OPY4','BOMBEROS');
-- Two collectors: B's claim matches OPY3, which holds a kept manual proposal of A's sale.
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by) values
 ('a6170000-0000-0000-0000-000000000023','installment','a3170000-0000-0000-0000-000000000301','a5170000-0000-0000-0000-000000003004','a4170000-0000-0000-0000-000000000301',77,'proposed','manual','b2170000-0000-0000-0000-000000000001');
select pg_temp.act(5); set local role authenticated;
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000302',77,'[{"installment_id":"a5170000-0000-0000-0000-000000003201","amount_applied":77}]'::jsonb,'OPY3',null,'y-b')->>'status','matched','collector B notifies OPY3 (the manual proposal of A stays)');
select pg_temp.act(3);
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000301',77,'[{"installment_id":"a5170000-0000-0000-0000-000000003004","amount_applied":77}]'::jsonb,'OPY3',null,'y-a')$$,'23514','payment applications exceed installment amount','another collector has a live claim on the movement: no carve-out, refused');
-- a window claim matches OPY1 and proposes; the same collector then notifies OPY1 by number
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000301',77,'[{"installment_id":"a5170000-0000-0000-0000-000000003001","amount_applied":77}]'::jsonb,null,now(),'y1-window')->>'status','matched','a notice without number (amount and time) matches OPY1 and proposes');
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000301',77,'[{"installment_id":"a5170000-0000-0000-0000-000000003001","amount_applied":77}]'::jsonb,'OPY1',null,'y1-number')$$,'23514','payment applications exceed installment amount','the same collector then notifies OPY1 by number: refused, not stacked');
-- multi-installment variant
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000301',154,'[{"installment_id":"a5170000-0000-0000-0000-000000003002","amount_applied":77},{"installment_id":"a5170000-0000-0000-0000-000000003003","amount_applied":77}]'::jsonb,null,now(),'y2-window')->>'status','matched','a window notice of two installments matches OPY2');
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000301',154,'[{"installment_id":"a5170000-0000-0000-0000-000000003002","amount_applied":77},{"installment_id":"a5170000-0000-0000-0000-000000003003","amount_applied":77}]'::jsonb,'OPY2',null,'y2-number')$$,'23514',null,'the number notice of the same two installments is refused');
-- direct RPC without claimed amount
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000301',71,'[{"installment_id":"a5170000-0000-0000-0000-000000003005","amount_applied":71}]'::jsonb,null,now(),'y4-window')->>'status','matched','a window notice matches OPY4');
select throws_ok($$select public.movement_claim_submit('a3170000-0000-0000-0000-000000000301','[{"installment_id":"a5170000-0000-0000-0000-000000003005","amount":71}]'::jsonb,'OPY4',null,null,'y4-direct')$$,'23514','payment applications exceed installment amount','direct call with no claimed amount: refused too');
reset role;
select is((select count(*) from public.movement_claims where request_id in ('y-a','y1-number','y2-number','y4-direct')),0::bigint,'no refused claim left a row');
select is((select status||'/'||match_note from public.movement_claims where request_id='y1-window'),'matched/proposed','the window claim is intact');
select ok(pg_temp.room('3001') = 0 and pg_temp.room('3002') = 0 and pg_temp.room('3003') = 0 and pg_temp.room('3004') = 0 and pg_temp.room('3005') = 6,'capacity is exactly used, never below 0, on every installment');

-- The other-sale guard must matter: candidate 50 = 20 on the claimed installment + 30 elsewhere; the claimed installment is free.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values
 ('a6170000-0000-0000-0000-000000000031','manual','san217-d1','transfer',50,now(),'instant','OPD1','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000032','manual','san217-d2','transfer',50,now(),'instant','OPD2','BOMBEROS');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by) values
 ('a6170000-0000-0000-0000-000000000031','installment','a3170000-0000-0000-0000-000000000303','a5170000-0000-0000-0000-000000003301','a4170000-0000-0000-0000-000000000303',20,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000031','installment','a3170000-0000-0000-0000-000000000001','a5170000-0000-0000-0000-000000000006','a4170000-0000-0000-0000-000000000001',30,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000032','installment','a3170000-0000-0000-0000-000000000303','a5170000-0000-0000-0000-000000003302','a4170000-0000-0000-0000-000000000303',20,'proposed','manual','b2170000-0000-0000-0000-000000000001');
-- the 30 of the second candidate goes to another sale as an APPLIED allocation, through a confirmed payment
select set_config('app.movement_confirm','on',true);
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by,counts_from_date)
values('a7170000-0000-0000-0000-000000000001','c2170000-0000-0000-0000-000000000001','a3170000-0000-0000-0000-000000000302','d2170000-0000-0000-0000-000000000002','e2170000-0000-0000-0000-000000000001',null,30,'transfer',(now() at time zone 'America/Argentina/Buenos_Aires')::date,'confirmed','b2170000-0000-0000-0000-000000000001','a6170000-0000-0000-0000-000000000032',now(),now(),'b2170000-0000-0000-0000-000000000001',(now() at time zone 'America/Argentina/Buenos_Aires')::date);
insert into public.payment_installments(payment_id,installment_id,amount_applied) values('a7170000-0000-0000-0000-000000000001','a5170000-0000-0000-0000-000000003205',30);
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by,payment_id)
values('a6170000-0000-0000-0000-000000000032','installment','a3170000-0000-0000-0000-000000000302','a5170000-0000-0000-0000-000000003205','a4170000-0000-0000-0000-000000000302',30,'proposed','manual','b2170000-0000-0000-0000-000000000001','a7170000-0000-0000-0000-000000000001');
update public.movement_allocations set status='applied' where payment_id='a7170000-0000-0000-0000-000000000001';
select pg_temp.act(3); set local role authenticated;
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000303',50,'[{"installment_id":"a5170000-0000-0000-0000-000000003301","amount_applied":50}]'::jsonb,'OPD1',null,'d1')$$,'23514','payment applications exceed installment amount','20 here and 30 PROPOSED on another sale: the guard denies the carve-out');
select throws_ok($$select public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000303',50,'[{"installment_id":"a5170000-0000-0000-0000-000000003302","amount_applied":50}]'::jsonb,'OPD2',null,'d2')$$,'23514','payment applications exceed installment amount','20 here and 30 APPLIED on another sale: the guard denies the carve-out');
reset role;

-- Reverse order: A's claim is accepted on a movement with A's manual proposal, then B notifies the same movement and A falls to
-- conflict. portal_installment_claimed nets the allocations of the claim's own movement, so the installment is not reserved twice.
reset role;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values
 ('a6170000-0000-0000-0000-000000000025','manual','san217-r5','transfer',77,now(),'instant','OPY5','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000026','manual','san217-r6','transfer',50,now(),'instant','OPY6','BOMBEROS'),
 ('a6170000-0000-0000-0000-000000000027','manual','san217-pp','transfer',100,now(),'instant','OPP','BOMBEROS');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by) values
 ('a6170000-0000-0000-0000-000000000025','installment','a3170000-0000-0000-0000-000000000301','a5170000-0000-0000-0000-000000003006','a4170000-0000-0000-0000-000000000301',77,'proposed','manual','b2170000-0000-0000-0000-000000000001'),
 ('a6170000-0000-0000-0000-000000000026','installment','a3170000-0000-0000-0000-000000000303','a5170000-0000-0000-0000-000000003303','a4170000-0000-0000-0000-000000000303',50,'proposed','manual','b2170000-0000-0000-0000-000000000001');
select pg_temp.act(3); set local role authenticated;
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000301',77,'[{"installment_id":"a5170000-0000-0000-0000-000000003006","amount_applied":77}]'::jsonb,'OPY5',null,'r-a')->>'status','matched','reverse order: A notifies OPY5 and ends already allocated');
select pg_temp.act(5);
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000302',77,'[{"installment_id":"a5170000-0000-0000-0000-000000003202","amount_applied":77}]'::jsonb,'OPY5',null,'r-b')->>'status','in_review','reverse order: B notifies the same movement and goes to review');
reset role;
select is((select string_agg(request_id||'='||status,',' order by request_id) from public.movement_claims where request_id in ('r-a','r-b')),'r-a=conflict,r-b=conflict','both claims are in conflict, the manual proposal of A stays');
select is(pg_temp.room('3006'),0::numeric,'A installment: proposal plus conflict claim of the same movement reserve once (not -77)');
select is(pg_temp.room('3202'),0::numeric,'B installment is still reserved by B claim');
update public.movement_allocations set status='released',released_by='b2170000-0000-0000-0000-000000000001',released_at=now(),release_reason='SAN217 test' where movement_id='a6170000-0000-0000-0000-000000000025' and status='proposed';
select is(pg_temp.room('3006'),0::numeric,'proposal released: the conflict claim of A counts in full again, room consistent');
-- applied: the proposal is confirmed while the claims stay in conflict
select pg_temp.act(3); set local role authenticated;
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000303',50,'[{"installment_id":"a5170000-0000-0000-0000-000000003303","amount_applied":50}]'::jsonb,'OPY6',null,'r6-a')->>'status','matched','applied case: A notifies OPY6');
select pg_temp.act(5);
select is(public.portal_transfer_claim_submit('a3170000-0000-0000-0000-000000000302',50,'[{"installment_id":"a5170000-0000-0000-0000-000000003203","amount_applied":50}]'::jsonb,'OPY6',null,'r6-b')->>'status','in_review','applied case: B notifies OPY6 and both go to conflict');
reset role;
select set_config('app.movement_confirm','on',true);
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by,counts_from_date)
values('a7170000-0000-0000-0000-000000000002','c2170000-0000-0000-0000-000000000001','a3170000-0000-0000-0000-000000000303','d2170000-0000-0000-0000-000000000001','e2170000-0000-0000-0000-000000000001',null,50,'transfer',(now() at time zone 'America/Argentina/Buenos_Aires')::date,'confirmed','b2170000-0000-0000-0000-000000000001','a6170000-0000-0000-0000-000000000026',now(),now(),'b2170000-0000-0000-0000-000000000001',(now() at time zone 'America/Argentina/Buenos_Aires')::date);
insert into public.payment_installments(payment_id,installment_id,amount_applied) values('a7170000-0000-0000-0000-000000000002','a5170000-0000-0000-0000-000000003303',50);
update public.movement_allocations set status='applied',payment_id='a7170000-0000-0000-0000-000000000002' where movement_id='a6170000-0000-0000-0000-000000000026' and status='proposed';
select is(pg_temp.room('3303'),0::numeric,'applied: the confirmed payment and the conflict claim of the same movement are not counted twice');

-- Post-condition reached: the candidate keeps a proposal on this sale (carve-out used) but is partially applied, so the matcher does
-- not end already_allocated; the whole call is refused and rolled back.
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by,counts_from_date)
values('a7170000-0000-0000-0000-000000000003','c2170000-0000-0000-0000-000000000001','a3170000-0000-0000-0000-000000000302','d2170000-0000-0000-0000-000000000002','e2170000-0000-0000-0000-000000000001',null,50,'transfer',(now() at time zone 'America/Argentina/Buenos_Aires')::date,'confirmed','b2170000-0000-0000-0000-000000000001','a6170000-0000-0000-0000-000000000027',now(),now(),'b2170000-0000-0000-0000-000000000001',(now() at time zone 'America/Argentina/Buenos_Aires')::date);
insert into public.payment_installments(payment_id,installment_id,amount_applied) values('a7170000-0000-0000-0000-000000000003','a5170000-0000-0000-0000-000000003206',50);
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by,payment_id) values
 ('a6170000-0000-0000-0000-000000000027','installment','a3170000-0000-0000-0000-000000000302','a5170000-0000-0000-0000-000000003206','a4170000-0000-0000-0000-000000000302',50,'proposed','manual','b2170000-0000-0000-0000-000000000001','a7170000-0000-0000-0000-000000000003');
update public.movement_allocations set status='applied' where payment_id='a7170000-0000-0000-0000-000000000003';
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by) values
 ('a6170000-0000-0000-0000-000000000027','installment','a3170000-0000-0000-0000-000000000302','a5170000-0000-0000-0000-000000003204','a4170000-0000-0000-0000-000000000302',50,'proposed','manual','b2170000-0000-0000-0000-000000000001');
select pg_temp.act(5); set local role authenticated;
select throws_ok($$select public.movement_claim_submit('a3170000-0000-0000-0000-000000000302','[{"installment_id":"a5170000-0000-0000-0000-000000003204","amount":50}]'::jsonb,'OPP',null,null,'pp')$$,'23514','payment applications exceed installment amount','post-condition: a carve-out claim that does not end already_allocated is refused');
reset role;
select is((select count(*) from public.movement_claims where request_id='pp')+(select count(*) from public.audit_log where request_id='pp'),0::bigint,'the refusal rolled back the claim and its audit row');

select * from finish();
rollback;
