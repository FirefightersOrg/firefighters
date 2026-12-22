-- SAN-178: freezing after the draw day needs an audited reason, and draw_late_reported_payments lists confirmed
-- collector cash declared on or before the cutoff but reported after it (not enabled). Fixture from 098.
begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(23);
insert into auth.users(id,email)
select ('a1780000-0000-0000-0000-00000000000'||n)::uuid,'san178-'||n||'@example.com' from generate_series(1,3)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b1780000-0000-0000-0000-00000000000'||n)::uuid,
('a1780000-0000-0000-0000-00000000000'||n)::uuid,'SAN178 '||n,'san178-'||n||'@example.com','active' from generate_series(1,3)n;
-- 1 admin, 2 operator (reads draws), 3 no role.
insert into public.user_roles(user_id,role_id)
select ('b1780000-0000-0000-0000-00000000000'||n)::uuid,r.id
from (values (1,'admin'),(2,'operator'))v(n,name) join public.roles r on r.name=v.name;
create function pg_temp.act_as(n int) returns void language sql as $$
select set_config('request.jwt.claims',format('{"sub":"a1780000-0000-0000-0000-00000000000%s","role":"authenticated"}',n),true)$$;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'America/Argentina/Buenos_Aires')::date $$;
create temp table ids(k text primary key,id uuid not null);
create function pg_temp.id(k text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant execute on function pg_temp.id(text),pg_temp.act_as(int),pg_temp.today() to authenticated,anon,service_role;
grant select,insert on ids to authenticated;
insert into ids select k,gen_random_uuid() from unnest(array['c','collector','buyer','today_draw','past_draw','set'])k;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN178',100,2,50,'base_number');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'Late collector');
insert into public.buyers(id,type,first_name,document_number) values(pg_temp.id('buyer'),'individual','Roster buyer','12345');
insert into public.settlements(id,campaign_id,collector_id,settlement_number,created_by)
values(pg_temp.id('set'),pg_temp.id('c'),pg_temp.id('collector'),1,'b1780000-0000-0000-0000-000000000001');

-- n=1: cash paid two days ago, reported today (late for a cutoff yesterday). n=2: reported yesterday (on time).
-- n=3: legacy office cash with no movement (never listed).
create function pg_temp.fixture(n int) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid; m uuid; pay uuid; day date := pg_temp.today();
begin
  insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id into b;
  insert into ids values('bond'||n,b);
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),b,n*10,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('collector') where id=b;
  update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=b;
  insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(pg_temp.id('c'),b,pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b1780000-0000-0000-0000-000000000001') returning id into s;
  insert into public.payment_plans(sale_id,installment_count,total_amount) values(s,1,100) returning id into pp;
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,1,day-2,100) returning id into i;
  if n=3 then
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by) values(pg_temp.id('c'),s,pg_temp.id('collector'),pg_temp.id('buyer'),pg_temp.id('set'),100,'cash',day-2,'pending_in_settlement','b1780000-0000-0000-0000-000000000001') returning id into pay;
    insert into public.payment_installments(payment_id,installment_id,amount_applied) values(pay,i,100);
    update public.payments set status='confirmed' where id=pay;
  else
    insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision,collector_id,custody) values('collector_cash','san178-'||n,'cash',100,(day-2)+time '12:00' at time zone 'America/Argentina/Buenos_Aires', (day-case when n=1 then 0 else 1 end)+time '12:00' at time zone 'America/Argentina/Buenos_Aires','instant',pg_temp.id('collector'),'collector') returning id into m;
    insert into ids values('mov'||n,m);
    insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values(m,'installment',s,i,pp,100,'proposed','manual');
    perform public.movement_confirm(m,'san178-confirm-'||n);
    select id into pay from public.payments where received_movement_id=m;
  end if;
  insert into ids values('pay'||n,pay);
end $$;
select pg_temp.act_as(1);
select pg_temp.fixture(n) from generate_series(1,3)n;
-- Both draws cut payments at the end of yesterday. One is drawn today, the other was drawn yesterday.
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
select pg_temp.id(k),pg_temp.id('c'),'monthly',k,pg_temp.today()-d,
 (pg_temp.today()-1)+time '23:59:59' at time zone 'America/Argentina/Buenos_Aires',1,'b1780000-0000-0000-0000-000000000001'
from (values('today_draw',0),('past_draw',1))v(k,d);

-- Privileges.
select is((select array[has_function_privilege('authenticated',p.oid,'execute'),has_function_privilege('anon',p.oid,'execute'),
  has_function_privilege('service_role',p.oid,'execute'),has_function_privilege('public',p.oid,'execute')]
  from pg_proc p where p.oid='public.draw_freeze_roster(uuid,text,text)'::regprocedure),
  array[true,false,false,false],'draw_freeze_roster: executable by authenticated only');
