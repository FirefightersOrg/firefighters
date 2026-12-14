-- SAN-221 (part 4): one payment per confirmation batch (design 5.8) and the audited campaign clear of a movement.
begin;
select plan(28);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2210000-0000-0000-0000-0000000004'||n)::uuid,'san221-p4-'||n||'@example.com' from generate_series(10,12)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2210000-0000-0000-0000-0000000004'||n)::uuid,('a2210000-0000-0000-0000-0000000004'||n)::uuid,'SAN221 '||n,'san221-p4-'||n||'@example.com','active' from generate_series(10,12)n;
insert into public.user_roles(user_id,role_id) select ('b2210000-0000-0000-0000-0000000004'||v.n)::uuid,r.id from (values(10,'admin'),(11,'operator'),(12,'collector'))v(n,name) join public.roles r on r.name=v.name;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2210000-0000-0000-0000-0000000004%s","role":"authenticated"}',$1),true)$$;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','c2','col','buyer','b','s','pp','i1','i2','b2','s2','pp2','i3','i3b','m','mc','b3','s3','pp3','i4','i5','b4','s4','pp4','i6','i7','mr','md']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant select on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.act(int) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values
 (pg_temp.id('c'),'SAN221 P4',200,2,100,'base_number',current_date-100,current_date+365),
 (pg_temp.id('c2'),'SAN221 P4 B',200,2,100,'base_number',current_date-100,current_date+365);
update public.campaigns set status='active' where id in (pg_temp.id('c'),pg_temp.id('c2'));
insert into public.collectors(id,display_name) values(pg_temp.id('col'),'SAN221 P4');
insert into public.buyers(id,type,first_name) values(pg_temp.id('buyer'),'individual','SAN221 P4');
create function pg_temp.sale(camp text,b text,s text,pp text,ia text,ib text,num int) returns void language plpgsql as $$
begin
  insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id(b),pg_temp.id(camp),'simple','printed',1,200);
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id(camp),pg_temp.id(b),num,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('col') where id=pg_temp.id(b);
  update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=pg_temp.id(b);
  insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by) values(pg_temp.id(s),pg_temp.id(camp),pg_temp.id(b),pg_temp.id('buyer'),pg_temp.id('col'),'installments',200,'2026-01-01','b2210000-0000-0000-0000-000000000410');
  insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id(pp),pg_temp.id(s),2,200);
  insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id(ia),pg_temp.id(pp),1,'2026-02-01',100),(pg_temp.id(ib),pg_temp.id(pp),2,'2026-03-01',100);
end $$;
select pg_temp.sale('c','b','s','pp','i1','i2',41);
select pg_temp.sale('c2','b2','s2','pp2','i3','i3b',42);
select pg_temp.sale('c','b3','s3','pp3','i4','i5',43);
select pg_temp.sale('c','b4','s4','pp4','i6','i7',44);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
 (pg_temp.id('m'),'manual','san221-p4-m','transfer',150,now()-interval '1 day','instant'),
 (pg_temp.id('mc'),'manual','san221-p4-mc','transfer',80,now()-interval '1 day','instant'),
 (pg_temp.id('mr'),'manual','san221-p4-mr','transfer',150,now()-interval '1 day','instant');
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,campaign_id) values
 (pg_temp.id('md'),'manual','san221-p4-md','transfer',60,now()-interval '1 day','instant',pg_temp.id('c'));

