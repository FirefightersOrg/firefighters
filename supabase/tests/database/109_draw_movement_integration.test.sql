-- SAN-215 (S1-14): stale-roster check (SAN-182) and the inbox/dashboard alerts (before cutoff, SAN-179 pending sale).
begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(30);
insert into auth.users(id,email)
select ('a2150000-0000-0000-0000-00000000000'||n)::uuid,'san215-'||n||'@example.com' from generate_series(1,3)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b2150000-0000-0000-0000-00000000000'||n)::uuid,('a2150000-0000-0000-0000-00000000000'||n)::uuid,
  'SAN215 '||n,'san215-'||n||'@example.com','active' from generate_series(1,3)n;
-- 1 admin, 2 read-only (report.view_operational only), 3 no role
insert into public.user_roles(user_id,role_id)
select ('b2150000-0000-0000-0000-00000000000'||v.n)::uuid,r.id
from (values (1,'admin'),(2,'read-only'))v(n,name) join public.roles r on r.name=v.name;
create function pg_temp.act_as(n int) returns void language sql as $$
select set_config('request.jwt.claims',format('{"sub":"a2150000-0000-0000-0000-00000000000%s","role":"authenticated"}',n),true)$$;
create temp table ids(k text primary key,id uuid not null);
create function pg_temp.id(k text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant execute on function pg_temp.id(text),pg_temp.act_as(int) to authenticated,anon,service_role;
grant select,insert on ids to authenticated;
insert into ids select k,gen_random_uuid() from unnest(array['c','c2','collector','buyer','monthly','later','set'])k;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN215',100,1,100,'base_number'),(pg_temp.id('c2'),'SAN215 other',100,1,100,'base_number');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'SAN215 collector');
insert into public.buyers(id,type,first_name,document_number) values(pg_temp.id('buyer'),'individual','SAN215 buyer','215215');
insert into public.settlements(id,campaign_id,collector_id,settlement_number,created_by)
values(pg_temp.id('set'),pg_temp.id('c'),pg_temp.id('collector'),1,'b2150000-0000-0000-0000-000000000001');

-- Bond n with an active sale of one installment of 100. n=2 is paid before the cutoff (legacy confirmed payment).
create function pg_temp.fixture(n int) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid; pay uuid; day date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
begin
  insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id into b;
  insert into ids values('bond'||n,b);
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),b,n*10,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('collector') where id=b;
  update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=b;
  insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(pg_temp.id('c'),b,pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b2150000-0000-0000-0000-000000000001') returning id into s;
  insert into ids values('sale'||n,s);
  insert into public.payment_plans(sale_id,installment_count,total_amount) values(s,1,100) returning id into pp;
  insert into ids values('plan'||n,pp);
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,1,day-2,100) returning id into i;
  insert into ids values('inst'||n,i);
  if n=2 then
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by) values(pg_temp.id('c'),s,pg_temp.id('collector'),pg_temp.id('buyer'),pg_temp.id('set'),100,'cash',day-2,'pending_in_settlement','b2150000-0000-0000-0000-000000000001') returning id into pay;
    insert into public.payment_installments(payment_id,installment_id,amount_applied) values(pay,i,100);
    update public.payments set status='confirmed' where id=pay;
  end if;
end $$;
-- A movement: transfer (unidentified) or collector cash, paid `paid_days` ago, registered `reg_days` ago.
create function pg_temp.movement(k text, src text, campaign uuid, paid_days int, reg_days int, amount numeric) returns void language plpgsql as $$
declare m uuid; day date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
begin
  insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision,collector_id,custody,campaign_id)
  values(src,'san215-'||k,case src when 'collector_cash' then 'cash' else 'transfer' end,amount,
    least(now()-interval '2 minutes',(day-paid_days)+time '00:01' at time zone 'America/Argentina/Buenos_Aires'),
    least(now()-interval '1 minute',(day-reg_days)+time '00:02' at time zone 'America/Argentina/Buenos_Aires'),'instant',
    case src when 'collector_cash' then pg_temp.id('collector') end,
    case src when 'collector_cash' then 'collector' else 'bomberos' end,campaign) returning id into m;
  insert into ids values(k,m);
