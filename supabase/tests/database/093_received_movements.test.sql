begin;
select plan(67);
insert into public.received_movements(id, source, source_ref, method, gross_amount, paid_at, paid_at_precision)
values ('a2030000-0000-0000-0000-000000000001','manual','san203','transfer',100,now(),'instant');
select is((select status from public.received_movements where source_ref='san203'),'unidentified','new movement unidentified');
select throws_ok($$update public.received_movements set status='confirmed' where source_ref='san203'$$,'23001',null,'status is derived');
select throws_ok($$update public.received_movements set gross_amount=1 where source_ref='san203'$$,'23001',null,'facts immutable');
select throws_ok($$delete from public.received_movements where source_ref='san203'$$,'23001',null,'no delete');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number) values ('manual','invalid','transfer',100,now(),'instant','123')$$,'23514',null,'operation needs account');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision) values ('manual','san203','transfer',100,now(),'instant')$$,'23505',null,'source dedup');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision) values ('manual','nan','transfer','NaN',now(),'instant')$$,'23514',null,'no NaN');
insert into public.movement_allocations(id,movement_id,kind,amount,status,method,reason) values ('b2030000-0000-0000-0000-000000000001','a2030000-0000-0000-0000-000000000001','not_applicable',100,'proposed','manual','donation');
select is((select status from public.received_movements where source_ref='san203'),'not_applicable','disposition derives status');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values ('a2030000-0000-0000-0000-000000000001','return',1,'proposed','manual','return')$$,'23514',null,'cannot exceed gross');
select lives_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values ('a2030000-0000-0000-0000-000000000001','return',1,'suggested','manual','suggested return')$$,'a suggested disposition never reserves balance');
select is((select status from public.received_movements where source_ref='san203'),'not_applicable','a suggested disposition does not change the derived status');
select throws_ok($$update public.movement_allocations set amount=1 where id='b2030000-0000-0000-0000-000000000001'$$,'23001',null,'allocation facts immutable');
select throws_ok($$delete from public.movement_allocations where id='b2030000-0000-0000-0000-000000000001'$$,'23001',null,'allocation cannot be deleted');
select ok(not has_table_privilege('authenticated','public.received_movements','INSERT'),'authenticated cannot insert');
select ok(not has_function_privilege('authenticated','public.movement_recompute_status(uuid)','EXECUTE'),'internal helper inaccessible');

-- Every bad row is rolled back by throws_ok; a normal receipt above is the positive control.
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,currency) values ('manual','bad-currency','cash',1,now(),'instant','USD')$$,'23514',null,'currency must be ARS');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,direction) values ('manual','bad-direction','cash',1,now(),'instant','out')$$,'23514',null,'incoming only');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,provider_fee,net_amount,paid_at,paid_at_precision) values ('manual','bad-fee','cash',100,10,95,now(),'instant')$$,'23514',null,'net equals gross minus fee');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,provider_fee,net_amount,paid_at,paid_at_precision) values ('manual','bad-fee-nan','cash',100,'NaN',90,now(),'instant')$$,'23514',null,'fee cannot be NaN');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,net_amount,paid_at,paid_at_precision) values ('manual','bad-net-nan','cash',100,'NaN',now(),'instant')$$,'23514',null,'net cannot be NaN');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,custody) values ('manual','bad-custody','transfer',100,now(),'instant','collector')$$,'23514',null,'collector custody requires cash and collector');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision) values ('collector_cash','future','cash',100,now()+interval '1 day',now(),'date_only')$$,'23514',null,'cash date cannot follow registration');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,reversed_at) values ('manual','bad-reversal','cash',100,now(),'instant',now())$$,'23514',null,'reversal fields together');
insert into public.received_movements(source,source_ref,method,gross_amount,provider_fee,net_amount,paid_at,paid_at_precision,receiving_account,operation_number) values ('manual','dedup-a','transfer',100,10,90,now(),'instant','BANK','A123');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,receiving_account,operation_number) values ('email','dedup-b','transfer',100,now(),'instant','BANK','A123')$$,'23505',null,'cross-source operation dedup');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method) values ('a2030000-0000-0000-0000-000000000001','return',1,'released','manual')$$,'23514',null,'disposition needs reason and release fields');
select throws_ok($$truncate public.ingestion_events$$,'23001',null,'ingestion events cannot be truncated');
select ok(not has_table_privilege('service_role','public.ingestion_events','INSERT'),'service role cannot insert');
select ok(not has_table_privilege('authenticated','public.movement_allocations','UPDATE'),'authenticated cannot update');
select ok(not has_table_privilege('authenticated','public.ingestion_events','DELETE'),'authenticated cannot delete');


