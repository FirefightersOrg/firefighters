-- SAN-212 (S1-11): payer accounts, suggestions (CUIL / DNI / known link), learning, privacy, purge.
begin;
select plan(128);
insert into auth.users(id,email) select ('a2120000-0000-0000-0000-00000000000'||n)::uuid,'san212-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2120000-0000-0000-0000-00000000000'||n)::uuid,('a2120000-0000-0000-0000-00000000000'||n)::uuid,'SAN212','san212-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2120000-0000-0000-0000-00000000000'||v.n)::uuid,r.id from (values(1,'operator'),(2,'treasurer'),(3,'collector'),(4,'admin'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null);
insert into ids select p||'_'||k,gen_random_uuid() from unnest(array['buy','bond','sale','plan','i1','i2','i3','i4','i5','i6']) p, unnest(array['ped','t','d','da','db','dc','e','f','w']) k;
insert into ids select k,gen_random_uuid() from unnest(array['c','ca','cb','m_ing','m1','m2','m_t','m_d','m_dup0','m_dup','m_none','m3','m4','m_e','m_co','m_w']) k;
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.act(int) returns text language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2120000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant execute on function pg_temp.id(text),pg_temp.act(int) to authenticated;
grant select on ids to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values(pg_temp.id('c'),'SAN212',200,4,50,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.collectors(id,display_name) values(pg_temp.id('ca'),'SAN212 A'),(pg_temp.id('cb'),'SAN212 B');
-- One buyer with a live sale of four installments of 50 per key.
create function pg_temp.mk(k text, tax text, doc text, n int, col text default 'ca') returns void language plpgsql as $$
begin
  insert into public.buyers(id,type,first_name,tax_id,document_number) values(pg_temp.id('buy_'||k),'individual','SAN212 '||k,tax,doc);
  insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(pg_temp.id('bond_'||k),pg_temp.id('c'),'simple','printed',1,200,'available');
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('bond_'||k),n,'base');
  insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(pg_temp.id('sale_'||k),pg_temp.id('c'),pg_temp.id('bond_'||k),pg_temp.id('buy_'||k),pg_temp.id(col),'installments',300,'b2120000-0000-0000-0000-000000000001');
  insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('plan_'||k),pg_temp.id('sale_'||k),6,300);
  insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) select pg_temp.id('i'||g||'_'||k),pg_temp.id('plan_'||k),g,date '2026-01-01'+g*30,50 from generate_series(1,6) g;
end $$;
select pg_temp.mk('ped',null,null,1);
select pg_temp.mk('t','27301112224',null,2);
select pg_temp.mk('d',null,'12345678',3);
select pg_temp.mk('da','20222333444',null,4);
select pg_temp.mk('db','20222333444',null,5);
select pg_temp.mk('dc',null,'22233344',6);
select pg_temp.mk('e',null,'3123456',7);
select pg_temp.mk('f','27031234569','3123456',8);
select pg_temp.mk('w',null,null,9,'cb');
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision)
select pg_temp.id(k),'manual','san212-'||k,'transfer',case when k in ('m_dup0','m_none') then 777 when k='m3' then 50 else 100 end,now(),'instant' from unnest(array['m1','m2','m_t','m_d','m_dup0','m_dup','m_none','m3','m4','m_e','m_co','m_w'])k;

-- check digit helper mirrors isCuitCheckDigitWrong
select is((select public.is_cuit_check_digit_wrong('27301112225')),false,'valid check digit');
select is((select public.is_cuit_check_digit_wrong('27-30111222-4')),true,'wrong check digit');
select is((select public.is_cuit_check_digit_wrong('12345678')),false,'not an 11 digit CUIL is never wrong');

-- rule 2 through the ingest path: payer data lands in payer_accounts, the movement keeps only the FK
select lives_ok($$select public.movement_ingest('manual','san212-ing',100,'ARS',now()-interval '1 hour','instant','in',null,null,null,null,
  jsonb_build_object('payer',jsonb_build_object('tax_id','27-30111222-4','holder_name','Titular T')),'{}'::jsonb,'unverified','transfer',null,null,'req-ing')$$,'ingest with payer data');
