begin;
select plan(49);
insert into auth.users(id,email) select ('a2060000-0000-0000-0000-00000000000'||n)::uuid,'san206-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2060000-0000-0000-0000-00000000000'||n)::uuid,('a2060000-0000-0000-0000-00000000000'||n)::uuid,'SAN206','san206-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2060000-0000-0000-0000-00000000000'||v.n)::uuid,r.id from (values(1,'operator'),(2,'treasurer'),(3,'collector'),(4,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null);
insert into ids select k,gen_random_uuid() from unnest(array['c','buyer','collector','b1','b2','s1','s2','p1','p2','i1','i2','i3','m1','m2','m3','m4','m5','m6','m7','m8']) k;
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.act(int) returns text language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2060000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant execute on function pg_temp.id(text),pg_temp.act(int) to authenticated;
grant select on ids to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values(pg_temp.id('c'),'SAN206',100,2,50,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.buyers(id,type,first_name) values(pg_temp.id('buyer'),'individual','SAN206');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'SAN206');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) select pg_temp.id(k),pg_temp.id('c'),'simple','printed',1,100,'available' from unnest(array['b1','b2'])k;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b1'),123,'base'),(pg_temp.id('c'),pg_temp.id('b2'),456,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) select pg_temp.id(s),pg_temp.id('c'),pg_temp.id(b),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b2060000-0000-0000-0000-000000000001' from (values('s1','b1'),('s2','b2'))v(s,b);
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('p1'),pg_temp.id('s1'),2,100),(pg_temp.id('p2'),pg_temp.id('s2'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('i1'),pg_temp.id('p1'),1,'2026-01-01',50),(pg_temp.id('i2'),pg_temp.id('p1'),2,'2026-02-01',50),(pg_temp.id('i3'),pg_temp.id('p2'),1,'2026-01-01',100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) select pg_temp.id(k),'manual','san206-'||k,'transfer',100,now(),'instant' from unnest(array['m1','m2','m3','m4','m5','m6','m7','m8'])k;
update public.received_movements set needs_review=true,review_reason='conflict' where id=pg_temp.id('m3');
insert into public.movement_allocations(movement_id,kind,amount,status,method,reason) values(pg_temp.id('m8'),'not_applicable',10,'proposed','manual','fixture');
update public.movement_allocations set status='applied' where movement_id=pg_temp.id('m8');
set local role authenticated;
select pg_temp.act(1);
select throws_ok($$select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('m8')),'reason','206-applied')$$,'22023',null,'applied allocation cannot be released');
select lives_ok($$select public.movement_allocate(pg_temp.id('m1'),pg_temp.id('s1'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1'),'amount',50)),'206-allocate')$$,'operator allocates');
select is((select status from public.received_movements where id=pg_temp.id('m1')),'identified','identified');
select is((select collector_id from public.received_movements where id=pg_temp.id('m1')),pg_temp.id('collector'),'collector set');
select throws_ok($$select public.movement_allocate(pg_temp.id('m2'),pg_temp.id('s1'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1'),'amount',1)),'206-over')$$,'22023',null,'proposed balance reserved');
select throws_ok($$select public.movement_allocate(pg_temp.id('m2'),pg_temp.id('s1'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i2'),'amount',51)),'206-over2')$$,'22023',null,'open balance exceeded');
select throws_ok($$select public.movement_allocate(pg_temp.id('m2'),pg_temp.id('s1'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i3'),'amount',1)),'206-sale')$$,'22023',null,'other sale refused');
select throws_ok($$select public.movement_allocate(pg_temp.id('m3'),pg_temp.id('s1'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i2'),'amount',1)),'206-review')$$,'22023',null,'review refused');
select throws_ok($$select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('m1')),' ','206-release')$$,'22023',null,'release reason required');
select lives_ok($$select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('m1')),'error','206-release')$$,'release');
select is((select status from public.received_movements where id=pg_temp.id('m1')),'unidentified','release restores status');
select lives_ok($$select public.movement_allocate(pg_temp.id('m2'),pg_temp.id('s1'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1'),'amount',50)),'206-reuse')$$,'release frees balance');
select throws_ok($$select public.movement_dispose(pg_temp.id('m4'),'return',null,'refund','ref','206-denied')$$,'42501',null,'operator cannot dispose');
select throws_ok($$select public.movement_review_clear(pg_temp.id('m4'),'reviewed','206-clear-bad')$$,'22023',null,'clear requires flag');
select lives_ok($$select public.movement_review_clear(pg_temp.id('m3'),'reviewed','206-clear')$$,'clear review');
select ok((select not needs_review and review_reason is null from public.received_movements where id=pg_temp.id('m3')),'review cleared');
select pg_temp.act(3);
select throws_ok($$select public.movement_allocate(pg_temp.id('m4'),pg_temp.id('s1'),'[]','206-denied-collector')$$,'42501',null,'collector denied');
select pg_temp.act(4);
select throws_ok($$select public.movement_allocate(pg_temp.id('m4'),pg_temp.id('s1'),'[]','206-denied-read')$$,'42501',null,'reader denied');
select pg_temp.act(2);
select throws_ok($$select public.movement_dispose(pg_temp.id('m4'),'return',null,'refund',null,'206-ref')$$,'22023',null,'refund reference required');
select lives_ok($$select public.movement_dispose(pg_temp.id('m4'),'return',null,'refund','ref','206-return')$$,'treasurer returns');
select is((select status from public.received_movements where id=pg_temp.id('m4')),'returned','return status');
select pg_temp.act(1);
select throws_ok($$select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('m4')),'undo','206-denied-release')$$,'42501',null,'operator cannot release a return');
select pg_temp.act(2);
select lives_ok($$select public.movement_dispose(pg_temp.id('m5'),'not_applicable',null,'donation',null,'206-na')$$,'not applicable');
select is((select status from public.received_movements where id=pg_temp.id('m5')),'not_applicable','not applicable status');
select lives_ok($$select public.movement_dispose(pg_temp.id('m6'),'not_applicable',25,'donation',null,'206-part')$$,'partial disposition');
select is((select status from public.received_movements where id=pg_temp.id('m6')),'partially_applied','partial status');
select lives_ok($$select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('m6')),'undo','206-release-na')$$,'treasurer releases a disposition');
select is((select status from public.received_movements where id=pg_temp.id('m6')),'unidentified','release of a disposition restores status');
reset role;
select is((select old_value->>'review_reason' from public.audit_log where request_id='206-clear'),'conflict','previous reason audited');
select is((select count(*)::int from public.audit_log where request_id='206-allocate'),1,'allocation audit request');
select is((select count(*)::int from public.audit_log where request_id like '206-denied%'),0,'denials do not audit');
select ok(not has_table_privilege('authenticated','public.movement_allocations','INSERT'),'direct writes forbidden');
select ok(not has_function_privilege('authenticated','public.movement_identify_deterministic(uuid)','EXECUTE'),'rule internal');
-- Release reservation before testing deterministic matches.
update public.movement_allocations set status='released',released_by='b2060000-0000-0000-0000-000000000001',released_at=now(),release_reason='fixture' where movement_id=pg_temp.id('m2');
select public.movement_ingest('email','206-rule-one',50,'ARS',now(),'instant','in',null,null,null,'bono 0123','{}','{}','unverified','transfer',null,null,'206-rule-one');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='206-rule-one') and method='rule_concept_bond'),1,'one installment identified');
select public.movement_ingest('email','206-rule-ambiguous',50,'ARS',now(),'instant','in',null,null,null,'bonos 0123 y 456','{}','{}','unverified','transfer',null,null,'206-rule-ambiguous');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='206-rule-ambiguous')),0,'two bonds ambiguous');
select public.movement_ingest('email','206-rule-none',13,'ARS',now(),'instant','in',null,null,null,'bono 0123','{}','{}','unverified','transfer',null,null,'206-rule-none');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='206-rule-none')),0,'unmatched amount');
update public.movement_allocations set status='released',released_by='b2060000-0000-0000-0000-000000000001',released_at=now(),release_reason='fixture' where movement_id=(select id from public.received_movements where source_ref='206-rule-one');
select public.movement_ingest('email','206-rule-one',50,'ARS',now(),'instant','in',null,null,null,'bono 0123','{}','{}','unverified','transfer',null,null,'206-rule-replay');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='206-rule-one') and status='proposed'),0,'replay does not run rule');
select public.movement_ingest('email','206-rule-two',100,'ARS',now(),'instant','in',null,null,null,'bono 0123','{}','{}','unverified','transfer',null,null,'206-rule-two');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='206-rule-two') and method='rule_concept_bond'),2,'two oldest installments');
select is((select count(*)::int from public.audit_log where request_id='206-rule-two'),1,'automatic identification included in creation audit');



