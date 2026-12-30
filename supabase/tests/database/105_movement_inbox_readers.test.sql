begin;
select plan(33);
set local time zone 'America/Argentina/Buenos_Aires';
insert into auth.users(id,email) select ('a2130000-0000-0000-0000-00000000000'||n)::uuid,'san213-'||n||'@example.com' from generate_series(1,5)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2130000-0000-0000-0000-00000000000'||n)::uuid,('a2130000-0000-0000-0000-00000000000'||n)::uuid,'Inbox '||n,'san213-'||n||'@example.com','active' from generate_series(1,5)n;
insert into public.user_roles(user_id,role_id) select ('b2130000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values(1,'admin'),(2,'treasurer'),(3,'operator'),(4,'collector'),(5,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','other','ca','buyer','payer']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
create function pg_temp.day() returns date language sql stable as $$select (now() at time zone 'America/Argentina/Buenos_Aires')::date$$;
create function pg_temp.act(int) returns void language sql as $$select set_config('request.jwt.claims',format('{"sub":"a2130000-0000-0000-0000-00000000000%s","role":"authenticated"}',$1),true)$$;
grant select on ids to authenticated;
grant execute on function pg_temp.id(text),pg_temp.day(),pg_temp.act(int) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
select pg_temp.id(k),'SAN213 '||k,100,2,50,'base_number',pg_temp.day()-100,pg_temp.day()+365 from unnest(array['c','other'])k;
update public.campaigns set status='active' where id in (pg_temp.id('c'),pg_temp.id('other'));
insert into public.collectors(id,display_name) values(pg_temp.id('ca'),'Inbox collector');
insert into public.buyers(id,type,first_name,last_name,phone) values(pg_temp.id('buyer'),'individual','Rosa','Paz','123');
-- One sale of bond 77 in campaign c, two installments of 50.
with b as (insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id)
insert into ids select 'bond',id from b;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('bond'),77,'base');
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('ca') where id=pg_temp.id('bond');
update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=pg_temp.id('bond');
with s as (insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by)
  values(pg_temp.id('c'),pg_temp.id('bond'),pg_temp.id('buyer'),pg_temp.id('ca'),'installments',100,'b2130000-0000-0000-0000-000000000001') returning id)
insert into ids select 'sale',id from s;
with p as (insert into public.payment_plans(sale_id,installment_count,total_amount) values(pg_temp.id('sale'),2,100) returning id)
insert into ids select 'plan',id from p;
insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('plan'),1,pg_temp.day(),50),(pg_temp.id('plan'),2,pg_temp.day()+30,50);
insert into ids select 'i'||installment_number,id from public.installments where payment_plan_id=pg_temp.id('plan');
-- Movements: unidentified (no campaign), identified in c, one in the other campaign, one confirmed.
insert into public.payer_accounts(id,tax_id,holder_name) values(pg_temp.id('payer'),'20123456786','PAZ ROSA');
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,concept,payer_account_id)
values('manual','213-old','transfer',80,now()-interval '9 days','date_only','De Paz',pg_temp.id('payer')),
      ('manual','213-new','transfer',30,now()-interval '1 day','instant',null,null),
      ('manual','213-other','transfer',40,now()-interval '2 days','instant',null,null);
insert into ids select 'm-'||substr(source_ref,5),id from public.received_movements where source_ref like '213-%';
update public.received_movements set campaign_id=pg_temp.id('other') where id=pg_temp.id('m-other');
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('m-new'),'installment',pg_temp.id('sale'),pg_temp.id('i1'),pg_temp.id('plan'),30,'proposed','manual');

select pg_temp.act(4); set local role authenticated;
select throws_ok($$select * from public.movement_inbox(pg_temp.id('c'))$$,'42501',null,'collector cannot read the inbox');
select throws_ok($$select public.movement_detail(pg_temp.id('m-old'))$$,'42501',null,'collector cannot read a movement');
select throws_ok($$select public.movement_inbox_counts(pg_temp.id('c'))$$,'42501',null,'collector cannot read inbox counts');
select pg_temp.act(5);
select throws_ok($$select * from public.movement_inbox(pg_temp.id('c'))$$,'42501',null,'read-only cannot read the inbox');
select throws_ok($$select public.movement_sale_lookup(pg_temp.id('c'),77)$$,'42501',null,'read-only cannot look up sales to identify');