select ok((select pa.tax_id='27301112224' and pa.tax_id_check_ok=false and pa.dni_from_tax_id='30111222' and pa.status='active' from public.received_movements m join public.payer_accounts pa on pa.id=m.payer_account_id where m.source_ref='san212-ing'),'payer stored normalised, DNI derived, wrong check digit kept but flagged');
select is((select count(*) from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.source_ref='san212-ing' and a.status='suggested' and a.method='payer_account_suggestion' and a.sale_id=pg_temp.id('sale_t')),2::bigint,'CUIL = buyers.tax_id suggests the installments by amount');
select is((select status from public.received_movements where source_ref='san212-ing'),'unidentified','a suggestion never identifies by itself');
select is((select count(*) from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.source_ref='san212-ing' and a.status in ('proposed','applied')),0::bigint,'nothing proposed or applied');
select is((select count(*) from public.payments where received_movement_id=(select id from public.received_movements where source_ref='san212-ing')),0::bigint,'no payment created');
select is((select collector_id from public.received_movements where source_ref='san212-ing'),null,'collector not assigned by a suggestion');
select ok((select not (payload ? 'payer') and payload_hash ~ '^[0-9a-f]{64}$' from public.ingestion_events where source_ref='san212-ing'),'raw payer data redacted from the stored payload, hash kept');
select is((public.movement_ingest('manual','san212-ing',100,'ARS',now()-interval '1 hour','instant','in',null,null,null,null,jsonb_build_object('payer',jsonb_build_object('tax_id','27-30111222-4','holder_name','Titular T')),'{}'::jsonb,'unverified','transfer',null,null,'req-ing'))->>'replay','true','replay of the redacted delivery stays idempotent');
select lives_ok($$select public.movement_ingest('manual','san212-flat',100,'ARS',now()-interval '2 hours','instant','in',null,null,null,null,'{"payer_cuil":"20111111116","note":"x"}'::jsonb,'{}'::jsonb,'unverified','transfer',null,null,'req-flat')$$,'flat payer keys are accepted');
-- redaction on corroboration, and a purged payer is never recreated
select lives_ok($$select public.movement_ingest('manual','san212-co-1',33,'ARS',now()-interval '3 hours','instant','in','CORR212','BOMBEROS',null,null,jsonb_build_object('payer',jsonb_build_object('tax_id','20333333336')),'{}'::jsonb,'unverified','transfer',null,null,'req-co-1')$$,'creation with payer data');
select lives_ok($$select public.movement_ingest('manual','san212-co-0',33,'ARS',now()-interval '3 hours','instant','in','CORR212B','BOMBEROS',null,null,'{}'::jsonb,'{}'::jsonb,'unverified','transfer',null,null,'req-co-0')$$,'creation without payer data');
select lives_ok($$select public.movement_ingest('bank_statement','san212-co-0b',33,'ARS',now()-interval '3 hours','instant','in','CORR212B','BOMBEROS',null,null,jsonb_build_object('payer',jsonb_build_object('tax_id','20444444444','cbu','0000000000000000000000')),'{}'::jsonb,'authenticated','transfer',null,null,'req-co-0b')$$,'corroboration brings payer data');
select ok((select m.payer_account_id is not null and pa.tax_id='20444444444' and not (e.payload ? 'payer') from public.received_movements m join public.payer_accounts pa on pa.id=m.payer_account_id join public.ingestion_events e on e.source_ref='san212-co-0b' where m.operation_number='CORR212B'),'corroboration attaches the payer and redacts the payload');
select pg_temp.act(4);
set local role authenticated;
select lives_ok($$select public.payer_purge((select payer_account_id from public.received_movements where operation_number='CORR212'),'Suppression','purge-co')$$,'purge the payer of the first movement');
reset role;
select lives_ok($$select public.movement_ingest('bank_statement','san212-co-2',33,'ARS',now()-interval '3 hours','instant','in','CORR212','BOMBEROS',null,null,jsonb_build_object('payer',jsonb_build_object('tax_id','20333333336','holder_name','Titular')),'{}'::jsonb,'authenticated','transfer',null,null,'req-co-2')$$,'corroboration after the purge');
select is((select count(*) from public.payer_accounts where tax_id='20333333336'),0::bigint,'a purged payer is not recreated by a corroboration');
select is((select count(*) from public.ingestion_events e join public.received_movements m on m.id=e.movement_id where m.operation_number='CORR212' and (e.payload ? 'payer')),0::bigint,'no payer data left in any event of the movement');
select is((select count(*) from public.payer_accounts where holder_name='Titular'),0::bigint,'no payer data stored again');
select ok((select e.payload = '{"note":"x"}'::jsonb and exists (select 1 from public.received_movements m join public.payer_accounts pa on pa.id=m.payer_account_id where m.id=e.movement_id and pa.tax_id='20111111116') from public.ingestion_events e where e.source_ref='san212-flat'),'flat keys moved to payer_accounts and redacted');

