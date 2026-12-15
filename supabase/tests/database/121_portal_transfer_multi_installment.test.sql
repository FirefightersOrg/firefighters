begin;
select plan(23);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2220000-0000-0000-0000-00000000000'||n)::uuid,'san222-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2220000-0000-0000-0000-00000000000'||n)::uuid,('a2220000-0000-0000-0000-00000000000'||n)::uuid,'Multi '||n,'san222-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2220000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'admin'),(2,'operator'),(3,'collector'),(4,'collector'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','other','ca','cb','buyer']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2220000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
create function pg_temp.items(text,numeric) returns jsonb language sql stable as $$select jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id($1),'amount_applied',$2))$$;
grant select on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int),pg_temp.items(text,numeric) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
select pg_temp.id(k),'SAN222 '||k,300,6,50,'base_number',pg_temp.day()-100,pg_temp.day()+365 from unnest(array['c','other'])k;
update public.campaigns set status='active' where id in (pg_temp.id('c'),pg_temp.id('other'));
insert into public.collectors(id,display_name,user_profile_id) values
  (pg_temp.id('ca'),'Claims A','b2220000-0000-0000-0000-000000000003'),(pg_temp.id('cb'),'Claims B','b2220000-0000-0000-0000-000000000004');
insert into public.buyers(id,type,first_name,last_name,phone) values(pg_temp.id('buyer'),'individual','Rosa','Paz','123');
-- One sale of bond 77 (collector A) in campaign c, sold 10 days ago: two installments of 50.
with b as (insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,300) returning id)
insert into ids select 'bond',id from b;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('bond'),77,'base');
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('ca') where id=pg_temp.id('bond');
update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=pg_temp.id('bond');
with s as (insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by,sold_at)
  values(pg_temp.id('c'),pg_temp.id('bond'),pg_temp.id('buyer'),pg_temp.id('ca'),'installments',300,'b2220000-0000-0000-0000-000000000001',now()-interval '10 days') returning id)
insert into ids select 'sale',id from s;
with p as (insert into public.payment_plans(sale_id,installment_count,total_amount) values(pg_temp.id('sale'),6,300) returning id)
insert into ids select 'plan',id from p;
insert into public.installments(payment_plan_id,installment_number,due_date,amount) select pg_temp.id('plan'),n,pg_temp.day()+n,50 from generate_series(1,6)n;
insert into ids select 'i'||installment_number,id from public.installments where payment_plan_id=pg_temp.id('plan');
create function pg_temp.items2(text,numeric,text,numeric) returns jsonb language sql stable as $$select jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id($1),'amount_applied',$2),jsonb_build_object('installment_id',pg_temp.id($3),'amount_applied',$4))$$;
grant execute on function pg_temp.items2(text,numeric,text,numeric) to authenticated;
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values
 ('a6220000-0000-0000-0000-000000000001','manual','222-m2','transfer',100,now(),'instant','MULTI2','BOMBEROS'),
 ('a6220000-0000-0000-0000-000000000002','manual','222-m3','transfer',80,now(),'instant','MULTI3','BOMBEROS');
-- MULTI3 is already proposed by hand on installments 5 (50) and 6 (30) of this sale.
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by) values
 ('a6220000-0000-0000-0000-000000000002','installment',pg_temp.id('sale'),pg_temp.id('i5'),pg_temp.id('plan'),50,'proposed','manual','b2220000-0000-0000-0000-000000000001'),
 ('a6220000-0000-0000-0000-000000000002','installment',pg_temp.id('sale'),pg_temp.id('i6'),pg_temp.id('plan'),30,'proposed','manual','b2220000-0000-0000-0000-000000000001');
set local role authenticated;
select pg_temp.act(3);

-- Validation of the split.
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),80,pg_temp.items2('i1',50,'i2',20),'MULTI1',null,'222-sum')$$,'22023','payment applications must equal the payment amount','the split must add up to the transfer amount');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),80,pg_temp.items2('i1',40,'i1',40),'MULTI1',null,'222-dup')$$,'22023','duplicate installment','an installment cannot repeat');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),80,pg_temp.items2('i1',80,'i2',0),'MULTI1',null,'222-zero')$$,'22023','application amount must be positive','every amount must be positive');

