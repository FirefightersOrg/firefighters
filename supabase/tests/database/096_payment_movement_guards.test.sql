begin;
select plan(39);
insert into auth.users(id,email) select ('a2040000-0000-0000-0000-00000000000'||n)::uuid,'san204-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status) select ('b2040000-0000-0000-0000-00000000000'||n)::uuid,('a2040000-0000-0000-0000-00000000000'||n)::uuid,'SAN204','san204-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2040000-0000-0000-0000-00000000000'||v.n)::uuid,r.id from (values(1,'operator'),(2,'treasurer'),(3,'collector'),(4,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null);
insert into ids select k,gen_random_uuid() from unnest(array['c','buyer','collector','b1','b2','s1','s2','p1','p2','i1','i2','i3','m1','m2','m3','m4','m5','m6','m7','m8','pay1b']) k;
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.act(int) returns text language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2040000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant execute on function pg_temp.id(text),pg_temp.act(int) to authenticated;
grant select on ids to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values(pg_temp.id('c'),'SAN204',100,2,50,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.buyers(id,type,first_name) values(pg_temp.id('buyer'),'individual','SAN204');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'SAN204');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) select pg_temp.id(k),pg_temp.id('c'),'simple','printed',1,100,'available' from unnest(array['b1','b2'])k;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b1'),123,'base'),(pg_temp.id('c'),pg_temp.id('b2'),456,'base');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) select pg_temp.id(s),pg_temp.id('c'),pg_temp.id(b),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b2040000-0000-0000-0000-000000000001' from (values('s1','b1'),('s2','b2'))v(s,b);
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('p1'),pg_temp.id('s1'),2,100),(pg_temp.id('p2'),pg_temp.id('s2'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('i1'),pg_temp.id('p1'),1,'2026-01-01',50),(pg_temp.id('i2'),pg_temp.id('p1'),2,'2026-02-01',50),(pg_temp.id('i3'),pg_temp.id('p2'),1,'2026-01-01',100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) select pg_temp.id(k),'manual','san204-'||k,'transfer',100,now(),'instant' from unnest(array['m1','m2','m3','m4','m5','m6','m7','m8'])k;

insert into ids select k,gen_random_uuid() from unnest(array['pay1','pay2','pay3','settle1','settle2','settle3','other']) k;
insert into public.collectors(id,display_name) values(pg_temp.id('other'),'Other');
insert into public.settlements(id,campaign_id,settlement_number,collector_id,created_by)
values(pg_temp.id('settle1'),pg_temp.id('c'),1,pg_temp.id('collector'),'b2040000-0000-0000-0000-000000000001'),
(pg_temp.id('settle2'),pg_temp.id('c'),2,pg_temp.id('collector'),'b2040000-0000-0000-0000-000000000001'),
(pg_temp.id('settle3'),pg_temp.id('c'),3,pg_temp.id('other'),'b2040000-0000-0000-0000-000000000001');
create function pg_temp.payment(p text, m text, st text default 'confirmed', confirmed boolean default true) returns void language plpgsql as $$
begin
 insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by)
 values(pg_temp.id(p),pg_temp.id('c'),pg_temp.id('s1'),pg_temp.id('collector'),pg_temp.id('buyer'),50,'transfer',(now() at time zone 'America/Argentina/Buenos_Aires')::date,st,'b2040000-0000-0000-0000-000000000001',pg_temp.id(m),now(),case when confirmed then now() end,case when confirmed then 'b2040000-0000-0000-0000-000000000001'::uuid end);