-- rule 3: the DNI inside the CUIL = buyers.document_number
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m_d'),'20-12345678-6',null,null,'Titular D','set-d')$$,'operator sets the payer');
select is((select array_agg(array_to_string(signals,'+')) from public.movement_payer_candidates(pg_temp.id('m_d'))),array['document_number'],'DNI rule signal');
select is((select score from public.movement_payer_candidates(pg_temp.id('m_d'))),null::integer,'operator does not see the score');
select is((select tax_id_check_ok from public.movement_payer_candidates(pg_temp.id('m_d'))),null,'operator does not see payer data (check digit)');
reset role;
select is((select count(*) from public.movement_allocations where movement_id=pg_temp.id('m_d') and sale_id=pg_temp.id('sale_d') and status='suggested' and method='payer_account_suggestion'),2::bigint,'DNI suggestion stored');
select is((select reason from public.movement_allocations where movement_id=pg_temp.id('m_d') limit 1),'Candidate 1: document_number','reason explains the signal without the identifier');
select pg_temp.act(1);
set local role authenticated;
select is(public.movement_set_payer(pg_temp.id('m_d'),'20-12345678-6',null,null,'Titular D','set-d')->>'suggestions','2','set_payer replays by request id');
reset role;
select is((select count(*) from public.movement_allocations where movement_id=pg_temp.id('m_d')),2::bigint,'replay adds nothing');

-- no match: stays unidentified
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m_none'),'20999999995',null,null,null,'set-none')$$,'payer without any matching buyer');
select is((select count(*) from public.movement_payer_candidates(pg_temp.id('m_none'))),0::bigint,'no candidates');
select throws_ok($$select public.movement_set_payer(pg_temp.id('m_none'),'S/N',null,null,null,'set-bad')$$,'22023',null,'unusable identifiers rejected');
reset role;
select is((select status from public.received_movements where id=pg_temp.id('m_none')),'unidentified','no match stays unidentified');