insert into auth.users(id,email) select ('a2030000-0000-0000-0000-00000000000' || n)::uuid, 'san203-' || n || '@example.com' from generate_series(2,5) n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2030000-0000-0000-0000-00000000000' || n)::uuid, ('a2030000-0000-0000-0000-00000000000' || n)::uuid, 'SAN203', 'san203-' || n || '@example.com', 'active' from generate_series(2,5) n;
insert into public.user_roles(user_id,role_id) select ('b2030000-0000-0000-0000-00000000000' || v.n)::uuid,r.id from (values (2,'admin'),(3,'operator'),(4,'collector'),(5,'read-only')) v(n,name) join public.roles r on r.name=v.name;
insert into public.ingestion_events(source,source_ref,payload_hash) values ('manual','san203-event',repeat('a',64));
update public.movement_allocations set status='released',released_at=now(),released_by='b2030000-0000-0000-0000-000000000002',release_reason='corrected' where id='b2030000-0000-0000-0000-000000000001';
select is((select status from public.received_movements where source_ref='san203'),'unidentified','release restores unidentified');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values ('a2030000-0000-0000-0000-000000000001','return',100,'proposed','manual','refund')$$,'23514',null,'completed return requires refund reference');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason,refund_reference) values ('a2030000-0000-0000-0000-000000000001','return',100,'proposed','manual','refund','REF1');
select is((select status from public.received_movements where source_ref='san203'),'returned','return uses freed capacity and derives returned');
update public.received_movements set reversed_at=now(),reversed_by='b2030000-0000-0000-0000-000000000002',reversal_reason='reversed' where source_ref='san203';
select is(public.movement_recompute_status('a2030000-0000-0000-0000-000000000001'),'reverted','reversal derives reverted');
select is(public.movement_recompute_status('a2030000-0000-0000-0000-000000000001'),'reverted','reverted is sticky');
select throws_ok($$update public.received_movements set reversed_at=null,reversed_by=null,reversal_reason=null where source_ref='san203'$$,'23001',null,'reversal cannot be erased');
update public.received_movements set verification='declared' where source_ref='san203';
select throws_ok($$update public.received_movements set verification='unverified' where source_ref='san203'$$,'23514',null,'verification cannot be lowered');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a2030000-0000-0000-0000-000000000003","role":"authenticated"}',true);
select is((select count(*)::int from public.received_movements where source_ref='san203'),1,'operator sees movement');
select is((select count(*)::int from public.ingestion_events where source_ref='san203-event'),0,'operator cannot see ingestion');
select throws_ok($$delete from public.received_movements where source_ref='san203'$$,'42501',null,'authenticated cannot delete');
select throws_ok($$update public.received_movements set needs_review=true where source_ref='san203'$$,'42501',null,'authenticated cannot update');
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision) values ('manual','forbidden','cash',1,now(),'instant')$$,'42501',null,'authenticated cannot insert');
select set_config('request.jwt.claims','{"sub":"a2030000-0000-0000-0000-000000000004","role":"authenticated"}',true);
select is((select count(*)::int from public.received_movements where source_ref='san203'),0,'collector cannot see movement');
select set_config('request.jwt.claims','{"sub":"a2030000-0000-0000-0000-000000000005","role":"authenticated"}',true);
select is((select count(*)::int from public.received_movements where source_ref='san203'),0,'read-only cannot see movement');
select set_config('request.jwt.claims','{"sub":"a2030000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select is((select count(*)::int from public.ingestion_events where source_ref='san203-event'),1,'admin sees ingestion');
reset role;


-- Two independent sales exercise the composite FK and campaign pinning.
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode) values
 ('c2030000-0000-0000-0000-000000000001','SAN203 A',100,1,100,'base_number'),
 ('c2030000-0000-0000-0000-000000000002','SAN203 B',100,1,100,'base_number');