end $$;
select pg_temp.act_as(1);
select pg_temp.fixture(n) from generate_series(1,2)n;
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by) values
 (pg_temp.id('monthly'),pg_temp.id('c'),'monthly','Mensual',(now() at time zone 'America/Argentina/Buenos_Aires')::date,
  ((now() at time zone 'America/Argentina/Buenos_Aires')::date-1)+time '23:59:59' at time zone 'America/Argentina/Buenos_Aires',1,'b2150000-0000-0000-0000-000000000001'),
 (pg_temp.id('later'),pg_temp.id('c'),'monthly','Siguiente',(now() at time zone 'America/Argentina/Buenos_Aires')::date+30,
  ((now() at time zone 'America/Argentina/Buenos_Aires')::date+29)+time '23:59:59' at time zone 'America/Argentina/Buenos_Aires',1,'b2150000-0000-0000-0000-000000000001');

-- Grants and the internal rule
select ok(not has_function_privilege('authenticated','public.draw_roster_evaluate(uuid)','execute')
  and not has_function_privilege('anon','public.draw_roster_evaluate(uuid)','execute'),'the shared eligibility rule is internal');
select ok(has_function_privilege('authenticated','public.draw_roster_staleness(uuid)','execute')
  and not has_function_privilege('anon','public.draw_roster_staleness(uuid)','execute'),'staleness: authenticated only');
select ok(has_function_privilege('authenticated','public.movement_draw_alerts(uuid)','execute')
  and not has_function_privilege('anon','public.movement_draw_alerts(uuid)','execute'),'alerts: authenticated only');

-- SAN-182: stale roster
set local role authenticated;
select is(public.draw_roster_staleness(pg_temp.id('monthly')),null,'no roster yet: nothing to compare');
insert into ids values('r1',public.draw_generate_roster(pg_temp.id('monthly'),'215-gen1'));
select results_eq($$select number_value,eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('r1') order by number_value$$,
  $$values (10,false),(20,true)$$,'roster: bond 1 unpaid, bond 2 paid');
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'changed_bonds','0','right after generating: not stale');
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'roster_id',pg_temp.id('r1')::text,'it names the current roster');
-- a cash payment for bond 1, declared and registered before the cutoff, confirmed after the roster
reset role;
select pg_temp.movement('cash1','collector_cash',null,2,2,100);
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('cash1'),'installment',pg_temp.id('sale1'),pg_temp.id('inst1'),pg_temp.id('plan1'),100,'proposed','manual');
set local role authenticated;
select lives_ok($$select public.movement_confirm(pg_temp.id('cash1'),'215-confirm1')$$,'the cash is confirmed after generating');
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'changed_bonds','1','a payment before the cutoff confirmed after generating: stale');
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'now_eligible','1','and the bond would become eligible');
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'no_longer_eligible','0','no bond would drop out');
select is(public.draw_roster_staleness(pg_temp.id('later'))->>'changed_bonds',null,'another draw without roster is not affected');
insert into ids values('r2',public.draw_generate_roster(pg_temp.id('monthly'),'215-gen2'));
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'changed_bonds','0','regenerating turns the warning off');
select results_eq($$select number_value,eligible from public.draw_roster_entries where draw_roster_id=pg_temp.id('r2') order by number_value$$,
  $$values (10,true),(20,true)$$,'the regenerated roster has the buyer eligible');
-- marking bond 2 uncollectible drops it
select lives_ok($$select public.sale_mark_uncollectible(pg_temp.id('sale2'),'SAN215 test','215-unc')$$,'bond 2 marked uncollectible');
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'no_longer_eligible','1','an uncollectible mark after generating: the bond would drop out');
-- a payment AFTER the cutoff does not make the roster stale
reset role;
select pg_temp.movement('late','collector_cash',null,0,0,100);
select lives_ok($$select public.sale_revert_uncollectible(pg_temp.id('sale2'),'SAN215 back','215-unc-back')$$,'bond 2 back to normal');
set local role authenticated;
select is(public.draw_roster_staleness(pg_temp.id('monthly'))->>'changed_bonds','0','reverting the mark: the roster matches again');
-- other audiences
select pg_temp.act_as(2);
select throws_ok($$select public.draw_roster_staleness(pg_temp.id('monthly'))$$,'42501',null,'without draw access the check is denied');
select pg_temp.act_as(1);
select throws_ok($$select public.draw_roster_staleness(gen_random_uuid())$$,'P0002',null,'unknown draw');