-- ranked list with duplicated tax_id / document_number, a known link ranks first
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m_dup0'),'20222333444',null,null,null,'set-dup0')$$,'payer for the duplicates scenario');
select throws_ok($$select public.payer_link((select payer_account_id from public.received_movements where id=pg_temp.id('m_dup0')),pg_temp.id('buy_db'),'link-denied')$$,'42501',null,'operator cannot link');
select pg_temp.act(2);
select throws_ok($$select public.payer_link(gen_random_uuid(),pg_temp.id('buy_db'),'link-missing')$$,'P0002',null,'unknown payer account');
reset role;
select is((select count(*) from public.payer_accounts where tax_id='20222333444'),1::bigint,'one account per CUIL');
select pg_temp.act(2);
set local role authenticated;
select lives_ok($$select public.payer_link((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup0')),pg_temp.id('buy_db'),'link-db')$$,'treasurer links the account to a buyer');
select lives_ok($$select public.movement_set_payer(pg_temp.id('m_dup'),'20222333444',null,null,null,'set-dup')$$,'payer set on the duplicate movement');
select is((select array_agg(buyer_id order by candidate_rank) from public.movement_payer_candidates(pg_temp.id('m_dup'))),array[pg_temp.id('buy_db'),pg_temp.id('buy_da'),pg_temp.id('buy_dc')],'ranked list: link + CUIL, CUIL, DNI');
select is((select array_agg(array_to_string(signals,'+') order by candidate_rank) from public.movement_payer_candidates(pg_temp.id('m_dup'))),array['tax_id+known_link','tax_id','document_number'],'each candidate carries its reasons');
select is((select bool_and(tax_id_check_ok is not null) from public.movement_payer_candidates(pg_temp.id('m_dup'))),true,'payer.view sees the check digit result');
reset role;
select is((select count(*) from public.movement_allocations where movement_id=pg_temp.id('m_dup') and status='suggested'),6::bigint,'suggestions for every candidate, none proposed');
select is((select status from public.received_movements where id=pg_temp.id('m_dup')),'unidentified','a ranked list assigns nothing');

-- daughter pays her father's bond: no match the first time, resolving records the link
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m1'),'27-30111222-5',null,null,'Marta Garcia','set-m1')$$,'daughter payer set');
select is((select count(*) from public.movement_payer_candidates(pg_temp.id('m1'))),0::bigint,'first time: the payer is not a buyer, no candidates');
select lives_ok($$select public.movement_allocate(pg_temp.id('m1'),pg_temp.id('sale_ped'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1_ped'),'amount',50),jsonb_build_object('installment_id',pg_temp.id('i2_ped'),'amount',50)),'alloc-m1')$$,'person resolves by hand');
select lives_ok($$select public.movement_confirm(pg_temp.id('m1'),'confirm-m1')$$,'and confirms');
reset role;
select ok((select l.status='active' and l.confirmed_count=1 and l.last_confirmed_at is not null from public.payer_account_buyers l join public.received_movements m on m.payer_account_id=l.payer_account_id where m.id=pg_temp.id('m1') and l.buyer_id=pg_temp.id('buy_ped')),'link recorded on confirm');
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m2'),'27301112225',null,null,null,'set-m2')$$,'next transfer of the same account');
select is((select array_agg(array_to_string(signals,'+')) from public.movement_payer_candidates(pg_temp.id('m2'))),array['vinculada'],'operator sees only a generic link signal');
select ok((select score is null and linked_confirmed_count is null from public.movement_payer_candidates(pg_temp.id('m2'))),'operator sees neither score nor link count');
select pg_temp.act(2);
select is((select array_agg(array_to_string(signals,'+')) from public.movement_payer_candidates(pg_temp.id('m2'))),array['known_link'],'payer.view sees the known link');
select is((select linked_confirmed_count from public.movement_payer_candidates(pg_temp.id('m2'))),1,'payer.view sees the link count');
select pg_temp.act(3);
select throws_ok($$select * from public.movement_payer_candidates(pg_temp.id('m2'))$$,'42501',null,'collector cannot call movement_payer_candidates');
reset role;
select is((select array_agg(installment_id order by installment_id) from public.movement_allocations where movement_id=pg_temp.id('m2') and status='suggested' and method='payer_account_suggestion'),(select array_agg(x order by x) from unnest(array[pg_temp.id('i3_ped'),pg_temp.id('i4_ped')]) x),'top suggestion: the next open installments of the father bond');
select is((select status from public.received_movements where id=pg_temp.id('m2')),'unidentified','still waits for confirmation');
select is((select array_agg(distinct reason) from public.movement_allocations where movement_id=pg_temp.id('m2') and status='suggested'),array['Candidate 1: vinculada'],'suggestion reason masks the link detail');
select is(public.movement_installment_open(pg_temp.id('i3_ped')),50::numeric,'suggested allocations do not reserve balance');
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_allocate(pg_temp.id('m2'),pg_temp.id('sale_ped'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i3_ped'),'amount',50),jsonb_build_object('installment_id',pg_temp.id('i4_ped'),'amount',50)),'alloc-m2')$$,'person accepts the suggestion');
select lives_ok($$select public.movement_confirm(pg_temp.id('m2'),'confirm-m2')$$,'and confirms');
reset role;
select is((select l.confirmed_count from public.payer_account_buyers l join public.received_movements m on m.payer_account_id=l.payer_account_id where m.id=pg_temp.id('m2') and l.buyer_id=pg_temp.id('buy_ped')),2,'a second confirmation reinforces the link');
select is((select count(*) from public.payer_accounts pa join public.received_movements m on m.payer_account_id=pa.id where m.id in (pg_temp.id('m1'),pg_temp.id('m2'))),2::bigint,'both movements point to the same account row');
select is((select count(distinct payer_account_id) from public.received_movements where id in (pg_temp.id('m1'),pg_temp.id('m2'))),1::bigint,'one account for both transfers');

-- needs_review extension: payer account linked to a buyer of ANOTHER collector
select is((select count(*) from public.movement_claim_conflict_signals(pg_temp.id('m2'),pg_temp.id('cb')) where signal='payer_account_linked_other_collector' and buyer_id=pg_temp.id('buy_ped')),1::bigint,'linked account of another collector raises the signal');
select is((select count(*) from public.movement_claim_conflict_signals(pg_temp.id('m2'),pg_temp.id('ca'))),0::bigint,'no signal for the buyer own collector');
select is((select count(*) from public.movement_claim_conflict_signals(pg_temp.id('m_t'),pg_temp.id('cb'))),0::bigint,'no payer, no signal');
select is((select count(*) from public.movement_claim_conflict_signals((select id from public.received_movements where source_ref='san212-ing'),pg_temp.id('cb')) where signal='payer_cuil_other_collector_buyer' and buyer_id=pg_temp.id('buy_t')),1::bigint,'the CUIL signal now reads the payer account');

-- confirmations in tranches count each tranche once
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m4'),'20123456786',null,null,null,'set-m4')$$,'payer for the tranches movement');
select lives_ok($$select public.movement_allocate(pg_temp.id('m4'),pg_temp.id('sale_da'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1_da'),'amount',50)),'alloc-m4a')$$,'first tranche allocated');
select lives_ok($$select public.movement_confirm(pg_temp.id('m4'),'confirm-m4a')$$,'first tranche confirmed');
select lives_ok($$select public.movement_allocate(pg_temp.id('m4'),pg_temp.id('sale_dc'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1_dc'),'amount',50)),'alloc-m4b')$$,'second tranche allocated');
select lives_ok($$select public.movement_confirm(pg_temp.id('m4'),'confirm-m4b')$$,'second tranche confirmed');
reset role;
select is((select array_agg(l.confirmed_count order by l.buyer_id) from public.payer_account_buyers l join public.received_movements m on m.payer_account_id=l.payer_account_id where m.id=pg_temp.id('m4') and l.buyer_id in (pg_temp.id('buy_da'),pg_temp.id('buy_dc'))),array[1,1],'each tranche counted once (the first buyer is not counted again)');

-- late payer data re-evaluates a weak claim proposal (S1-9)
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values
  (pg_temp.id('m_w'),'installment',pg_temp.id('sale_w'),pg_temp.id('i1_w'),pg_temp.id('plan_w'),50,'proposed','collector_claim_window'),
  (pg_temp.id('m_w'),'installment',pg_temp.id('sale_w'),pg_temp.id('i2_w'),pg_temp.id('plan_w'),50,'proposed','collector_claim_window');
insert into public.movement_claims(claimed_by,collector_id,claimed_amount,claimed_paid_at,sale_id,installments,status,match_kind,movement_id,match_note,matched_at,request_id)
values('b2120000-0000-0000-0000-000000000001',pg_temp.id('cb'),100,now(),pg_temp.id('sale_w'),
  jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1_w'),'amount',50),jsonb_build_object('installment_id',pg_temp.id('i2_w'),'amount',50)),
  'matched','amount_window',pg_temp.id('m_w'),'proposed',now(),'san212-weak');
select is((select status from public.received_movements where id=pg_temp.id('m_w')),'identified','weak claim proposal without payer data');
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m_w'),'27301112224',null,null,null,'set-w')$$,'payer of a buyer of another collector set afterwards');
reset role;
select ok((select needs_review from public.received_movements where id=pg_temp.id('m_w')),'the weak claim now needs a person');
select is((select count(*) from public.movement_allocations where movement_id=pg_temp.id('m_w') and method='collector_claim_window' and status='proposed'),0::bigint,'the weak proposal is released');
select is((select match_note from public.movement_claims where request_id='san212-weak'),'needs_review','the claim records the review');

-- 7 digit DNI, personal prefix only, CUIL = tax_id implies the DNI (no double count)
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m_e'),'27031234569',null,null,null,'set-e')$$,'payer with a 7 digit DNI');
select is((select array_agg(buyer_id order by candidate_rank) from public.movement_payer_candidates(pg_temp.id('m_e'))),array[pg_temp.id('buy_f'),pg_temp.id('buy_e')],'CUIL match ranks above the 7 digit DNI match (leading zeros stripped)');
select is((select array_agg(array_to_string(signals,'+') order by candidate_rank) from public.movement_payer_candidates(pg_temp.id('m_e'))),array['tax_id','document_number'],'CUIL = tax_id does not add the DNI signal');
select pg_temp.act(2);
select is((select score from public.movement_payer_candidates(pg_temp.id('m_e')) where candidate_rank=1),90,'no +40 on top of the CUIL match (wrong digit -10)');
select pg_temp.act(1);
select lives_ok($$select public.movement_set_payer(pg_temp.id('m_co'),'30123456781',null,null,null,'set-co')$$,'company CUIT');
select is((select count(*) from public.movement_payer_candidates(pg_temp.id('m_co'))),0::bigint,'a company CUIT never yields a DNI');
reset role;
select is((select dni_from_tax_id from public.payer_accounts where tax_id='30123456781'),null,'no DNI derived for prefix 30');

-- privacy / RLS
select pg_temp.act(1);
set local role authenticated;
select is((select count(*) from public.payer_accounts),0::bigint,'operator reads no payer account');
select is((select count(*) from public.payer_account_buyers),0::bigint,'operator reads no payer link');
select throws_ok($$insert into public.payer_accounts(tax_id) values('20111111116')$$,'42501',null,'direct payer DML denied');
select throws_ok($$select public.payer_purge(gen_random_uuid(),'x','purge-denied')$$,'42501',null,'operator cannot purge');
select pg_temp.act(3);
select is((select count(*) from public.payer_accounts),0::bigint,'collector reads no payer account');
select is((select count(*) from public.payer_account_buyers),0::bigint,'collector reads no payer link');
select throws_ok($$select public.movement_set_payer(pg_temp.id('m_t'),'20111111116',null,null,null,'set-collector')$$,'42501',null,'collector cannot set a payer');
select pg_temp.act(2);
select ok((select count(*) from public.payer_accounts)>=4,'treasurer reads payer accounts');
select ok((select count(*) from public.payer_account_buyers)>=2,'treasurer reads payer links');
reset role;
select is((select count(*) from public.audit_log where coalesce(old_value::text,'')||coalesce(new_value::text,'') ~ '2730111222[45]|20123456786|20222333444'),0::bigint,'payer identifiers never reach the audit log');

-- unlink: a revoked link is never suggested again
select pg_temp.act(2);
set local role authenticated;
select throws_ok($$select public.payer_unlink((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m2')),pg_temp.id('buy_ped'),'  ','unlink-bad')$$,'22023',null,'unlink needs a reason');
select lives_ok($$select public.payer_unlink((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m2')),pg_temp.id('buy_ped'),'Wrong buyer','unlink-ped')$$,'treasurer unlinks');
select is((select count(*) from public.movement_payer_candidates(pg_temp.id('m2'))),0::bigint,'revoked link is not a candidate');
select throws_ok($$select public.payer_unlink((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m2')),pg_temp.id('buy_ped'),'again','unlink-again')$$,'P0002',null,'already revoked');
reset role;
select ok((select l.status='revoked' and l.revoked_by='b2120000-0000-0000-0000-000000000002' and l.revoked_at is not null from public.payer_account_buyers l join public.received_movements m on m.payer_account_id=l.payer_account_id where m.id=pg_temp.id('m2') and l.buyer_id=pg_temp.id('buy_ped')),'revocation recorded');
select is((select count(*) from public.movement_claim_conflict_signals(pg_temp.id('m2'),pg_temp.id('cb'))),0::bigint,'revoked link raises no signal');
select pg_temp.act(1);
set local role authenticated;
select lives_ok($$select public.movement_set_payer(pg_temp.id('m3'),'27301112225',null,null,null,'set-m3')$$,'same payer again after the unlink');
select lives_ok($$select public.movement_allocate(pg_temp.id('m3'),pg_temp.id('sale_ped'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i5_ped'),'amount',50)),'alloc-m3')$$,'person allocates by hand');
select lives_ok($$select public.movement_confirm(pg_temp.id('m3'),'confirm-m3')$$,'and confirms');
reset role;
select ok((select l.status='revoked' and l.confirmed_count=2 from public.payer_account_buyers l join public.received_movements m on m.payer_account_id=l.payer_account_id where m.id=pg_temp.id('m3') and l.buyer_id=pg_temp.id('buy_ped')),'re-confirming after an unlink keeps the link revoked and does not bump the count');

-- request_id idempotency of link / unlink / purge
select pg_temp.act(2);
set local role authenticated;
select lives_ok($$select public.payer_unlink((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup0')),pg_temp.id('buy_db'),'Wrong buyer','unlink-db')$$,'unlink the duplicates link');
select lives_ok($$select public.payer_link((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup0')),pg_temp.id('buy_db'),'link-db')$$,'a delayed replay of the original link request does not fail');
select lives_ok($$select public.payer_unlink((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup0')),pg_temp.id('buy_db'),'Wrong buyer','unlink-db')$$,'unlink replays by request id');
reset role;
select is((select status from public.payer_account_buyers where payer_account_id=(select payer_account_id from public.received_movements where id=pg_temp.id('m_dup0')) and buyer_id=pg_temp.id('buy_db')),'revoked','the replayed link did not reactivate the revoked link');
select is((select count(*) from public.audit_log where action='payer.link' and request_id='link-db'),1::bigint,'the replay wrote no audit row');
-- purge
insert into public.ingestion_events(source,source_ref,payload,payload_hash,movement_id) values('manual','san212-dup-ev','{"payer":{"tax_id":"20222333444"},"payer_cuil":"20222333444","k":1}',repeat('a',64),pg_temp.id('m_dup'));
select pg_temp.act(4);
set local role authenticated;
select lives_ok($$select public.payer_purge((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup')),'Suppression request','purge-dup')$$,'admin purges an account');
select throws_ok($$select public.payer_purge((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup')),'again','purge-again')$$,'22023',null,'already purged');
select lives_ok($$select public.payer_purge((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup')),'Suppression request','purge-dup')$$,'a purge replay by request id returns without error');
select throws_ok($$select public.payer_link((select pm.payer_account_id from public.received_movements pm where pm.id=pg_temp.id('m_dup')),pg_temp.id('buy_da'),'link-purged')$$,'22023',null,'purged account cannot be linked');
reset role;
select ok((select pa.status='purged' and pa.tax_id is null and pa.cbu is null and pa.alias is null and pa.holder_name is null and pa.dni_from_tax_id is null and pa.purged_at is not null from public.payer_accounts pa join public.received_movements m on m.payer_account_id=pa.id where m.id=pg_temp.id('m_dup')),'purge nulls identifiers and name');
select is((select count(*) from public.payer_account_buyers l join public.received_movements m on m.payer_account_id=l.payer_account_id where m.id=pg_temp.id('m_dup') and l.status='active'),0::bigint,'purge revokes the links');
select is((select count(*) from public.audit_log where action='payer.purge' and entity_id=(select payer_account_id::text from public.received_movements where id=pg_temp.id('m_dup')) and request_id='purge-dup' and reason='Suppression request'),1::bigint,'purge audited with request id and reason');
select is((select payload from public.ingestion_events where source_ref='san212-dup-ev'),'{"k":1}'::jsonb,'purge scrubs the remaining payload copies');
select is((select count(*) from public.movement_allocations where movement_id=pg_temp.id('m_dup') and status='suggested'),0::bigint,'purge releases the suggestions of that payer');
select is((select count(*) from public.movement_allocations where movement_id=pg_temp.id('m_dup') and status='released' and release_reason='Payer purged'),6::bigint,'released with the purge reason');
insert into public.ingestion_events(source,source_ref,payload,payload_hash,movement_id) values('manual','san212-dup-ev2','{"payer_cuil":"20222333444"}',repeat('b',64),pg_temp.id('m_dup'));
select is((select count(*) from public.movement_claim_conflict_signals(pg_temp.id('m_dup'),pg_temp.id('cb'))),0::bigint,'a purged payer is not re-read from a payload');
select throws_ok($$update public.payer_accounts set holder_name='X' where status='purged'$$,'23001',null,'purged account is immutable');
select throws_ok($$delete from public.payer_accounts$$,'23001',null,'no DELETE on payer accounts');
select throws_ok($$delete from public.payer_account_buyers$$,'23001',null,'no DELETE on payer links');
select is((select count(*) from public.movement_payer_candidates_internal(pg_temp.id('m_dup'))),0::bigint,'a purged account suggests nothing');
select * from finish();
rollback;