-- SAN-221: suggestions of the review of #229.
reset role;
insert into ids select k,gen_random_uuid() from unnest(array['c2','c3','b9','s9','p9','i9a','i9b','bx','sx','px','ix','b7','s7','p7','i7','b8','s8','p8','i8','i8b','m9','m10','m11','m12']) k;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values
 (pg_temp.id('c2'),'SAN221 B',200,2,100,'base_number',now()-interval '1 day',now()+interval '1 year'),
 (pg_temp.id('c3'),'SAN221 C',40,1,40,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id in (pg_temp.id('c2'),pg_temp.id('c3'));
create function pg_temp.sale(camp text,b text,s text,pl text,num int,amounts numeric[],keys text[]) returns void language plpgsql as $$
declare k int;
begin
  insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(pg_temp.id(b),pg_temp.id(camp),'simple','printed',1,(select sum(x) from unnest(amounts) x),'available');
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id(camp),pg_temp.id(b),num,'base');
  insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(pg_temp.id(s),pg_temp.id(camp),pg_temp.id(b),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',(select sum(x) from unnest(amounts) x),'b2060000-0000-0000-0000-000000000001');
  insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id(pl),pg_temp.id(s),array_length(amounts,1),(select sum(x) from unnest(amounts) x));
  for k in 1..array_length(amounts,1) loop
    insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id(keys[k]),pg_temp.id(pl),k,date '2026-01-01'+k*30,amounts[k]);
  end loop;