-- Alerts: before cutoff (design 5.11) and pending sale (SAN-179)
reset role;
select pg_temp.movement('t-old',      'manual',null,2,2,40);              -- transfer dated before both cutoffs, no campaign
select pg_temp.movement('t-today',    'manual',pg_temp.id('c'),0,0,25);   -- dated today: only the later draw
select pg_temp.movement('cash-late',  'collector_cash',null,2,0,10);      -- declared before, registered today: only the later draw
select pg_temp.movement('t-other',    'manual',pg_temp.id('c2'),2,2,999); -- another campaign: never counted
set local role authenticated;
-- cash1 is confirmed and 'late' (registered today) is pending: late counts for the later draw only
select results_eq($$select x->>'name',(x->>'movements')::int,(x->>'amount')::numeric
  from jsonb_array_elements(public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff') x$$,
  $$values ('Mensual',1,40::numeric),('Siguiente',4,175::numeric)$$,
  'per open draw: pending movements on or before its cutoff (cash by its registration day)');
select is((public.movement_draw_alerts(pg_temp.id('c'))->'pending_sale'->>'movements'),'0','no movement waits on a pending sale yet');
select pg_temp.act_as(2);
select lives_ok($$select public.movement_draw_alerts(pg_temp.id('c'))$$,'report.view_operational reads the alerts (dashboard)');
select pg_temp.act_as(3);
select throws_ok($$select public.movement_draw_alerts(pg_temp.id('c'))$$,'42501',null,'without movement.view nor report access: denied');
select pg_temp.act_as(1);
select throws_ok($$select public.movement_draw_alerts(gen_random_uuid())$$,'P0002',null,'unknown campaign');
-- freezing the monthly draw removes it from the alert
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('monthly'),'215-freeze','SAN-178: motivo de prueba')$$,'monthly roster frozen');
select is(public.draw_roster_staleness(pg_temp.id('monthly')),null,'a frozen roster is never recalculated: no check');
select results_eq($$select x->>'name' from jsonb_array_elements(public.movement_draw_alerts(pg_temp.id('c'))->'before_cutoff') x$$,
  $$values ('Siguiente')$$,'a frozen draw is no longer in the alert');

-- SAN-179: a movement proposed to a pending sale
reset role;
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(gen_random_uuid(),pg_temp.id('c'),'simple','printed',1,100);
insert into ids select 'bond3',id from public.bonds where campaign_id=pg_temp.id('c') and id not in (pg_temp.id('bond1'),pg_temp.id('bond2'));
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),pg_temp.id('bond3'),30,'base');
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('collector') where id=pg_temp.id('bond3');
insert into ids values('sale3',gen_random_uuid()),('plan3',gen_random_uuid()),('inst3',gen_random_uuid());
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by,status)
values(pg_temp.id('sale3'),pg_temp.id('c'),pg_temp.id('bond3'),pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b2150000-0000-0000-0000-000000000001','pending');
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(pg_temp.id('plan3'),pg_temp.id('sale3'),1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(pg_temp.id('inst3'),pg_temp.id('plan3'),1,current_date,100);
insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method)
values(pg_temp.id('t-today'),'installment',pg_temp.id('sale3'),pg_temp.id('inst3'),pg_temp.id('plan3'),25,'proposed','manual');
set local role authenticated;
select is((public.movement_draw_alerts(pg_temp.id('c'))->'pending_sale')-'oldest_registered_at',
  '{"movements":1,"sales":1,"amount":25}'::jsonb,'one movement waits on one pending sale');
select ok((public.movement_draw_alerts(pg_temp.id('c'))->'pending_sale'->>'oldest_registered_at') is not null,'with the age of the oldest');

select * from finish();
rollback;