insert into public.collectors(id,display_name) values ('d2030000-0000-0000-0000-000000000001','SAN203');
insert into public.buyers(id,type,first_name) values ('e2030000-0000-0000-0000-000000000001','individual','SAN203');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values
 ('f2030000-0000-0000-0000-000000000001','c2030000-0000-0000-0000-000000000001','simple','printed',1,100,'available'),
 ('f2030000-0000-0000-0000-000000000002','c2030000-0000-0000-0000-000000000002','simple','printed',1,100,'available');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values
 ('12030000-0000-0000-0000-000000000001','c2030000-0000-0000-0000-000000000001','f2030000-0000-0000-0000-000000000001','e2030000-0000-0000-0000-000000000001','d2030000-0000-0000-0000-000000000001','installments',100,'b2030000-0000-0000-0000-000000000002'),
 ('12030000-0000-0000-0000-000000000002','c2030000-0000-0000-0000-000000000002','f2030000-0000-0000-0000-000000000002','e2030000-0000-0000-0000-000000000001','d2030000-0000-0000-0000-000000000001','installments',100,'b2030000-0000-0000-0000-000000000002');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values
 ('22030000-0000-0000-0000-000000000001','12030000-0000-0000-0000-000000000001',1,100),
 ('22030000-0000-0000-0000-000000000002','12030000-0000-0000-0000-000000000002',1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values
 ('32030000-0000-0000-0000-000000000001','22030000-0000-0000-0000-000000000001',1,(now() at time zone 'America/Argentina/Buenos_Aires')::date,100),
 ('32030000-0000-0000-0000-000000000002','22030000-0000-0000-0000-000000000002',1,(now() at time zone 'America/Argentina/Buenos_Aires')::date,100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values ('42030000-0000-0000-0000-000000000001','manual','installment-test','transfer',100,now(),'instant');
insert into public.movement_allocations(id,movement_id,kind,sale_id,payment_plan_id,installment_id,amount,status,method) values ('52030000-0000-0000-0000-000000000001','42030000-0000-0000-0000-000000000001','installment','12030000-0000-0000-0000-000000000001','22030000-0000-0000-0000-000000000001','32030000-0000-0000-0000-000000000001',50,'proposed','manual');
select is((select status from public.received_movements where source_ref='installment-test'),'identified','proposal derives identified');
select is((select campaign_id from public.received_movements where source_ref='installment-test'),'c2030000-0000-0000-0000-000000000001'::uuid,'first proposal pins campaign');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,sale_id,payment_plan_id,installment_id,amount,status,method) values ('42030000-0000-0000-0000-000000000001','installment','12030000-0000-0000-0000-000000000002','22030000-0000-0000-0000-000000000002','32030000-0000-0000-0000-000000000002',50,'proposed','manual')$$,'23514',null,'different campaign refused');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,sale_id,payment_plan_id,installment_id,amount,status,method) values ('42030000-0000-0000-0000-000000000001','installment','12030000-0000-0000-0000-000000000002','22030000-0000-0000-0000-000000000001','32030000-0000-0000-0000-000000000001',50,'suggested','manual')$$,'23503',null,'plan must belong to sale');
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,created_by) values ('62030000-0000-0000-0000-000000000001','c2030000-0000-0000-0000-000000000001','12030000-0000-0000-0000-000000000001','d2030000-0000-0000-0000-000000000001','e2030000-0000-0000-0000-000000000001',50,'transfer','b2030000-0000-0000-0000-000000000002');
update public.movement_allocations set status='applied',payment_id='62030000-0000-0000-0000-000000000001' where id='52030000-0000-0000-0000-000000000001';
select is((select status from public.received_movements where source_ref='installment-test'),'partially_applied','partial application derives status');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason,refund_reference) values ('42030000-0000-0000-0000-000000000001','return',50,'proposed','manual','remainder','REF2');
select is((select status from public.received_movements where source_ref='installment-test'),'confirmed','applied installment and returned remainder derive confirmed');


-- Dispositions can leave a remainder or combine into a completed outcome.
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
 ('82030000-0000-0000-0000-000000000001','manual','partial-disposition-na','transfer',100,now(),'instant'),
 ('82030000-0000-0000-0000-000000000002','manual','partial-disposition-return','transfer',100,now(),'instant');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values
 ('82030000-0000-0000-0000-000000000001','not_applicable',40,'proposed','manual','donation');
select is((select status from public.received_movements where source_ref='partial-disposition-na'),'partially_applied','partial not-applicable disposition remains in inbox');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason,refund_reference) values
 ('82030000-0000-0000-0000-000000000002','return',40,'proposed','manual','refund','REF3');