end $$;
select throws_ok($$select pg_temp.payment('pay1','m1')$$,'23514',null,'confirmed without flag refused');
select set_config('app.movement_confirm','on',true);
select throws_ok($$select pg_temp.payment('pay1','m1','confirmed',false)$$,'23514',null,'confirmation facts required');
select lives_ok($$select pg_temp.payment('pay1','m1')$$,'confirmed movement payment without settlement');
select lives_ok($$select pg_temp.payment('pay1b','m1')$$,'SAN-221 (5.8): a second live payment of the same movement and sale is allowed');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m1'),'installment',pg_temp.id('s1'),pg_temp.id('i1'),pg_temp.id('p1'),50,'proposed','manual');
select lives_ok($$insert into public.payment_installments values(pg_temp.id('pay1'),pg_temp.id('i1'),50)$$,'same movement reservation excluded');
select lives_ok($$update public.payments set settlement_id=pg_temp.id('settle1') where id=pg_temp.id('pay1')$$,'attach to open settlement');
select throws_ok($$update public.payments set settlement_id=pg_temp.id('settle2') where id=pg_temp.id('pay1')$$,'23001',null,'repoint refused');
select lives_ok($$update public.payments set settlement_id=null where id=pg_temp.id('pay1')$$,'detach open settlement');
select throws_ok($$update public.payments set settlement_id=pg_temp.id('settle3') where id=pg_temp.id('pay1')$$,'23514',null,'other collector refused');
select lives_ok($$update public.payments set settlement_id=pg_temp.id('settle1') where id=pg_temp.id('pay1')$$,'reattach');
update public.settlements set status='closed',closed_at=now(),closed_by='b2040000-0000-0000-0000-000000000001' where id=pg_temp.id('settle1');
select throws_ok($$update public.payments set settlement_id=null where id=pg_temp.id('pay1')$$,'23001',null,'detach closed refused');
select lives_ok($$update public.payments set rendered_at=now() where id=pg_temp.id('pay1')$$,'rendered once');
select throws_ok($$update public.payments set rendered_at=now()+interval '1 day' where id=pg_temp.id('pay1')$$,'23001',null,'rendered immutable');
select throws_ok($$update public.payments set received_movement_id=pg_temp.id('m2') where id=pg_temp.id('pay1')$$,'23001',null,'movement immutable');
select throws_ok($$update public.payments set paid_at=paid_at+interval '1 second' where id=pg_temp.id('pay1')$$,'23001',null,'paid instant immutable');
select throws_ok($$update public.payments set confirmed_at=confirmed_at+interval '1 second' where id=pg_temp.id('pay1')$$,'23001',null,'confirmation immutable');
select throws_ok($$update public.payments set counts_from_date=payment_date where id=pg_temp.id('pay1')$$,'23001',null,'override flag required');
select set_config('app.eligibility_override','on',true);
select lives_ok($$update public.payments set counts_from_date=payment_date,counts_from_date_overridden=true where id=pg_temp.id('pay1')$$,'override permitted');
select throws_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by) values(pg_temp.id('c'),pg_temp.id('s1'),pg_temp.id('collector'),pg_temp.id('buyer'),10,'cash','2000-01-01','confirmed','b2040000-0000-0000-0000-000000000001',pg_temp.id('m2'),now(),now(),'b2040000-0000-0000-0000-000000000001')$$,'23514',null,'payment date must match Buenos Aires instant');
select lives_ok($$select pg_temp.payment('pay2','m2')$$,'second movement payment');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values(pg_temp.id('m3'),'installment',pg_temp.id('s1'),pg_temp.id('i2'),pg_temp.id('p1'),40,'proposed','manual');
select throws_ok($$insert into public.payment_installments values(pg_temp.id('pay2'),pg_temp.id('i2'),20)$$,'23514',null,'other movement reservation blocks overpayment');
select lives_ok($$insert into public.payment_installments values(pg_temp.id('pay2'),pg_temp.id('i2'),10)$$,'unreserved balance available');
select set_config('app.payment_correction',pg_temp.id('pay1')::text,true);
update public.payments set status='annulled',annulled_at=now(),annulled_by='b2040000-0000-0000-0000-000000000001',annulment_reason='test' where id=pg_temp.id('pay1');
select lives_ok($$select pg_temp.payment('pay3','m1')$$,'annulled movement payment does not block live payment');
select throws_ok($$update public.payments set status='pending_in_settlement' where id=pg_temp.id('pay3')$$,'23514',null,'no new status transition');

select set_config('app.movement_confirm','off',true);
select throws_ok($$insert into public.payment_installments values(pg_temp.id('pay3'),pg_temp.id('i1'),1)$$,'23514',null,'confirmed applications require movement flag');
select throws_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,status,created_by) values(pg_temp.id('c'),pg_temp.id('s1'),pg_temp.id('collector'),pg_temp.id('buyer'),10,'cash','confirmed','b2040000-0000-0000-0000-000000000001')$$,'23514',null,'confirmed without movement or settlement refused');
select throws_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,status,created_by) values(pg_temp.id('c'),pg_temp.id('s1'),pg_temp.id('collector'),pg_temp.id('buyer'),pg_temp.id('settle2'),10,'cash','draft','b2040000-0000-0000-0000-000000000001')$$,'23514',null,'draft with settlement refused');
-- SAN-221: outside movement_confirm a payment is born without movement facts.
select throws_ok($$select pg_temp.payment('b1','m4','draft',false)$$,'23514','movement facts are set only by movement_confirm','a draft cannot be born with movement facts');
select lives_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,status,created_by) values(pg_temp.id('c'),pg_temp.id('s1'),pg_temp.id('collector'),pg_temp.id('buyer'),10,'cash','draft','b2040000-0000-0000-0000-000000000001')$$,'a plain draft without settlement is allowed');
select set_config('app.payment_correction',pg_temp.id('pay2')::text,true);
update public.payments set status='adjusted' where id=pg_temp.id('pay2');
select throws_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,status,created_by,replaces_payment_id) select campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,'confirmed',created_by,id from public.payments where id=pg_temp.id('pay2')$$,'23514',null,'replacement must preserve movement facts');
select lives_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,status,created_by,replaces_payment_id,received_movement_id,paid_at,confirmed_at,confirmed_by) select campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,'confirmed',created_by,id,received_movement_id,paid_at,confirmed_at,confirmed_by from public.payments where id=pg_temp.id('pay2')$$,'replacement preserves movement facts');

