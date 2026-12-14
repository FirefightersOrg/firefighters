-- Campaign home (Santi on #50, decided by Juan): each before_cutoff entry of movement_draw_alerts says how much of it is
-- unprocessed collector cash, the declarations dashboard_submitted_payments lists as «cobro enviado sin procesar».
begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(5);
insert into auth.users(id,email) values('a1190000-0000-0000-0000-000000000001','san119-1@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status)
values('b1190000-0000-0000-0000-000000000001','a1190000-0000-0000-0000-000000000001','SAN119 1','san119-1@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b1190000-0000-0000-0000-000000000001',id from public.roles where name='admin';
select set_config('request.jwt.claims','{"sub":"a1190000-0000-0000-0000-000000000001","role":"authenticated"}',true);
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','collector','draw']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant select on ids to authenticated;
grant execute on function pg_temp.id(text) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN119',100,1,100,'base_number');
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

select * from finish();
rollback;
