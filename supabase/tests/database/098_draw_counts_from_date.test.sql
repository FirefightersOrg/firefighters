begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(12);
insert into auth.users(id,email)
select ('a2200000-0000-0000-0000-00000000000'||n)::uuid,'san220-'||n||'@example.com' from generate_series(1,2)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2200000-0000-0000-0000-00000000000'||n)::uuid,
('a2200000-0000-0000-0000-00000000000'||n)::uuid,'Roster '||n,'san220-'||n||'@example.com','active' from generate_series(1,2)n;
insert into public.user_roles(user_id,role_id)
select ('b2200000-0000-0000-0000-00000000000'||n)::uuid,r.id
from (values (1,'admin'),(2,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create function pg_temp.act_as(n int) returns void language sql as $$
select set_config('request.jwt.claims',format('{"sub":"a2200000-0000-0000-0000-00000000000%s","role":"authenticated"}',n),true)$$;
create temp table ids(k text primary key,id uuid not null);
create function pg_temp.id(k text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant execute on function pg_temp.id(text),pg_temp.act_as(int) to authenticated,anon,service_role;
grant select,insert on ids to authenticated;
insert into ids select k,gen_random_uuid() from unnest(array['c','collector','buyer','monthly','final','extra','extra2','consolation','set'])k;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN220',100,2,50,'base_number');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'Roster collector');
insert into public.buyers(id,type,first_name,document_number) values(pg_temp.id('buyer'),'individual','Roster buyer','12345');
insert into public.settlements(id,campaign_id,collector_id,settlement_number,created_by)
values(pg_temp.id('set'),pg_temp.id('c'),pg_temp.id('collector'),1,'b2200000-0000-0000-0000-000000000001');

create function pg_temp.fixture(n int) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid; m uuid; pay uuid; day date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
begin
  insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id into b;
  insert into ids values('bond'||n,b);
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),b,n*10,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('collector') where id=b;
  update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=b;
  insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(pg_temp.id('c'),b,pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b2200000-0000-0000-0000-000000000001') returning id into s;
  insert into public.payment_plans(sale_id,installment_count,total_amount) values(s,1,100) returning id into pp;
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,1,day-2,100) returning id into i;
  if n=3 then
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by) values(pg_temp.id('c'),s,pg_temp.id('collector'),pg_temp.id('buyer'),pg_temp.id('set'),100,'cash',day-2,'pending_in_settlement','b2200000-0000-0000-0000-000000000001') returning id into pay;
    insert into public.payment_installments(payment_id,installment_id,amount_applied) values(pay,i,100);
    update public.payments set status='confirmed' where id=pay;
  else
    insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision,collector_id,custody) values('collector_cash','san220-'||n,'cash',100,(day-2)+time '12:00' at time zone 'America/Argentina/Buenos_Aires', (day-case when n=1 then 0 else 1 end)+time '12:00' at time zone 'America/Argentina/Buenos_Aires','instant',pg_temp.id('collector'),'collector') returning id into m;
    insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values(m,'installment',s,i,pp,100,'proposed','manual');
    perform public.movement_confirm(m,'san220-confirm-'||n);
    select id into pay from public.payments where received_movement_id=m;
  end if;
  insert into ids values('pay'||n,pay);
end $$;
select pg_temp.act_as(1);
select pg_temp.fixture(n) from generate_series(1,3)n;
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
select pg_temp.id(k),pg_temp.id('c'),t,k,(now() at time zone 'America/Argentina/Buenos_Aires')::date,
 ((now() at time zone 'America/Argentina/Buenos_Aires')::date-1)+time '23:59:59' at time zone 'America/Argentina/Buenos_Aires',1,'b2200000-0000-0000-0000-000000000001'
from (values('monthly','monthly'),('final','final'),('extra','extraordinary_full_payment'))v(k,t);
select ok((select payment_date < counts_from_date and counts_from_date > (now() at time zone 'America/Argentina/Buenos_Aires')::date-1 from public.payments where id=pg_temp.id('pay1')),'late cash fixture');
select ok((select counts_from_date = (now() at time zone 'America/Argentina/Buenos_Aires')::date-1 from public.payments where id=pg_temp.id('pay2')),'cash on inclusive cutoff');
select ok((select counts_from_date is null from public.payments where id=pg_temp.id('pay3')),'legacy null');
select results_eq($$select bond_id=pg_temp.id('bond1') from public.dashboard_at_risk_bonds_internal(pg_temp.id('monthly')) where bond_id in (pg_temp.id('bond1'),pg_temp.id('bond2'),pg_temp.id('bond3'))$$,$$select true$$,'dashboard flags only late cash');
set local role authenticated;
insert into ids values('r-monthly',public.draw_generate_roster(pg_temp.id('monthly'),'220-monthly'));
insert into ids values('r-final',public.draw_generate_roster(pg_temp.id('final'),'220-final'));
insert into ids values('r-extra',public.draw_generate_roster(pg_temp.id('extra'),'220-extra'));
select results_eq($$select number_value,eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('r-monthly') order by number_value$$,$$select * from (values(10,false),(20,true),(30,true))v$$,'monthly roster: late, on-time and legacy');
select results_eq($$select number_value,eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('r-final') order by number_value$$,$$select * from (values(10,false),(20,true),(30,true))v$$,'final roster: late, on-time and legacy');
select results_eq($$select number_value,eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('r-extra') order by number_value$$,$$select * from (values(10,false),(20,true),(30,true))v$$,'extraordinary roster: late, on-time and legacy');
select public.draw_freeze_roster(pg_temp.id('monthly'),'220-freeze','SAN-178: motivo de prueba');
insert into ids values('prize1',public.prize_create(pg_temp.id('monthly'),'Late',null,1,true,'220-p1'));
insert into ids values('prize2',public.prize_create(pg_temp.id('monthly'),'On time',null,2,true,'220-p2'));
insert into ids values('prize3',public.prize_create(pg_temp.id('monthly'),'Legacy',null,3,true,'220-p3'));
select public.draw_load_winning_number(pg_temp.id('prize1'),10,null,'220-load1');
select public.draw_load_winning_number(pg_temp.id('prize2'),20,null,'220-load2');
select public.draw_load_winning_number(pg_temp.id('prize3'),30,null,'220-load3');
select is((select status from public.prizes where id=pg_temp.id('prize1')),'unawarded','late cash cannot win');
select is((select status from public.prizes where id=pg_temp.id('prize2')),'pending_validation','on-time cash can win');
select is((select status from public.prizes where id=pg_temp.id('prize3')),'pending_validation','legacy can win');
select lives_ok($$select public.prize_resolve(pg_temp.id('prize2'),'award',null,'220-award2')$$,'on-time cash award');
select lives_ok($$select public.prize_resolve(pg_temp.id('prize3'),'award',null,'220-award3')$$,'legacy award');
select * from finish();
rollback;