-- 1. Design 5.8: the buyer paid 150 for an installment of 100; the remainder later goes to the next installment.
select pg_temp.act(11); set local role authenticated;
select lives_ok($$select public.movement_allocate(pg_temp.id('m'),pg_temp.id('s'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1'),'amount',100)),'221-p4-a1')$$,'first batch: 100 to installment 1');
select lives_ok($$select public.movement_confirm(pg_temp.id('m'),'221-p4-c1')$$,'and it is confirmed');
reset role;
select is((select status from public.received_movements where id=pg_temp.id('m')),'partially_applied','50 remain on the movement');
select pg_temp.act(11); set local role authenticated;
select lives_ok($$select public.movement_allocate(pg_temp.id('m'),pg_temp.id('s'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i2'),'amount',50)),'221-p4-a2')$$,'the remainder is proposed to installment 2 of the same sale');
select lives_ok($$select public.movement_confirm(pg_temp.id('m'),'221-p4-c2')$$,'and the second batch is confirmed');
reset role;
select results_eq($$select amount from public.payments where received_movement_id=pg_temp.id('m') and sale_id=pg_temp.id('s') and status='confirmed' order by amount$$,
  $$values (50.00::numeric(12,2)),(100.00::numeric(12,2))$$,'one payment per batch for the same sale');
select is((select status from public.received_movements where id=pg_temp.id('m')),'confirmed','the movement is fully applied');
select results_eq($$select status from public.installments where id in (pg_temp.id('i1'),pg_temp.id('i2')) order by installment_number$$,
  $$values ('paid'::text),('pending'::text)$$,'installment 1 paid, installment 2 partly paid');
select pg_temp.act(11); set local role authenticated;
select lives_ok($$select public.movement_confirm(pg_temp.id('m'),'221-p4-c2')$$,'a retried second batch is answered from its audit');
reset role;
select is((select count(*)::int from public.payments where received_movement_id=pg_temp.id('m') and status='confirmed'),2,'and creates no third payment');

-- A payment can be reassociated to a sale the same movement already paid, while it has room.
select pg_temp.act(11); set local role authenticated;
select public.movement_allocate(pg_temp.id('mr'),pg_temp.id(s),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id(i),'amount',a)),'221-p4-mr-'||s)
from (values('s3','i4',100),('s4','i6',50))v(s,i,a);
select public.movement_confirm(pg_temp.id('mr'),'221-p4-mr-c');
select pg_temp.act(10);
select lives_ok(format($$select public.payment_reassociate_transfer(%L,pg_temp.id('s3'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i5'),'amount_applied',50)),'Bono equivocado','221-p4-reassoc')$$,
  (select id from public.payments where received_movement_id=pg_temp.id('mr') and sale_id=pg_temp.id('s4') and status='confirmed')),
  'the payment of s4 moves to s3, which the movement already paid');
reset role;
select is((select count(*)::int from public.payments where received_movement_id=pg_temp.id('mr') and sale_id=pg_temp.id('s3') and status='confirmed'),2,'the movement holds two live payments for s3');

-- 2. Campaign clear: an allocation fixed the campaign, then it was released.
select pg_temp.act(11); set local role authenticated;
select public.movement_allocate(pg_temp.id('mc'),pg_temp.id('s2'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i3'),'amount',80)),'221-p4-mc-a');
select throws_ok($$select public.movement_campaign_clear(pg_temp.id('mc'),'Reclamo equivocado','221-p4-clear-live')$$,'55000','movement campaign is in use','not while it has a live allocation');
select public.movement_allocation_release((select id from public.movement_allocations where movement_id=pg_temp.id('mc') and status='proposed'),'Reclamo equivocado','221-p4-mc-r');
reset role;
select is((select campaign_id from public.received_movements where id=pg_temp.id('mc')),pg_temp.id('c2'),'the released allocation left the campaign fixed');
select throws_ok($$update public.received_movements set campaign_id=null where id=pg_temp.id('mc')$$,'23001','movement campaign is immutable','the campaign does not change outside the audited function');
select pg_temp.act(12); set local role authenticated;
select throws_ok($$select public.movement_campaign_clear(pg_temp.id('mc'),'x','221-p4-clear-denied')$$,'42501',null,'a collector cannot clear it');
reset role;
insert into public.movement_claims(claimed_by,collector_id,operation_number,sale_id,installments,status,match_kind,movement_id,match_note,matched_at,request_id)
values('b2210000-0000-0000-0000-000000000412',pg_temp.id('col'),'P4CLAIM',pg_temp.id('s2'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i3'),'amount',80)),
  'conflict','operation_number',pg_temp.id('mc'),'conflict',now(),'221-p4-claim');
insert into ids(k,id) select 'claim',id from public.movement_claims where request_id='221-p4-claim';
select pg_temp.act(11); set local role authenticated;
select throws_ok($$select public.movement_campaign_clear(pg_temp.id('mc'),'x','221-p4-clear-claim')$$,'55000','movement has open claims','not while a claim still points at the movement');
select lives_ok($$select public.movement_claim_withdraw(pg_temp.id('claim'),'Reclamo equivocado','221-p4-claim-w')$$,'the operator withdraws the claim');
select is(public.movement_campaign_clear(pg_temp.id('mc'),'  Reclamo equivocado  ','221-p4-clear')->>'campaign_id',null,'operator clears the campaign');
select is(public.movement_campaign_clear(pg_temp.id('mc'),'otra vez','221-p4-clear')->>'movement_id',pg_temp.id('mc')::text,'a retried request is answered from its audit');
select throws_ok($$select public.movement_campaign_clear(pg_temp.id('mc'),'x','221-p4-clear-2')$$,'55000','movement has no campaign','a movement without campaign has nothing to clear');
select lives_ok($$select public.movement_allocate(pg_temp.id('mc'),pg_temp.id('s'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i2'),'amount',50)),'221-p4-mc-a2')$$,'it can now be allocated in another campaign');
reset role;
select results_eq($$select reason,old_value->>'campaign_id' from public.audit_log where action='movement.campaign_clear' and request_id='221-p4-clear'$$,
  $$select 'Reclamo equivocado'::text,pg_temp.id('c2')::text$$,'the clear is audited once with the trimmed reason and the old campaign');

-- Other movements that keep their campaign.
select pg_temp.act(11); set local role authenticated;
select throws_ok($$select public.movement_campaign_clear(pg_temp.id('m'),'x','221-p4-clear-paid')$$,'55000','movement campaign is in use','not with live payments');
select pg_temp.act(10);
select lives_ok($$select public.movement_dispose(pg_temp.id('md'),'not_applicable',60,'No corresponde',null,'221-p4-md')$$,'a movement disposed as not applicable');
select pg_temp.act(11);
select throws_ok($$select public.movement_campaign_clear(pg_temp.id('md'),'x','221-p4-clear-md')$$,'55000','movement campaign is in use','keeps its campaign');
select pg_temp.act(10);
select lives_ok($$select public.movement_revert(pg_temp.id('m'),'Contracargo','221-p4-revert')$$,'a movement with two payments for one sale is reverted');
select throws_ok($$select public.movement_campaign_clear(pg_temp.id('m'),'x','221-p4-clear-reverted')$$,'55000','movement campaign is in use','a reverted movement keeps its campaign');
reset role;

select * from finish();
rollback;