end $$;
select pg_temp.sale('c2','b9','s9','p9',789,array[100,100]::numeric[],array['i9a','i9b']);
select pg_temp.sale('c','bx','sx','px',789,array[100]::numeric[],array['ix']);
select pg_temp.sale('c3','b7','s7','p7',321,array[40]::numeric[],array['i7']);
select pg_temp.sale('c2','b8','s8','p8',888,array[100,100]::numeric[],array['i8','i8b']);
update public.sales set status='annulled' where id=pg_temp.id('s8');
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,campaign_id) values
 (pg_temp.id('m9'),'manual','san221-m9','transfer',150,now(),'instant',null),
 (pg_temp.id('m10'),'manual','san221-m10','transfer',100,now(),'instant',pg_temp.id('c')),
 (pg_temp.id('m11'),'manual','san221-m11','transfer',100,now(),'instant',null),
 (pg_temp.id('m12'),'manual','san221-m12','transfer',100,now(),'instant',null);
set local role authenticated;
select pg_temp.act(1);
select throws_ok($$select public.movement_allocate(pg_temp.id('m9'),pg_temp.id('s9'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i9a'),'amount',100),jsonb_build_object('installment_id',pg_temp.id('i9b'),'amount',100)),'221-over-gross')$$,null,null,'allocations adding up to more than the movement are refused');
select is((select count(*)::int from public.movement_allocations where movement_id=pg_temp.id('m9')),0,'and nothing is reserved');
select throws_ok($$select public.movement_allocate(pg_temp.id('m10'),pg_temp.id('s9'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i9a'),'amount',100)),'221-other-campaign')$$,null,null,'a movement of one campaign is not allocated to a sale of another');
select throws_ok($$select public.movement_allocate(pg_temp.id('m11'),pg_temp.id('s8'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i8'),'amount',100)),'221-annulled')$$,'22023','invalid sale','an annulled sale is refused');
select pg_temp.act(2);
select throws_ok($$select public.movement_dispose(pg_temp.id('m12'),'not_applicable',150,'donation',null,'221-dispose-over')$$,'22023','disposition exceeds the remainder','a disposition larger than the remainder has its own message');
reset role;
-- concept rule: the same bond number in two active campaigns is ambiguous; a number needs a word before it
select public.movement_ingest('email','221-two-campaigns',100,'ARS',now(),'instant','in',null,null,null,'bono 789','{}','{}','unverified','transfer',null,null,'221-two-campaigns');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='221-two-campaigns') and status='proposed'),0,'the same bond number in two active campaigns proposes nothing');
select public.movement_ingest('email','221-cuota',40,'ARS',now(),'instant','in',null,null,null,'pago cuota 321 de 2026','{}','{}','unverified','transfer',null,null,'221-cuota');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='221-cuota') and method='rule_concept_bond'),0,'«cuota 321» is not a bond number');
select public.movement_ingest('email','221-bare',40,'ARS',now(),'instant','in',null,null,null,' 0321 ','{}','{}','unverified','transfer',null,null,'221-bare');
select is((select count(*)::int from public.movement_allocations where movement_id=(select id from public.received_movements where source_ref='221-bare') and method='rule_concept_bond'),1,'a concept that is only the number is a bond number');
select is(array(select public.movement_concept_bond_numbers('Pago bonos 12 y 015, N° 7, cuota 2 de 2026') x order by x),array[7,12,15],'the parser takes numbers after a bond word, lists included');
select is(array(select public.movement_concept_bond_numbers('bono 12 - 2024, bono 13 10/05') x order by x),array[12,13],'«-» and «/» do not join a list: dates and ranges are not bond numbers');

select * from finish();
rollback;