select is((select array[has_function_privilege('authenticated',p.oid,'execute'),has_function_privilege('anon',p.oid,'execute'),
  has_function_privilege('service_role',p.oid,'execute'),has_function_privilege('public',p.oid,'execute')]
  from pg_proc p where p.oid='public.draw_late_reported_payments(uuid)'::regprocedure),
  array[true,false,false,false],'draw_late_reported_payments: executable by authenticated only');
select is((select count(*)::int from pg_proc where pronamespace='public'::regnamespace and proname='draw_freeze_roster'),
  1,'the two-argument freeze is gone, so no overload skips the reason check');
select is((select count(*)::int from pg_proc p where p.oid in ('public.draw_freeze_roster(uuid,text,text)'::regprocedure,
  'public.draw_late_reported_payments(uuid)'::regprocedure) and p.prosecdef and p.proconfig @> array['search_path=""']),
  2,'both are SECURITY DEFINER with an empty search_path');

set local role authenticated;
-- Late reported cash: only the payment reported after the cutoff with an earlier declared day.
select is((public.draw_late_reported_payments(pg_temp.id('today_draw'))->>'payments')::int,1,'one late reported payment');
select is((public.draw_late_reported_payments(pg_temp.id('today_draw'))->>'amount')::numeric,100::numeric,'its amount');
select is((select array[i->>'payment_id',i->>'movement_id',i->>'payment_date',i->>'counts_from_date',i->>'collector']
  from jsonb_array_elements(public.draw_late_reported_payments(pg_temp.id('today_draw'))->'items') i),
  array[pg_temp.id('pay1')::text,pg_temp.id('mov1')::text,(pg_temp.today()-2)::text,pg_temp.today()::text,'Late collector'],
  'the item says which payment, movement, days and collector');
select pg_temp.act_as(2);
select is((public.draw_late_reported_payments(pg_temp.id('today_draw'))->>'payments')::int,1,'a draw reader sees it too');
select pg_temp.act_as(3);
select throws_ok($$select public.draw_late_reported_payments(pg_temp.id('today_draw'))$$,'42501',null,'without draw read access it is denied');
select pg_temp.act_as(1);
select throws_ok($$select public.draw_late_reported_payments(gen_random_uuid())$$,'P0002',null,'unknown draw');
select throws_ok($$select public.draw_late_reported_payments(null)$$,'22023',null,'null draw');
-- Enabled with a reason, it no longer counts as late.
select lives_ok($$select public.payment_override_eligibility_date(pg_temp.id('pay1'),pg_temp.today()-1,'Pagó a tiempo','178-override')$$,
  'admin enables the late payment with a reason');
select is((public.draw_late_reported_payments(pg_temp.id('today_draw'))->>'payments')::int,0,'an enabled payment is not listed');
select is(public.draw_late_reported_payments(pg_temp.id('today_draw'))->'items','[]'::jsonb,'no items');

-- Freezing on the draw day needs no reason.
insert into ids values('r-today',public.draw_generate_roster(pg_temp.id('today_draw'),'178-gen-today'));
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('today_draw'),'178-freeze-today')$$,'freeze on the draw day without reason');
select is((select array[reason,new_value->>'after_draw_date'] from public.audit_log where request_id='178-freeze-today'),
  array[null,'false'],'the audit row has no reason and says it was on time');

-- After the draw day a reason is required.
insert into ids values('r-past',public.draw_generate_roster(pg_temp.id('past_draw'),'178-gen-past'));
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-no-reason')$$,
  '22023','a reason is required to freeze a roster after the draw date','after the draw day, no reason is rejected');
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-blank',$r$   $r$)$$,
  '22023','a reason is required to freeze a roster after the draw date','a blank reason is rejected');
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-long',repeat('🧯',1001))$$,
  '22023','reason must be at most 1000 characters','a reason over 1000 characters is rejected');
select is((select status from public.draws where id=pg_temp.id('past_draw')),'roster_generated','rejected calls leave the roster generated');
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-late',' La oficina se atrasó ')$$,
  'with a reason it freezes');
select is((select array[reason,new_value->>'after_draw_date'] from public.audit_log where request_id='178-late'),
  array['La oficina se atrasó','true'],'the audit row keeps the trimmed reason and says it was late');
-- Calling again on the frozen roster is still the idempotent no-op, reason or not.
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-again')$$,'re-freezing a frozen roster is a no-op');
reset role;

select * from finish();
rollback;
