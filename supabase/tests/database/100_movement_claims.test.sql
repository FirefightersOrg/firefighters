begin;
select plan(121);
insert into auth.users(id,email) select ('a2100000-0000-0000-0000-00000000000'||n)::uuid,'san210-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2100000-0000-0000-0000-00000000000'||n)::uuid,('a2100000-0000-0000-0000-00000000000'||n)::uuid,'SAN210','san210-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2100000-0000-0000-0000-00000000000'||v.n)::uuid,r.id from (values(1,'operator'),(2,'collector'),(3,'collector'),(4,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null);
insert into ids select k,gen_random_uuid() from unnest(array['c','bA','bB','bC','cA','cB','b1','b2','b3','sA','sB','sC','pA','pB','pC','i1','i2','i3','i4','i5','i6','j1','k1','b4','sD','pD','d1','d2','d3','d4','d5','d6']) k;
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
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(pg_temp.id('b4'),pg_temp.id('c'),'simple','printed',1,300,'available');
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b4'),404,'base');
insert into public.collectors(id,display_name,user_profile_id) values(pg_temp.id('cA'),'SAN210 A','b2100000-0000-0000-0000-000000000002'),(pg_temp.id('cB'),'SAN210 B','b2100000-0000-0000-0000-000000000003');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) select pg_temp.id(k),pg_temp.id('c'),'simple','printed',1,300,'available' from unnest(array['b1','b2','b3'])k;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b1'),101,'base'),(pg_temp.id('c'),pg_temp.id('b2'),202,'base'),(pg_temp.id('c'),pg_temp.id('b3'),303,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values
 (pg_temp.id('sA'),pg_temp.id('c'),pg_temp.id('b1'),pg_temp.id('bA'),pg_temp.id('cA'),'installments',300,'b2100000-0000-0000-0000-000000000001'),
 (pg_temp.id('sB'),pg_temp.id('c'),pg_temp.id('b2'),pg_temp.id('bB'),pg_temp.id('cB'),'installments',100,'b2100000-0000-0000-0000-000000000001'),
 (pg_temp.id('sC'),pg_temp.id('c'),pg_temp.id('b3'),pg_temp.id('bC'),pg_temp.id('cB'),'installments',100,'b2100000-0000-0000-0000-000000000001');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(pg_temp.id('sD'),pg_temp.id('c'),pg_temp.id('b4'),pg_temp.id('bA'),pg_temp.id('cA'),'installments',300,'b2100000-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('pD'),pg_temp.id('sD'),6,300);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) select pg_temp.id('d'||n),pg_temp.id('pD'),n,date '2026-01-01'+n*30,50 from generate_series(1,6)n;
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('pA'),pg_temp.id('sA'),6,300),(pg_temp.id('pB'),pg_temp.id('sB'),1,100),(pg_temp.id('pC'),pg_temp.id('sC'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) select pg_temp.id('i'||n),pg_temp.id('pA'),n,date '2026-01-01'+n*30,50 from generate_series(1,6)n;
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('j1'),pg_temp.id('pB'),1,'2026-01-01',100),(pg_temp.id('k1'),pg_temp.id('pC'),1,'2026-01-01',100);
-- SAN-217: a claim reserves its installment now. Scenarios that used to pile claims on the same installment get their own sale of
-- cB or cA (sale, plan and installment of the same amount; the bond carries the campaign simple bond value of 300, like the
-- bonds of sB and sC), so each one still exercises what it names.
create function pg_temp.xs(n int, col text default 'cB', amount numeric default 100) returns void language plpgsql as $$
declare bid uuid := gen_random_uuid(); sid uuid := gen_random_uuid(); pid uuid := gen_random_uuid(); iid uuid := gen_random_uuid(); p text := case when col = 'cA' then 'a' else 'x' end;
begin
  insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(bid,pg_temp.id('c'),'simple','printed',1,300,'available');
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),bid,case when col = 'cA' then 800 else 900 end+n,'base');
  insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(sid,pg_temp.id('c'),bid,pg_temp.id(case when col = 'cA' then 'bA' else 'bB' end),pg_temp.id(col),'installments',amount,'b2100000-0000-0000-0000-000000000001');
  insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pid,sid,1,amount);
  insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(iid,pid,1,'2026-01-01',amount);
  insert into ids values(p||'s'||n,sid),(p||'j'||n,iid);
end $$;
select pg_temp.xs(n) from generate_series(1,8) n;
select pg_temp.xs(n,'cA') from generate_series(1,8) n;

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
select is(public.movement_claim_submit(pg_temp.id('xs1'),pg_temp.items('xj1:77'),null,77,now(),'claim-amb')->>'status','open','several candidates keep the claim open');
reset role;
select is((select ambiguous from public.movement_claims where request_id='claim-amb'),true,'claim marked ambiguous');
-- Outside the window nothing matches.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('manual','san210-far','transfer',88,now()-interval '3 days','instant');
select pg_temp.act(3); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('xs2'),pg_temp.items('xj2:88'),null,88,now(),'claim-far')->>'status','open','outside the window stays open');
reset role;

