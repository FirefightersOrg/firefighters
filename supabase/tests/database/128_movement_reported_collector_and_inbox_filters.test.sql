-- SAN-254: the collector who reported a movement, and the inbox filters (collector, bond, search). Fixture from 105.
begin;
select plan(25);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2540000-0000-0000-0000-00000000000'||n)::uuid,'san254-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2540000-0000-0000-0000-00000000000'||n)::uuid,('a2540000-0000-0000-0000-00000000000'||n)::uuid,'Filters '||n,'san254-'||n||'@example.com','active' from generate_series(1,4)n;
insert into public.user_roles(user_id,role_id) select ('b2540000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'admin'),(2,'treasurer'),(3,'operator'),(4,'collector'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','ca','cb','buyer']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2540000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
-- Movement ids of an inbox read, sorted, so a test reads as the set it expects.
create function pg_temp.listed(p_collector uuid, p_bond int, p_search text, p_amount numeric) returns text[] language sql stable as $$
  select coalesce(array_agg(i.k order by i.k),'{}') from public.movement_inbox(pg_temp.id('c'),'pending',100,0,p_collector,p_bond,p_search,p_amount) x
  join ids i on i.id=x.movement_id $$;
grant select on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int),pg_temp.listed(uuid,int,text,numeric) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
values(pg_temp.id('c'),'SAN254',100,2,50,'base_number',pg_temp.day()-100,pg_temp.day()+365);
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.collectors(id,display_name) values(pg_temp.id('ca'),'Cobrador A'),(pg_temp.id('cb'),'Cobrador B');
insert into public.buyers(id,type,first_name,last_name,phone) values(pg_temp.id('buyer'),'individual','Rosa','Paz','123');
-- One sale of bond 77 by collector A, two installments of 50.
with b as (insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id)
insert into ids select 'bond',id from b;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('bond'),77,'base');
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('ca') where id=pg_temp.id('bond');
update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=pg_temp.id('bond');
with s as (insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by)
  values(pg_temp.id('c'),pg_temp.id('bond'),pg_temp.id('buyer'),pg_temp.id('ca'),'installments',100,'b2540000-0000-0000-0000-000000000001') returning id)
insert into ids select 'sale',id from s;
with p as (insert into public.payment_plans(sale_id,installment_count,total_amount) values(pg_temp.id('sale'),2,100) returning id)
insert into ids select 'plan',id from p;
insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('plan'),1,pg_temp.day(),50),(pg_temp.id('plan'),2,pg_temp.day()+30,50);
insert into ids select 'i'||installment_number,id from public.installments where payment_plan_id=pg_temp.id('plan');
-- Four pending movements: one with an operation number and a concept (reported by B below), one identified for
-- bond 77 (collector A), one matched by a claim of collector A, one with nothing.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account,concept)
values('manual','254-op','transfer',80,now()-interval '3 days','instant','OP884120','BOMBEROS','Cuota de Rosa'),
      ('manual','254-new','transfer',30,now()-interval '2 days','instant',null,null,null),
      ('manual','254-claim','transfer',55.50,now()-interval '1 day','instant','XYZ9','BOMBEROS',null),
      ('manual','254-plain','transfer',12,now()-interval '1 day','date_only',null,null,null);
insert into ids select 'm-'||substr(source_ref,5),id from public.received_movements where source_ref like '254-%';
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m-new'),'installment',pg_temp.id('sale'),pg_temp.id('i1'),pg_temp.id('plan'),30,'proposed','manual');
update public.received_movements set campaign_id=pg_temp.id('c'),collector_id=pg_temp.id('ca') where id=pg_temp.id('m-new');
insert into public.movement_claims(claimed_by,collector_id,operation_number,sale_id,installments,status,match_kind,movement_id,matched_at,request_id)
values('b2540000-0000-0000-0000-000000000004',pg_temp.id('ca'),'XYZ9',pg_temp.id('sale'),'[{"installment_id":"x","amount":50}]','matched','operation_number',pg_temp.id('m-claim'),now(),'254-claim');

-- Recording who reported a movement.
select pg_temp.act(4); set local role authenticated;
select throws_ok($$select public.movement_set_reported_collector(pg_temp.id('m-op'),pg_temp.id('cb'),'254-collector')$$,'42501',null,
  'a collector cannot record who reported a movement');
