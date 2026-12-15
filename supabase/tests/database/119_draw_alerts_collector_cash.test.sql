-- Campaign home (Santi on #50, decided by Juan): each before_cutoff entry of movement_draw_alerts says how much of it is
-- unprocessed collector cash, the declarations dashboard_submitted_payments lists as «cobro enviado sin procesar».
begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(9);
insert into auth.users(id,email) values('a1190000-0000-0000-0000-000000000001','san119-1@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status)
values('b1190000-0000-0000-0000-000000000001','a1190000-0000-0000-0000-000000000001','SAN119 1','san119-1@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b1190000-0000-0000-0000-000000000001',id from public.roles where name='admin';
select set_config('request.jwt.claims','{"sub":"a1190000-0000-0000-0000-000000000001","role":"authenticated"}',true);
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','collector','draw','buyer','b','s','pp','i1','i2','pa']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant select on ids to authenticated;
grant execute on function pg_temp.id(text) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
values(pg_temp.id('c'),'SAN119',200,2,100,'base_number',current_date-100,current_date+365);
update public.campaigns set status='active' where id=pg_temp.id('c');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'SAN119 collector');
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by) values
 (pg_temp.id('draw'),pg_temp.id('c'),'monthly','Siguiente',current_date+30,(current_date+29)+time '23:59:59',1,'b1190000-0000-0000-0000-000000000001');
-- Collector cash of the campaign (declared), collector cash with no campaign yet and a transfer of the campaign.
insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,collector_id,custody,campaign_id) values
 ('collector_cash','san119-cash','cash',100,now()-interval '1 day','instant',pg_temp.id('collector'),'collector',pg_temp.id('c')),
 ('collector_cash','san119-cash-none','cash',30,now()-interval '1 day','instant',pg_temp.id('collector'),'collector',null),
 ('manual','san119-transfer','transfer',7,now()-interval '1 day','instant',null,'bomberos',pg_temp.id('c'));

set local role authenticated;
select is((public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff'->0->>'movements')::int,3,'every pending movement still counts for the draw');
select is((public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff'->0->>'amount')::numeric,137::numeric,'with its whole amount');
select is((public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff'->0->>'cash_movements')::int,1,
  'only the campaign''s collector cash is a declaration waiting in its settlement');
select is((public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff'->0->>'cash_amount')::numeric,100::numeric,'and its amount');
select is((select count(*)::int from public.dashboard_submitted_payments(pg_temp.id('c')) where total_amount=100),1,
  'the same declaration is the one «cobro enviado» lists');
reset role;

-- partially_applied collector cash (review of #256): a declaration only while a later batch is proposed, as in
-- dashboard_submitted_payments.
insert into public.buyers(id,type,first_name) values(pg_temp.id('buyer'),'individual','SAN119 buyer');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('b'),pg_temp.id('c'),'simple','printed',1,200);
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('b'),119,'base');
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('collector') where id=pg_temp.id('b');
update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=pg_temp.id('b');
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by)
values(pg_temp.id('s'),pg_temp.id('c'),pg_temp.id('b'),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',200,current_date-30,'b1190000-0000-0000-0000-000000000001');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('pp'),pg_temp.id('s'),2,200);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount)
values(pg_temp.id('i1'),pg_temp.id('pp'),1,current_date-10,100),(pg_temp.id('i2'),pg_temp.id('pp'),2,current_date+20,100);
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision,collector_id,custody)
values(pg_temp.id('pa'),'collector_cash','san119-pa','cash',250,now()-interval '1 day','instant',pg_temp.id('collector'),'collector');
set local role authenticated;
select public.movement_allocate(pg_temp.id('pa'),pg_temp.id('s'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i1'),'amount',100)),'119-pa-a1');
select public.movement_confirm(pg_temp.id('pa'),'119-pa-c1');
select is((select status from public.received_movements where id=pg_temp.id('pa')),'partially_applied','the first batch is confirmed');
select is((public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff'->0->>'cash_movements')::int,1,
  'partially applied with nothing proposed: not a declaration, it stays in the cutoff alert');
select public.movement_allocate(pg_temp.id('pa'),pg_temp.id('s'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.id('i2'),'amount',100)),'119-pa-a2');
select is((public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff'->0->>'cash_movements')::int,2,
  'partially applied with a proposed batch: a declaration');
select is((public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff'->0->>'cash_amount')::numeric,350::numeric,
  'counted with its gross amount');
reset role;

select * from finish();
rollback;