select is((select status from public.received_movements where source_ref='partial-disposition-return'),'partially_applied','partial return remains in inbox');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason,refund_reference) values
 ('82030000-0000-0000-0000-000000000001','return',60,'proposed','manual','refund','REF4');
select is((select status from public.received_movements where source_ref='partial-disposition-na'),'returned','completed mixed dispositions with a return derive returned');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values
 ('82030000-0000-0000-0000-000000000002','not_applicable',60,'proposed','manual','donation');
select is((select status from public.received_movements where source_ref='partial-disposition-return'),'returned','return takes precedence regardless of insertion order');

-- SAN-221: suggestions of the review of #227.
select throws_ok($$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,status) values ('manual','born-confirmed','transfer',100,now(),'instant','confirmed')$$,'23514','status is derived','a movement is always born unidentified');
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode) values
 ('c2210000-0000-0000-0000-000000000001','SAN221 A',100,1,100,'base_number'),('c2210000-0000-0000-0000-000000000002','SAN221 B',100,1,100,'base_number');
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,campaign_id) values
 ('92210000-0000-0000-0000-000000000001','manual','san221-campaign','transfer',100,now(),'instant','c2210000-0000-0000-0000-000000000001');
select throws_ok($$update public.received_movements set campaign_id='c2210000-0000-0000-0000-000000000002' where id='92210000-0000-0000-0000-000000000001'$$,'23001','movement campaign is immutable','the campaign of a movement is immutable once set');
insert into public.movement_allocations(id,movement_id,kind,amount,status,method,reason) values ('b2210000-0000-0000-0000-000000000001','92210000-0000-0000-0000-000000000001','not_applicable',30,'proposed','manual','donation');
select throws_ok($$update public.movement_allocations set status='suggested' where id='b2210000-0000-0000-0000-000000000001'$$,'23514','invalid allocation transition','an allocation cannot go back from proposed to suggested');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values ('92210000-0000-0000-0000-000000000001','not_applicable',10,'applied','manual','born applied')$$,'23514','a new allocation must be suggested or proposed','an allocation is never born applied outside a correction or the backfill');
select throws_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason,payment_id) values ('92210000-0000-0000-0000-000000000001','not_applicable',10,'proposed','manual','with payment',gen_random_uuid())$$,'23514',null,'only an installment allocation names a payment');
update public.movement_allocations set status='released',released_by=(select id from public.profiles limit 1),released_at=now(),release_reason='SAN221' where id='b2210000-0000-0000-0000-000000000001';
select throws_ok($$update public.movement_allocations set release_reason='otro' where id='b2210000-0000-0000-0000-000000000001'$$,'23001','released allocations are frozen','a released allocation is frozen');
update public.received_movements set reversed_at=now(),reversed_by=(select id from public.profiles limit 1),reversal_reason='SAN221' where id='92210000-0000-0000-0000-000000000001';
select throws_ok($$insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values ('92210000-0000-0000-0000-000000000001','not_applicable',10,'proposed','manual','after revert')$$,'55000','movement is reverted','nothing new is reserved on a reverted movement');
-- ingestion_events
insert into public.ingestion_events(id,source,source_ref,payload,payload_hash) values
 ('e2210000-0000-0000-0000-000000000001','manual','san221-event','{"payer":"X","amount":1}',repeat('a',64));
select throws_ok($$insert into public.ingestion_events(source,source_ref,payload_hash) values ('manual','san221-event',repeat('b',64))$$,'23505',null,'the same (source, source_ref) is one event');
select throws_ok($$insert into public.ingestion_events(source,source_ref,payload_hash) values ('manual','san221-bad-hash','ABC')$$,'23514',null,'the payload hash is a sha-256 hex digest');
select throws_ok($$update public.ingestion_events set payload_hash=repeat('c',64) where id='e2210000-0000-0000-0000-000000000001'$$,'23001','ingestion event facts are immutable','the payload hash is immutable');
select throws_ok($$update public.ingestion_events set source_ref='other' where id='e2210000-0000-0000-0000-000000000001'$$,'23001',null,'the source reference is immutable');
select throws_ok($$update public.ingestion_events set received_at=now()-interval '1 day' where id='e2210000-0000-0000-0000-000000000001'$$,'23001',null,'the receipt time is immutable');
select lives_ok($$update public.ingestion_events set payload=payload-'payer',status='processed',processed_at=now() where id='e2210000-0000-0000-0000-000000000001'$$,'the payload can still be scrubbed and the status advanced');

select * from finish();
rollback;