select pg_temp.act(3);
select is((select count(*)::int from public.movement_inbox(pg_temp.id('c'))),2,'inbox lists the campaign and the unassigned movements');
select ok(not exists (select 1 from public.movement_inbox(pg_temp.id('c')) where movement_id=pg_temp.id('m-other')),'other campaign movement is not listed');
select is((select movement_id from public.movement_inbox(pg_temp.id('c')) limit 1),pg_temp.id('m-old'),'oldest first');
select is((select waiting_days from public.movement_inbox(pg_temp.id('c')) where movement_id=pg_temp.id('m-old')),9,'waiting days in Buenos Aires days');
select is((select total_count from public.movement_inbox(pg_temp.id('c')) limit 1),2::bigint,'total count for pagination');
select is((select remainder from public.movement_inbox(pg_temp.id('c')) where movement_id=pg_temp.id('m-new')),0::numeric,'remainder deducts proposals');
select is((select bond_numbers from public.movement_inbox(pg_temp.id('c')) where movement_id=pg_temp.id('m-new')),array[77],'bond numbers of proposals');
select is((select count(*)::int from public.movement_inbox(pg_temp.id('c'),'unidentified')),1,'filter by status');
select is((select count(*)::int from public.movement_inbox(pg_temp.id('c'),'pending',1,1)),1,'paged');
select is(public.movement_inbox_counts(pg_temp.id('c')),'{"pending":2,"unidentified":1,"identified":1,"partially_applied":0,"review":0}'::jsonb,'counts per filter');
select throws_ok($$select * from public.movement_inbox(pg_temp.id('c'),'everything')$$,'22023',null,'unknown filter refused');
select throws_ok($$select * from public.movement_inbox(gen_random_uuid())$$,'P0002',null,'unknown campaign fails closed');
-- Operators have movement.view and buyer.view, not payer.view: the payer stays hidden.
select is((public.movement_detail(pg_temp.id('m-old'))->>'payer_visible')::boolean,false,'operator does not see the payer');
select ok(public.movement_detail(pg_temp.id('m-old'))->'payer' = 'null'::jsonb,'payer data absent without payer.view');
select is((public.movement_detail(pg_temp.id('m-new'))->'movement'->>'remainder')::numeric,0::numeric,'detail remainder');
select is(public.movement_detail(pg_temp.id('m-new'))->'allocations'->0->>'installment_number','1','detail names the installment');
select is(public.movement_detail(pg_temp.id('m-new'))->'allocations'->0->'bond_numbers','[77]'::jsonb,'detail names the bond');
select throws_ok($$select public.movement_detail(gen_random_uuid())$$,'P0002',null,'unknown movement fails closed');
select is(public.movement_sale_lookup(pg_temp.id('c'),77)->>'sale_id',pg_temp.id('sale')::text,'lookup finds the sale by bond number');
select is((select (x->>'open')::numeric from jsonb_array_elements(public.movement_sale_lookup(pg_temp.id('c'),77)->'installments') x where (x->>'number')='1'),20::numeric,'lookup shows what is still open after proposals');
select ok(public.movement_sale_lookup(pg_temp.id('other'),77) is null,'lookup is scoped to the campaign');
select throws_ok($$select public.movement_sale_lookup(pg_temp.id('c'),-1)$$,'22023',null,'invalid bond number refused');

select pg_temp.act(2);
select is(public.movement_detail(pg_temp.id('m-old'))->'payer'->>'holder_name','PAZ ROSA','treasurer with payer.view sees the payer');
select is(public.movement_detail(pg_temp.id('m-new'))->'allocations'->0->>'buyer_name','Rosa Paz','buyer name with buyer.view');
reset role;
select ok(has_function_privilege('authenticated',f,'EXECUTE') and not has_function_privilege('anon',f,'EXECUTE') and not has_function_privilege('service_role',f,'EXECUTE'),'RPC grant: '||f)
from unnest(array['public.movement_inbox(uuid,text,integer,integer,uuid,integer,text,numeric)','public.movement_inbox_counts(uuid,uuid,integer,text,numeric)','public.movement_detail(uuid)','public.movement_sale_lookup(uuid,integer)']) f;
select * from finish();
rollback;
