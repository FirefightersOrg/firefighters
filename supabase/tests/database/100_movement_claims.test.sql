begin;
select plan(74);
insert into auth.users(id,email) select ('a2100000-0000-0000-0000-00000000000'||n)::uuid,'san210-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2100000-0000-0000-0000-00000000000'||n)::uuid,('a2100000-0000-0000-0000-00000000000'||n)::uuid,'SAN210','san210-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2100000-0000-0000-0000-00000000000'||v.n)::uuid,r.id from (values(1,'operator'),(2,'collector'),(3,'collector'),(4,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null);
insert into ids select k,gen_random_uuid() from unnest(array['c','bA','bB','bC','cA','cB','b1','b2','b3','sA','sB','sC','pA','pB','pC','i1','i2','i3','i4','i5','i6','j1','k1']) k;
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.act(int) returns text language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2100000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
create function pg_temp.items(variadic text[]) returns jsonb language sql stable as $$
  select jsonb_agg(jsonb_build_object('installment_id',pg_temp.id(a[1]),'amount',a[2]::numeric)) from (select string_to_array(x,':') a from unnest($1) x) q$$;
grant execute on function pg_temp.id(text),pg_temp.act(int),pg_temp.items(text[]) to authenticated;
grant select on ids to authenticated;
create function pg_temp.cl(text) returns uuid language sql stable security definer as $$select id from public.movement_claims where request_id=$1$$;
grant execute on function pg_temp.cl(text) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values(pg_temp.id('c'),'SAN210',300,6,50,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.buyers(id,type,first_name,tax_id,document_number) values
 (pg_temp.id('bA'),'individual','SAN210 A',null,null),
 (pg_temp.id('bB'),'individual','SAN210 B','20123456789',null),
 (pg_temp.id('bC'),'individual','SAN210 C',null,'30111222');
insert into public.collectors(id,display_name,user_profile_id) values(pg_temp.id('cA'),'SAN210 A','b2100000-0000-0000-0000-000000000002'),(pg_temp.id('cB'),'SAN210 B','b2100000-0000-0000-0000-000000000003');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) select pg_temp.id(k),pg_temp.id('c'),'simple','printed',1,300,'available' from unnest(array['b1','b2','b3'])k;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b1'),101,'base'),(pg_temp.id('c'),pg_temp.id('b2'),202,'base'),(pg_temp.id('c'),pg_temp.id('b3'),303,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values
 (pg_temp.id('sA'),pg_temp.id('c'),pg_temp.id('b1'),pg_temp.id('bA'),pg_temp.id('cA'),'installments',300,'b2100000-0000-0000-0000-000000000001'),
 (pg_temp.id('sB'),pg_temp.id('c'),pg_temp.id('b2'),pg_temp.id('bB'),pg_temp.id('cB'),'installments',100,'b2100000-0000-0000-0000-000000000001'),
 (pg_temp.id('sC'),pg_temp.id('c'),pg_temp.id('b3'),pg_temp.id('bC'),pg_temp.id('cB'),'installments',100,'b2100000-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('pA'),pg_temp.id('sA'),6,300),(pg_temp.id('pB'),pg_temp.id('sB'),1,100),(pg_temp.id('pC'),pg_temp.id('sC'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) select pg_temp.id('i'||n),pg_temp.id('pA'),n,date '2026-01-01'+n*30,50 from generate_series(1,6)n;
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('j1'),pg_temp.id('pB'),1,'2026-01-01',100),(pg_temp.id('k1'),pg_temp.id('pC'),1,'2026-01-01',100);

-- Permissions.
select pg_temp.act(4); set local role authenticated;
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50'),'OPX',null,null,'r-reader')$$,'42501',null,'read-only cannot claim');
select pg_temp.act(1);
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50'),'OPX',null,null,'r-operator')$$,'42501',null,'operator without claim_own cannot claim');
select pg_temp.act(2);
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sB'),pg_temp.items('j1:100'),'OPX',null,null,'r-foreign')$$,'P0002',null,'a collector cannot claim for another collectors sale');
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50'),null,null,null,'r-noinfo')$$,'22023',null,'no operation number needs amount and date');
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50'),null,60,now(),'r-sum')$$,'22023',null,'items must add up to the amount');
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50','i1:50'),'OPX',null,null,'r-dup')$$,'22023',null,'duplicate installment refused');

-- Claim waits for a movement that has not arrived (5.2 step 5), idempotent by request id.
select is(public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50','i2:50'),'op-1',null,null,'claim-op1')->>'status','open','claim waits for its movement');
select is(public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50','i2:50'),'op-1',null,null,'claim-op1')->>'replay','true','same request id replays');
reset role;
select is((select count(*) from public.movement_claims where request_id='claim-op1'),1::bigint,'replay creates nothing');
select is((select count(*) from public.audit_log where request_id='claim-op1' and action='movement_claim.submit'),1::bigint,'submit audited once');
set local role authenticated; select pg_temp.act(2);
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i3:50'),'OP1',null,null,'claim-op1-again')$$,'23505',null,'second active claim for the same operation number refused');
reset role;

-- The movement arrives: strong match by operation number.
select lives_ok($$select public.movement_ingest('manual','san210-op1',100,'ARS',now(),'instant','in','OP1','BOMBEROS',null,null,'{}'::jsonb,'{}'::jsonb,'unverified','transfer',null,null,'ingest-op1')$$,'movement arrives');
select is((select status from public.movement_claims where request_id='claim-op1'),'matched','claim matched on arrival');
select is((select match_kind from public.movement_claims where request_id='claim-op1'),'operation_number','strong match kind');
select is((select count(*) from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.operation_number='OP1' and a.method='collector_claim' and a.status='proposed'),2::bigint,'allocations proposed with collector_claim');
select is((select status||'/'||needs_review::text from public.received_movements where operation_number='OP1'),'identified/false','movement identified, no review');
select is((select collector_id from public.received_movements where operation_number='OP1'),pg_temp.id('cA'),'collector set from the sale');

-- Operation number claim after the movement exists matches at once.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('manual','san210-op2','transfer',50,now(),'instant','OP2','BOMBEROS');
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i3:50'),'OP2',null,null,'claim-op2')->>'status','matched','claim matches an existing movement');
reset role;
select is((select a.method from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.operation_number='OP2'),'collector_claim','operation-number match is collector_claim');

-- Weak match: amount + window only.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('a2100000-0000-0000-0000-0000000000a1','manual','san210-weak','transfer',50,now()-interval '1 hour','instant');
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i4:50'),null,50,now(),'claim-weak')->>'status','matched','window claim matches a single candidate');
reset role;
select is((select a.method from public.movement_allocations a where a.movement_id='a2100000-0000-0000-0000-0000000000a1'),'collector_claim_window','weak match labelled collector_claim_window');
select is((select match_kind from public.movement_claims where request_id='claim-weak'),'amount_window','claim records the weak kind');
select is((select needs_review from public.received_movements where id='a2100000-0000-0000-0000-0000000000a1'),false,'no signal, no review');

-- needs_review signals: payer CUIL matches a buyer of another collector.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
 ('a2100000-0000-0000-0000-0000000000a2','manual','san210-sig1','transfer',60,now(),'instant'),
 ('a2100000-0000-0000-0000-0000000000a3','manual','san210-sig2','transfer',65,now(),'instant'),
 ('a2100000-0000-0000-0000-0000000000a4','manual','san210-sig3','transfer',70,now(),'instant');
insert into public.ingestion_events(source,source_ref,payload,payload_hash,movement_id) values
 ('manual','san210-sig1','{"payer_cuil":"20-12345678-9"}','0000000000000000000000000000000000000000000000000000000000000000','a2100000-0000-0000-0000-0000000000a2'),
 ('manual','san210-sig2','{"payer_cuil":"27-30111222-4"}','0000000000000000000000000000000000000000000000000000000000000000','a2100000-0000-0000-0000-0000000000a3');
select is((select count(*) from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000a2',pg_temp.id('cA'))),1::bigint,'tax_id signal for another collector');
select is((select matched_by from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000a2',pg_temp.id('cA'))),'tax_id','signal reports tax_id');
select is((select matched_by from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000a3',pg_temp.id('cA'))),'document_number','DNI inside the CUIL matches document_number');
select is((select count(*) from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000a2',pg_temp.id('cB'))),0::bigint,'no signal for the buyers own collector');
select is((select count(*) from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000a4',pg_temp.id('cA'))),0::bigint,'no payer data, no signal');
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i5:50','i6:10'),null,60,now(),'claim-sig')->>'status','matched','flagged weak claim still matches');
reset role;
select is((select needs_review from public.received_movements where id='a2100000-0000-0000-0000-0000000000a2'),true,'weak match with a signal sets needs_review');
select is((select count(*) from public.movement_allocations where movement_id='a2100000-0000-0000-0000-0000000000a2'),0::bigint,'nothing proposed while in review');
select is((select status from public.received_movements where id='a2100000-0000-0000-0000-0000000000a2'),'unidentified','movement stays unidentified');
select ok(not has_function_privilege('authenticated','public.movement_claim_conflict_signals(uuid,uuid)','EXECUTE'),'signals helper is internal');

-- Ambiguity: two candidates in the window.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('manual','san210-amb1','transfer',77,now(),'instant'),('manual','san210-amb2','transfer',77,now()-interval '2 hours','instant');
select pg_temp.act(3); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sB'),pg_temp.items('j1:77'),null,77,now(),'claim-amb')->>'status','open','several candidates keep the claim open');
reset role;
select is((select ambiguous from public.movement_claims where request_id='claim-amb'),true,'claim marked ambiguous');
-- Outside the window nothing matches.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('manual','san210-far','transfer',88,now()-interval '3 days','instant');
select pg_temp.act(3); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sB'),pg_temp.items('j1:88'),null,88,now(),'claim-far')->>'status','open','outside the window stays open');
reset role;

-- Two claims for the same movement (5.9).
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000c1','manual','san210-opc','transfer',50,now(),'instant','OPC','BOMBEROS');
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i6:50'),'OPC',null,null,'claim-c-a')->>'status','matched','first claim matches');
select pg_temp.act(3);
select is(public.movement_claim_submit(pg_temp.id('sC'),pg_temp.items('k1:50'),'OPC',null,null,'claim-c-b')->>'status','in_review','second claim puts both in review');
reset role;
select is((select count(*) from public.movement_claims where movement_id='a2100000-0000-0000-0000-0000000000c1' and status='conflict'),2::bigint,'both claims in conflict');
select is((select needs_review from public.received_movements where id='a2100000-0000-0000-0000-0000000000c1'),true,'movement needs_review');
select is((select count(*) from public.movement_allocations where movement_id='a2100000-0000-0000-0000-0000000000c1' and status='proposed'),0::bigint,'no allocation proposed from either');
select pg_temp.act(3); set local role authenticated;
select is((select count(*) from public.movement_claim_my_list() where status='in_review'),1::bigint,'collector sees only its own claim, as in_review');
select is((select count(*) from public.movement_claims),0::bigint,'collector reads nothing from the table');
select throws_ok($$select public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000c1',null,'x','res-denied')$$,'42501',null,'collector cannot resolve');
select throws_ok($$select public.movement_claims_open_report()$$,'42501',null,'collector cannot read the staff report');
select throws_ok($$insert into public.movement_claims(claimed_by,collector_id,sale_id,installments,request_id,operation_number) values('b2100000-0000-0000-0000-000000000003',pg_temp.id('cB'),pg_temp.id('sB'),'[{}]','x','Z')$$,'42501',null,'direct DML denied');
select pg_temp.act(2);
select throws_ok($$select public.movement_claim_withdraw(pg_temp.cl('claim-c-b'),'nope','w-foreign')$$,'P0002',null,'cannot withdraw another collectors claim');
select pg_temp.act(1);
select throws_ok($$select public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000c1',pg_temp.cl('claim-op2'),'wrong','res-wrong')$$,'22023',null,'chosen claim must belong to the movement');
select lives_ok($$select public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000c1',pg_temp.cl('claim-c-a'),'documentacion del cobrador A','res-1')$$,'staff resolves choosing claim A');
select is(public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000c1',pg_temp.cl('claim-c-a'),'documentacion del cobrador A','res-1')->>'chosen_claim_id',(select id::text from public.movement_claims where request_id='claim-c-a'),'resolve replay returns the same result');
reset role;
select is((select status from public.movement_claims where request_id='claim-c-a'),'matched','chosen claim matched');
select is((select status from public.movement_claims where request_id='claim-c-b'),'withdrawn','other claim withdrawn with a reason');
select is((select needs_review from public.received_movements where id='a2100000-0000-0000-0000-0000000000c1'),false,'review cleared');
select is((select method||'/'||status from public.movement_allocations where movement_id='a2100000-0000-0000-0000-0000000000c1' and status<>'released'),'collector_claim/proposed','chosen claim allocation proposed');
select is((select count(*) from public.audit_log where request_id='res-1' and action='movement_claim.resolve'),1::bigint,'resolution audited once, with both claims');

-- Withdraw releases the proposal.
select pg_temp.act(2); set local role authenticated;
select lives_ok($$select public.movement_claim_withdraw(pg_temp.cl('claim-c-a'),'error mio','w-1')$$,'collector withdraws own matched claim');
reset role;
select is((select status from public.received_movements where id='a2100000-0000-0000-0000-0000000000c1'),'unidentified','movement back to unidentified');
select is((select count(*) from public.movement_allocations where movement_id='a2100000-0000-0000-0000-0000000000c1' and status='proposed'),0::bigint,'proposal released');
select pg_temp.act(2); set local role authenticated;
select throws_ok($$select public.movement_claim_withdraw(pg_temp.cl('claim-c-a'),'again','w-2')$$,'22023',null,'a withdrawn claim cannot be withdrawn again');
reset role;

-- Resolve with no chosen claim: allocate by hand afterwards.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000c2','manual','san210-opd','transfer',100,now(),'instant','OPD','BOMBEROS');
select pg_temp.act(2); set local role authenticated;
select public.movement_claim_submit(pg_temp.id('sA'),pg_temp.items('i1:50'),'OPD',null,null,'claim-d-a');
select pg_temp.act(3);
select public.movement_claim_submit(pg_temp.id('sB'),pg_temp.items('j1:100'),'OPD',null,null,'claim-d-b');
select pg_temp.act(1);
select lives_ok($$select public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000c2',null,'ninguno vale','res-2')$$,'resolve with no chosen claim');
reset role;
select is((select count(*) from public.movement_claims where movement_id='a2100000-0000-0000-0000-0000000000c2' and status='withdrawn'),2::bigint,'both claims withdrawn');
select is((select needs_review from public.received_movements where id='a2100000-0000-0000-0000-0000000000c2'),false,'review cleared to allocate by hand');

-- Expire (manual) and the report.
select pg_temp.act(1); set local role authenticated;
select ok((select count(*) from public.movement_claims_open_report() where status='open' and ambiguous)>=1,'report lists the ambiguous open claim');
select ok((select count(*) from public.movement_claims_open_report() where status='matched')>=1,'report lists a weak match waiting for a person');
select is((select count(*) from public.movement_claims_open_report(1)),0::bigint,'report age filter');
select throws_ok($$select public.movement_claim_expire(pg_temp.cl('claim-op2'),'x','e-matched')$$,'22023',null,'a matched claim cannot expire');
select lives_ok($$select public.movement_claim_expire(pg_temp.cl('claim-far'),'vencido','e-1')$$,'staff expires an open claim');
select pg_temp.act(2);
select throws_ok($$select public.movement_claim_expire(pg_temp.cl('claim-amb'),'x','e-denied')$$,'42501',null,'collector cannot expire');
reset role;
select is((select status||'/'||status_reason from public.movement_claims where request_id='claim-far'),'expired/vencido','expired with its reason');
select is((select count(*) from public.audit_log where request_id='e-1' and action='movement_claim.expire'),1::bigint,'expiry audited');

-- Rules of the schema.
select ok(not has_function_privilege('service_role','public.movement_claim_submit(uuid,jsonb,text,numeric,timestamptz,text)','EXECUTE'),'service_role cannot submit');
select ok(not has_function_privilege('anon','public.movement_claims_open_report(integer)','EXECUTE'),'anon cannot read the report');
select throws_ok($$update public.movement_claims set claimed_amount=1 where request_id='claim-weak'$$,'23001',null,'claim facts immutable');
select throws_ok($$delete from public.movement_claims where request_id='claim-weak'$$,'23001',null,'claims are never deleted');
select * from finish();
rollback;