select pg_temp.act(3);
select ok(public.movement_set_reported_collector(pg_temp.id('m-op'),pg_temp.id('cb'),'254-report'),'the operator records the collector who reported it');
select ok(not public.movement_set_reported_collector(pg_temp.id('m-op'),pg_temp.id('cb'),'254-report-again'),'the same collector again is a no-op');
select throws_ok($$select public.movement_set_reported_collector(pg_temp.id('m-op'),gen_random_uuid(),'254-unknown')$$,'P0002',null,
  'an unknown collector is refused');
select throws_ok($$select public.movement_set_reported_collector(gen_random_uuid(),pg_temp.id('cb'),'254-unknown-movement')$$,'P0002',null,
  'an unknown movement is refused');
select is(public.movement_detail(pg_temp.id('m-op'))->'movement'->>'reported_collector_name','Cobrador B','the detail names the reported collector');
select is((select reported_collector_name from public.movement_inbox(pg_temp.id('c')) where movement_id=pg_temp.id('m-op')),'Cobrador B',
  'the inbox row names the reported collector');
select is((select collector_id from public.received_movements where id=pg_temp.id('m-op')),null::uuid,'reporting never identifies the movement');
reset role;
select is((select new_value->>'reported_by_collector_id' from public.audit_log where request_id='254-report' and action='movement.set_reported_collector'),
  pg_temp.id('cb')::text,'the report is audited');

-- Filters.
select pg_temp.act(1); set local role authenticated;
select is(pg_temp.listed(null,null,null,null),array['m-claim','m-new','m-op','m-plain'],'no filter lists everything pending');
select is(pg_temp.listed(pg_temp.id('cb'),null,null,null),array['m-op'],'collector: the one who reported it');
select is(pg_temp.listed(pg_temp.id('ca'),null,null,null),array['m-claim','m-new'],'collector: identified for them, or matched by their claim');
select is(pg_temp.listed(null,77,null,null),array['m-claim','m-new'],'bond: proposed to its sale, or claimed for it');
select is(pg_temp.listed(null,78,null,null),'{}'::text[],'bond: another number lists nothing');
select is(pg_temp.listed(null,null,'884120',null),array['m-op'],'search: part of the operation number');
select is(pg_temp.listed(null,null,'op-884',null),array['m-op'],'search: the operation number without separators or case');
select is(pg_temp.listed(null,null,'rosa',null),array['m-op'],'search: part of the concept');
select is(pg_temp.listed(null,null,'55,50',55.50),array['m-claim'],'search: the exact amount');
select is(pg_temp.listed(pg_temp.id('ca'),77,'xyz',null),array['m-claim'],'filters combine');
select is(public.movement_inbox_counts(pg_temp.id('c'),pg_temp.id('ca')),
  '{"pending":2,"unidentified":1,"identified":1,"partially_applied":0,"review":0}'::jsonb,'the counts apply the same filters');
select throws_ok($$select * from public.movement_inbox(pg_temp.id('c'),'pending',25,0,null,-1)$$,'22023',null,'a negative bond number is refused');
select throws_ok($$select public.movement_inbox_counts(pg_temp.id('c'),null,null,repeat('x',201))$$,'22023',null,'a search over 200 characters is refused');
select ok(public.movement_set_reported_collector(pg_temp.id('m-op'),null,'254-clear'),'the reported collector can be cleared');
select is(pg_temp.listed(pg_temp.id('cb'),null,null,null),'{}'::text[],'a cleared report leaves that collector''s filter');
reset role;

select ok(has_function_privilege('authenticated','public.movement_set_reported_collector(uuid,uuid,text)','EXECUTE')
  and not has_function_privilege('anon','public.movement_set_reported_collector(uuid,uuid,text)','EXECUTE')
  and not has_function_privilege('service_role','public.movement_set_reported_collector(uuid,uuid,text)','EXECUTE')
  and not has_function_privilege('authenticated','public.movement_inbox_matches(public.received_movements,uuid,integer,text,numeric)','EXECUTE'),
  'grants: the setter for authenticated only, the filter stays internal');
select * from finish();
rollback;