-- Two claims for the same movement (5.9).
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000c1','manual','san210-opc','transfer',50,now(),'instant','OPC','BOMBEROS');
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('as1'),pg_temp.items('aj1:50'),'OPC',null,null,'claim-c-a')->>'status','matched','first claim matches');
select pg_temp.act(3);
select is(public.movement_claim_submit(pg_temp.id('xs3'),pg_temp.items('xj3:50'),'OPC',null,null,'claim-c-b')->>'status','in_review','second claim puts both in review');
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
select public.movement_claim_submit(pg_temp.id('as2'),pg_temp.items('aj2:50'),'OPD',null,null,'claim-d-a');
select pg_temp.act(3);
select public.movement_claim_submit(pg_temp.id('xs4'),pg_temp.items('xj4:100'),'OPD',null,null,'claim-d-b');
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

-- H1: the REAL ingest path links the event before matching, so the payer signal is seen.
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('as3'),pg_temp.items('aj3:45'),null,45,now(),'claim-h1')->>'status','open','weak claim waits for its movement');
select is(public.movement_claim_submit(pg_temp.id('as4'),pg_temp.items('aj4:46'),null,46,now(),'claim-h1b')->>'status','open','second weak claim waits');
reset role;
select lives_ok($$select public.movement_ingest('manual','san210-h1',45,'ARS',now(),'instant','in',null,null,null,null,'{"payer_cuil":"20-12345678-9"}'::jsonb,'{}'::jsonb,'unverified','transfer',null,null,'ingest-h1')$$,'ingest with the payer CUIL of another collectors buyer');
select is((select needs_review from public.received_movements where source_ref='san210-h1'),true,'real ingest: weak match sets needs_review');
select is((select count(*) from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.source_ref='san210-h1' and a.status='proposed'),0::bigint,'real ingest: nothing proposed');
select is((select match_note from public.movement_claims where request_id='claim-h1'),'needs_review','claim note says needs_review');
select lives_ok($$select public.movement_ingest('manual','san210-h1b',46,'ARS',now(),'instant','in',null,null,null,null,'{"payer_cuil":"27-99999999-9"}'::jsonb,'{}'::jsonb,'unverified','transfer',null,null,'ingest-h1b')$$,'ingest with an unrelated payer');
select is((select a.method from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.source_ref='san210-h1b'),'collector_claim_window','real ingest: no signal, weak proposal labelled');

-- L1/L2: DNI comparison without leading zeros; company CUITs carry no DNI.
update public.buyers set document_number='07123456' where id=pg_temp.id('bC');
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
 ('a2100000-0000-0000-0000-0000000000d1','manual','san210-z1','transfer',61,now(),'instant'),
 ('a2100000-0000-0000-0000-0000000000d2','manual','san210-z2','transfer',62,now(),'instant');
insert into public.ingestion_events(source,source_ref,payload,payload_hash,movement_id) values
 ('manual','san210-z1','{"payer_cuil":"20-07123456-3"}','0000000000000000000000000000000000000000000000000000000000000000','a2100000-0000-0000-0000-0000000000d1'),
 ('manual','san210-z2','{"payer_cuil":"30-07123456-3"}','0000000000000000000000000000000000000000000000000000000000000000','a2100000-0000-0000-0000-0000000000d2');
