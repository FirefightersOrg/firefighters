begin;
select plan(26);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2140000-0000-0000-0000-00000000000'||n)::uuid,'san214-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2140000-0000-0000-0000-00000000000'||n)::uuid,('a2140000-0000-0000-0000-00000000000'||n)::uuid,'Claims '||n,'san214-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2140000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'admin'),(2,'operator'),(3,'collector'),(4,'collector'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','other','ca','cb','buyer']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2140000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
create function pg_temp.items(text,numeric) returns jsonb language sql stable as $$select jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id($1),'amount_applied',$2))$$;
grant select on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int),pg_temp.items(text,numeric) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
select pg_temp.id(k),'SAN214 '||k,100,2,50,'base_number',pg_temp.day()-100,pg_temp.day()+365 from unnest(array['c','other'])k;
update public.campaigns set status='active' where id in (pg_temp.id('c'),pg_temp.id('other'));
insert into public.collectors(id,display_name,user_profile_id) values
  (pg_temp.id('ca'),'Claims A','b2140000-0000-0000-0000-000000000003'),(pg_temp.id('cb'),'Claims B','b2140000-0000-0000-0000-000000000004');
insert into public.buyers(id,type,first_name,last_name,phone) values(pg_temp.id('buyer'),'individual','Rosa','Paz','123');
-- One sale of bond 77 (collector A) in campaign c, sold 10 days ago: two installments of 50.
with b as (insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id)
insert into ids select 'bond',id from b;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('bond'),77,'base');
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('ca') where id=pg_temp.id('bond');
update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=pg_temp.id('bond');
with s as (insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by,sold_at)
  values(pg_temp.id('c'),pg_temp.id('bond'),pg_temp.id('buyer'),pg_temp.id('ca'),'installments',100,'b2140000-0000-0000-0000-000000000001',now()-interval '10 days') returning id)
insert into ids select 'sale',id from s;
with p as (insert into public.payment_plans(sale_id,installment_count,total_amount) values(pg_temp.id('sale'),2,100) returning id)
insert into ids select 'plan',id from p;
insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('plan'),1,pg_temp.day(),50),(pg_temp.id('plan'),2,pg_temp.day()+30,50);
insert into ids select 'i'||installment_number,id from public.installments where payment_plan_id=pg_temp.id('plan');
-- An unidentified transfer of 20 made two hours ago: the time-based notice below finds it.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision)
values('manual','214-window','transfer',20,now()-interval '2 hours','instant');
insert into ids select 'm-window',id from public.received_movements where source_ref='214-window';

-- Grants.
select ok(has_function_privilege('authenticated','public.portal_transfer_claim_submit(uuid,numeric,jsonb,text,timestamptz,text)','execute'),'authenticated may submit a notice');
select ok(not has_function_privilege('anon','public.portal_transfer_claim_submit(uuid,numeric,jsonb,text,timestamptz,text)','execute'),'anon may not submit a notice');
select ok(has_function_privilege('authenticated','public.portal_my_transfer_claims(uuid)','execute'),'authenticated may read own notices');
select ok(not has_function_privilege('anon','public.portal_my_transfer_claims(uuid)','execute'),'anon may not read notices');

set local role authenticated;
-- Permissions and scope.
select pg_temp.act(2);
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),'OP-1',null,'214-op')$$,'42501',null,'an operator cannot notify a transfer');
select throws_ok($$select * from public.portal_my_transfer_claims(pg_temp.id('c'))$$,'42501',null,'an operator does not read portal notices');
select pg_temp.act(4);
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),'OP-1',null,'214-foreign')$$,'P0002',null,'another collector''s sale answers not found');

-- Validation.
select pg_temp.act(3);
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),'  ',null,'214-bad-1')$$,'22023','operation number or time of the transfer is required','without operation number the time is required');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),null,now()+interval '1 hour','214-bad-2')$$,'22023','transfer time cannot be in the future','a time in the future is refused');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),null,now()-interval '20 days','214-bad-3')$$,'22023','payment date cannot be before the sale date','a time before the sale is refused');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',25),'OP-1',null,'214-bad-4')$$,'22023','payment applications must equal the payment amount','the items add up to the amount');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),60,pg_temp.items('i1',60),'OP-1',null,'214-bad-5')$$,'23514','payment applications exceed installment amount','an amount above the installment balance is refused');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),' --- ',now()-interval '1 hour','214-bad-6')$$,'22023','invalid operation number','a typed number without letters or digits is refused, not ignored');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),'OP-1',null,'')$$,'22023','invalid request id','a request id is required');

-- A notice with the operation number: no movement yet, it stays open and reserves the balance.
select is(public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),'op 1-a',null,'214-op')->>'status','open','a notice with an operation number waits for its movement');
select is(public.portal_transfer_claim_submit(pg_temp.id('sale'),30,pg_temp.items('i1',30),'op 1-a',null,'214-op')->>'replay','true','the same request answers with the same notice');
reset role;
select is((select count(*)::int from public.movement_claims where request_id='214-op'),1,'a replay creates nothing');
set local role authenticated;
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),10,pg_temp.items('i2',10),'OP1A',null,'214-op-again')$$,'23505',null,'the same operation number cannot be notified twice while active');
-- 30 of installment 1 are reserved by the open notice: only 20 are left.
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),25,pg_temp.items('i1',25),null,now()-interval '2 hours','214-over')$$,'23514','payment applications exceed installment amount','an open notice reserves its installment balance');

-- A notice with amount and time finds the unidentified movement of the same amount.
select is(public.portal_transfer_claim_submit(pg_temp.id('sale'),20,pg_temp.items('i1',20),null,now()-interval '2 hours 10 minutes','214-window')->>'status','matched','a notice by amount and time finds its movement');

-- The reader: own notices of the campaign, newest first, with bond and installments.
-- Both notices share now() (one transaction): compared in amount order, not by creation time.
select results_eq($$select status,operation_number,amount,bond_number,installment_numbers from public.portal_my_transfer_claims(pg_temp.id('c')) order by amount$$,
  $$values ('matched'::text,null::text,20.00::numeric,77,array[1]),('open','OP1A',30.00,77,array[1])$$,'the collector reads its notices with bond and installments');
select is((select count(*)::int from public.portal_my_transfer_claims(pg_temp.id('other'))),0,'another campaign has no notices');
select pg_temp.act(4);
select is((select count(*)::int from public.portal_my_transfer_claims(pg_temp.id('c'))),0,'another collector reads none of them');

-- Once administración confirms the movement, the notice reads confirmed.
select pg_temp.act(1);
select lives_ok($$select public.movement_confirm(pg_temp.id('m-window'),'214-confirm')$$,'administración confirms the matched movement');
select pg_temp.act(3);
select is((select status from public.portal_my_transfer_claims(pg_temp.id('c')) where amount=20),'confirmed','a confirmed notice reads confirmed');
select is((select status from public.portal_my_transfer_claims(pg_temp.id('c')) where amount=30),'open','the open notice is still open');

select * from finish();
rollback;