-- SAN-221: the facts go from null to a value only in the legacy backfill, which names the payment.
insert into ids select k,gen_random_uuid() from unnest(array['legacy','settle4']) k;
insert into public.settlements(id,campaign_id,settlement_number,collector_id,created_by)
values(pg_temp.id('settle4'),pg_temp.id('c'),4,pg_temp.id('collector'),'b2040000-0000-0000-0000-000000000001');
insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by)
values(pg_temp.id('legacy'),pg_temp.id('c'),pg_temp.id('s2'),pg_temp.id('collector'),pg_temp.id('buyer'),pg_temp.id('settle4'),10,'cash',(now() at time zone 'America/Argentina/Buenos_Aires')::date,'pending_in_settlement','b2040000-0000-0000-0000-000000000001');
update public.payments set status='confirmed' where id=pg_temp.id('legacy');
select throws_ok($$update public.payments set settlement_id=null where id=pg_temp.id('legacy')$$,'23001',null,'relaxed constraint: a legacy confirmed payment (no movement) cannot leave its settlement');
select throws_ok($$update public.payments set received_movement_id=pg_temp.id('m5') where id=pg_temp.id('legacy')$$,'23001','payment movement facts are set only by movement_confirm','a legacy payment cannot get a movement outside the backfill');
select throws_ok($$update public.payments set paid_at=now() where id=pg_temp.id('legacy')$$,'23001',null,'nor a paid instant');
select throws_ok($$update public.payments set confirmed_at=now(),confirmed_by='b2040000-0000-0000-0000-000000000001' where id=pg_temp.id('legacy')$$,'23001',null,'nor confirmation facts');
select set_config('app.legacy_backfill',pg_temp.id('pay3')::text,true);
select throws_ok($$update public.payments set received_movement_id=pg_temp.id('m5') where id=pg_temp.id('legacy')$$,'23001',null,'the backfill flag names one payment only');
select set_config('app.legacy_backfill',pg_temp.id('legacy')::text,true);
select lives_ok($$update public.payments set received_movement_id=pg_temp.id('m5'),paid_at=date_trunc('day',now() at time zone 'America/Argentina/Buenos_Aires') at time zone 'America/Argentina/Buenos_Aires' where id=pg_temp.id('legacy')$$,'the backfill of that payment sets them');
select set_config('app.legacy_backfill','',true);
-- relaxed constraint: confirmed without movement is refused even with the movement flag on
select set_config('app.movement_confirm','on',true);
select throws_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,status,created_by,confirmed_at,confirmed_by) values(pg_temp.id('c'),pg_temp.id('s2'),pg_temp.id('collector'),pg_temp.id('buyer'),10,'cash','confirmed','b2040000-0000-0000-0000-000000000001',now(),'b2040000-0000-0000-0000-000000000001')$$,'23514',null,'relaxed constraint: confirmed without movement refused with the flag on');
select throws_ok($$insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,amount,payment_method,payment_date,status,created_by,received_movement_id,paid_at,confirmed_at,confirmed_by,counts_from_date,counts_from_date_overridden) values(pg_temp.id('c'),pg_temp.id('s2'),pg_temp.id('collector'),pg_temp.id('buyer'),10,'cash',(now() at time zone 'America/Argentina/Buenos_Aires')::date,'confirmed','b2040000-0000-0000-0000-000000000001',pg_temp.id('m6'),now(),now(),'b2040000-0000-0000-0000-000000000001',(now() at time zone 'America/Argentina/Buenos_Aires')::date,true)$$,'23514','the eligibility date override is not set on insert','no payment is born overridden');
select set_config('app.movement_confirm','off',true);

select * from finish();
rollback;