select is((select count(*) from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000d1',pg_temp.id('cA'))),1::bigint,'zero-padded DNI matches');
select is((select count(*) from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000d2',pg_temp.id('cA'))),0::bigint,'company CUIT has no DNI signal');
update public.buyers set document_number='7123456' where id=pg_temp.id('bC');
select is((select count(*) from public.movement_claim_conflict_signals('a2100000-0000-0000-0000-0000000000d1',pg_temp.id('cA'))),1::bigint,'unpadded DNI matches too');

-- M1: an unrelated review_reason survives resolve.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account,needs_review,review_reason) values('a2100000-0000-0000-0000-0000000000e1','manual','san210-m1','transfer',50,now(),'instant','OPM1','BOMBEROS',true,'Unrelated reason');
select pg_temp.act(2); set local role authenticated;
select public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d1:50'),'OPM1',null,null,'claim-m1-a');
select pg_temp.act(3);
select public.movement_claim_submit(pg_temp.id('xs5'),pg_temp.items('xj5:50'),'OPM1',null,null,'claim-m1-b');
select pg_temp.act(1);
select lives_ok($$select public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000e1',pg_temp.cl('claim-m1-a'),'ok','res-m1')$$,'resolve with an unrelated review');
reset role;
select is((select needs_review::text||'/'||review_reason from public.received_movements where id='a2100000-0000-0000-0000-0000000000e1'),'true/Unrelated reason','unrelated review_reason survives resolve');

-- M2: a claim on an already settled movement neither conflicts nor flags.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000e2','manual','san210-m2','transfer',50,now(),'instant','OPM2','BOMBEROS');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values('a2100000-0000-0000-0000-0000000000e2','not_applicable',50,'proposed','manual','donation');
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d2:50'),'OPM2',null,null,'claim-m2-a')->>'status','matched','claim on a settled movement matches');
select pg_temp.act(3);
select is(public.movement_claim_submit(pg_temp.id('xs6'),pg_temp.items('xj6:50'),'OPM2',null,null,'claim-m2-b')->>'status','matched','second claim does not conflict');
reset role;
select is((select needs_review from public.received_movements where id='a2100000-0000-0000-0000-0000000000e2'),false,'settled movement is not flagged');
select is((select match_note from public.movement_claims where request_id='claim-m2-a'),'no_allocation','note no_allocation');

-- M4 / L4: claim-specific failures never flag the movement.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000e3','manual','san210-m4','transfer',30,now(),'instant','OPM4','BOMBEROS');
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d3:50'),'OPM4',null,null,'claim-m4')->>'status','matched','claim over the movement amount matches');
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d3:60'),'OPM4B',null,null,'claim-m4-big')$$,'23514',null,'amount over the installment refused at submit');
select throws_ok($$select public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d3:50'),'OPM4C',null,now()+interval '1 hour','claim-m4-future')$$,'22023',null,'future paid_at refused (beyond skew)');
reset role;
select is((select needs_review from public.received_movements where id='a2100000-0000-0000-0000-0000000000e3'),false,'invalid claim does not flag the movement');
select is((select match_note from public.movement_claims where request_id='claim-m4'),'not_applicable','claim noted as not applicable');
select is((select count(*) from public.movement_allocations where movement_id='a2100000-0000-0000-0000-0000000000e3'),0::bigint,'nothing allocated');
select pg_temp.act(1); set local role authenticated;
select ok((select count(*) from public.movement_claims_open_report() r where r.match_note='not_applicable')>=1,'report lists the claim that could not be applied');
reset role;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000e4','manual','san210-l4','transfer',50,now(),'instant','OPL4','BOMBEROS');
insert into public.movement_claims(claimed_by,collector_id,operation_number,sale_id,installments,request_id) values('b2100000-0000-0000-0000-000000000002',pg_temp.id('cA'),'OPL4',pg_temp.id('sB'),pg_temp.items('j1:50'),'claim-l4');
select is(public.movement_claim_match(pg_temp.cl('claim-l4'),'l4'),'matched','L4: claim of another collectors sale matches');
select is((select count(*) from public.movement_allocations where movement_id='a2100000-0000-0000-0000-0000000000e4'),0::bigint,'L4: nothing proposed for a sale of another collector');

-- Existing allocations: same sale is kept, a different sale needs a person.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values
 ('a2100000-0000-0000-0000-0000000000e5','manual','san210-aa','transfer',50,now(),'instant','OPAA','BOMBEROS'),
 ('a2100000-0000-0000-0000-0000000000e6','manual','san210-dg','transfer',50,now(),'instant','OPDG','BOMBEROS');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values
 ('a2100000-0000-0000-0000-0000000000e5','installment',pg_temp.id('sD'),pg_temp.id('d4'),pg_temp.id('pD'),50,'proposed','manual'),
 ('a2100000-0000-0000-0000-0000000000e6','installment',pg_temp.id('sB'),pg_temp.id('j1'),pg_temp.id('pB'),50,'proposed','manual');
select pg_temp.act(2); set local role authenticated;
select public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d4:50'),'OPAA',null,null,'claim-aa');
select public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d5:50'),'OPDG',null,null,'claim-dg');
reset role;
select is((select match_note from public.movement_claims where request_id='claim-aa'),'already_allocated','same sale: already_allocated');
select is((select count(*) from public.movement_allocations where movement_id='a2100000-0000-0000-0000-0000000000e5'),1::bigint,'same sale: no duplicate allocation');
select is((select match_note from public.movement_claims where request_id='claim-dg'),'needs_review','different sale: needs a person');
select is((select needs_review::text||'/'||review_reason from public.received_movements where id='a2100000-0000-0000-0000-0000000000e6'),'true/Claim disagrees with the existing allocation','different sale: movement flagged with the claim reason');

-- L5: a second claim of the same collector on the same movement is visible, not silent.
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('as7'),pg_temp.items('aj7:60'),null,60,now(),'claim-l5')->>'status','open','second claim of the same collector stays open');
reset role;
select is((select ambiguous from public.movement_claims where request_id='claim-l5'),true,'and is marked ambiguous');

-- Resolve fails (22023) when the chosen claim cannot be applied any more.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000f1','manual','san210-opr','transfer',50,now(),'instant','OPR','BOMBEROS');
select pg_temp.act(2); set local role authenticated;
select public.movement_claim_submit(pg_temp.id('sD'),pg_temp.items('d6:50'),'OPR',null,null,'claim-r-a');
select pg_temp.act(3);
select public.movement_claim_submit(pg_temp.id('xs7'),pg_temp.items('xj7:50'),'OPR',null,null,'claim-r-b');
reset role;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values('a2100000-0000-0000-0000-0000000000f2','manual','san210-opr2','transfer',50,now(),'instant');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values('a2100000-0000-0000-0000-0000000000f2','installment',pg_temp.id('sD'),pg_temp.id('d6'),pg_temp.id('pD'),50,'proposed','manual');
select pg_temp.act(1); set local role authenticated;
select throws_ok($$select public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000f1',pg_temp.cl('claim-r-a'),'x','res-fail')$$,'22023',null,'resolve refuses a claim that cannot be applied');
reset role;
select is((select status from public.movement_claims where request_id='claim-r-a'),'conflict','failed resolve changes nothing');

-- Review 1: a source discrepancy survives resolving a claim conflict.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('a2100000-0000-0000-0000-0000000000f3','manual','san210-ds','transfer',50,now(),'instant','OPDS','BOMBEROS');
select pg_temp.act(2); set local role authenticated;
select public.movement_claim_submit(pg_temp.id('as5'),pg_temp.items('aj5:50'),'OPDS',null,null,'claim-ds-a');
select pg_temp.act(3);
select public.movement_claim_submit(pg_temp.id('xs8'),pg_temp.items('xj8:50'),'OPDS',null,null,'claim-ds-b');
reset role;
select is((select review_reason from public.received_movements where id='a2100000-0000-0000-0000-0000000000f3'),'Two claims for the same movement','claim conflict reason set');
select lives_ok($$select public.movement_ingest('email','san210-ds-2',51,'ARS',now(),'instant','in','OPDS','BOMBEROS',null,null,'{}'::jsonb,'{}'::jsonb,'authenticated','transfer',null,null,'ingest-ds-2')$$,'discrepant corroboration arrives');
select is((select review_discrepancy from public.received_movements where id='a2100000-0000-0000-0000-0000000000f3'),true,'discrepancy tracked apart from the claim reason');
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.movement_claim_resolve('a2100000-0000-0000-0000-0000000000f3',pg_temp.cl('claim-ds-a'),'ok','res-ds')$$,'resolve the claim conflict');
reset role;
select is((select needs_review::text||'/'||review_reason from public.received_movements where id='a2100000-0000-0000-0000-0000000000f3'),'true/Conflicting amount or Buenos Aires payment date','still needs_review because of the bank discrepancy');
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.movement_review_clear('a2100000-0000-0000-0000-0000000000f3','revisado','clear-ds')$$,'a person clears the review');
reset role;
select is((select needs_review::text||'/'||review_discrepancy::text from public.received_movements where id='a2100000-0000-0000-0000-0000000000f3'),'false/false','clearing also clears the discrepancy');

-- Review 2: late payer data re-evaluates a pending weak proposal (through the real ingest).
select pg_temp.act(2); set local role authenticated;
select is(public.movement_claim_submit(pg_temp.id('as6'),pg_temp.items('aj6:47'),null,47,now(),'claim-reev')->>'status','open','weak claim waits');
reset role;
select public.movement_ingest('manual','san210-reev-1',47,'ARS',now(),'instant','in','REEV1','BOMBEROS',null,null,'{}'::jsonb,'{}'::jsonb,'unverified','transfer',null,null,'ingest-reev-1');
select is((select a.method from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.operation_number='REEV1' and a.status='proposed'),'collector_claim_window','weak proposal made without payer data');
select public.movement_ingest('email','san210-reev-2',47,'ARS',now(),'instant','in','REEV1','BOMBEROS',null,null,'{"payer_cuil":"20-12345678-9"}'::jsonb,'{}'::jsonb,'authenticated','transfer',null,null,'ingest-reev-2');
select is((select needs_review from public.received_movements where operation_number='REEV1'),true,'late payer data sets needs_review');
select is((select count(*) from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.operation_number='REEV1' and a.status='proposed'),0::bigint,'the weak proposal was released');
select is((select match_note from public.movement_claims where request_id='claim-reev'),'needs_review','claim note updated');
select ok(not has_function_privilege('authenticated','public.movement_claim_reevaluate_weak(uuid)','EXECUTE'),'reevaluate helper is internal');
select * from finish();
rollback;