-- One notice covers two installments: no movement yet, it stays open and reserves each installment.
select is(public.portal_transfer_claim_submit(pg_temp.id('sale'),80,pg_temp.items2('i1',50,'i2',30),'MULTI1',null,'222-ok')->>'status','open','a notice of two installments waits for its movement');
reset role;
select is((select jsonb_array_length(installments) from public.movement_claims where request_id='222-ok'),2,'the notice keeps both installments');
select is(public.portal_installment_claimed(pg_temp.id('i1')),50.00,'installment 1 is reserved for its part');
select is(public.portal_installment_claimed(pg_temp.id('i2')),30.00,'installment 2 is reserved for its part');
set local role authenticated;
-- Per-installment capacity: installment 2 has 20 left, so 25 there is refused even though installment 3 is free.
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),35,pg_temp.items2('i3',10,'i2',25),'MULTI-OVER',null,'222-over')$$,'23514','payment applications exceed installment amount','one installment over its capacity refuses the whole notice');
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),70,pg_temp.items2('i1',20,'i3',50),'MULTI-OVER2',null,'222-over2')$$,'23514','payment applications exceed installment amount','the first installment of the list is checked too');
select is(public.portal_transfer_claim_submit(pg_temp.id('sale'),20,pg_temp.items('i2',20),'MULTI-FIT',null,'222-fit')->>'status','open','the exact remaining capacity fits');
reset role;
select is((select count(*)::int from public.movement_claims where request_id in ('222-over','222-over2')),0,'refused notices leave no claim');

-- The matcher: one movement of 100 covers installments 3 and 4 (50 each).
set local role authenticated; select pg_temp.act(3);
select is(public.portal_transfer_claim_submit(pg_temp.id('sale'),100,pg_temp.items2('i3',50,'i4',50),'MULTI2',null,'222-m2')->>'status','matched','the notice finds its movement');
reset role;
select is((select match_note from public.movement_claims where request_id='222-m2'),'proposed','the matcher proposes both installments');
select results_eq($$select i.installment_number,a.amount from public.movement_allocations a join public.installments i on i.id=a.installment_id where a.movement_id='a6220000-0000-0000-0000-000000000001' and a.status='proposed' order by 1$$,
  $$values (3,50.00::numeric),(4,50.00)$$,'one movement carries one proposal per installment');
select is(public.portal_installment_claimed(pg_temp.id('i3')),0.00,'a matched notice does not reserve: its proposals do');
-- Administración confirms ONE movement: both installments end paid.
select pg_temp.act(1); set local role authenticated;
select lives_ok($$select public.movement_confirm('a6220000-0000-0000-0000-000000000001','222-confirm')$$,'administración confirms the movement of two installments');
reset role;
select results_eq($$select installment_number,status from public.installments where payment_plan_id=pg_temp.id('plan') and installment_number in (3,4) order by 1$$,$$values (3,'paid'::text),(4,'paid')$$,'both installments are paid');
select is((select count(*)::int from public.payments where id in (select payment_id from public.movement_allocations where movement_id='a6220000-0000-0000-0000-000000000001')),1,'with a single payment');

-- Carve-out per installment: the movement already proposes 50 on installment 5 and 30 on 6; the notice asks the same.
select pg_temp.act(3); set local role authenticated;
-- The same total (80) split differently: installment 6 gets 60 but its proposal is only 30 (20 free + 30 given back = 50): refused.
-- The proposals of installment 5 must not be added to the room of installment 6.
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),80,pg_temp.items2('i5',20,'i6',60),'MULTI3',null,'222-m3-skew')$$,'23514','payment applications exceed installment amount','the proposals given back are summed per installment, not across them');
select is(public.portal_transfer_claim_submit(pg_temp.id('sale'),80,pg_temp.items2('i5',50,'i6',30),'MULTI3',null,'222-m3')->>'status','matched','a notice of the same split as the proposals is accepted');
reset role;
select is((select match_note from public.movement_claims where request_id='222-m3'),'already_allocated','and ends already allocated');
select is((select count(*)::int from public.movement_allocations where movement_id='a6220000-0000-0000-0000-000000000002' and status='proposed'),2,'nothing is duplicated');
-- With a live claim on the movement the carve-out is denied (guard).
set local role authenticated; select pg_temp.act(3);
select throws_ok($$select public.portal_transfer_claim_submit(pg_temp.id('sale'),80,pg_temp.items2('i5',50,'i6',30),'MULTI3',null,'222-m3-again')$$,'23514','payment applications exceed installment amount','a second notice on the same movement is refused');

select * from finish();
rollback;
