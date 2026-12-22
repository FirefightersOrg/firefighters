-- SAN-178: draw_late_reported_payments lists collector cash declared on or before the cutoff but reported after it
-- (confirmed and not enabled, or not confirmed yet), with counts only for readers without financial or movement
-- access; draw_freeze_roster needs an audited reason from the draw day (Buenos Aires) or with late reported cash.
-- Fixture from 098.
begin;
set local time zone 'America/Argentina/Buenos_Aires';
select plan(35);
insert into auth.users(id,email)
select ('a1780000-0000-0000-0000-00000000000'||n)::uuid,'san178-'||n||'@example.com' from generate_series(1,4)n;
insert into public.profiles(id,auth_user_id,full_name,email,status)
select ('b1780000-0000-0000-0000-00000000000'||n)::uuid,
('a1780000-0000-0000-0000-00000000000'||n)::uuid,'SAN178 '||n,'san178-'||n||'@example.com','active' from generate_series(1,4)n;
-- 1 admin, 2 treasurer (financial and movement access), 3 no role, 4 a draw reader without either.
insert into public.user_roles(user_id,role_id)
select ('b1780000-0000-0000-0000-00000000000'||n)::uuid,r.id
from (values (1,'admin'),(2,'treasurer'))v(n,name) join public.roles r on r.name=v.name;
insert into public.roles(name,description) values('san178-draw-reader','Reads draws only');
insert into public.role_permissions(role_id,permission_id)
select r.id,p.id from public.roles r join public.permissions p on p.code='draw.view' where r.name='san178-draw-reader';
insert into public.user_roles(user_id,role_id)
select 'b1780000-0000-0000-0000-000000000004',id from public.roles where name='san178-draw-reader';
create function pg_temp.act_as(n int) returns void language sql as $$
select set_config('request.jwt.claims',format('{"sub":"a1780000-0000-0000-0000-00000000000%s","role":"authenticated"}',n),true)$$;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'America/Argentina/Buenos_Aires')::date $$;
create temp table ids(k text primary key,id uuid not null);
create function pg_temp.id(k text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant execute on function pg_temp.id(text),pg_temp.act_as(int),pg_temp.today() to authenticated,anon,service_role;
grant select,insert on ids to authenticated;
insert into ids select k,gen_random_uuid() from unnest(array['c','collector','buyer','past_draw','future_draw','late_only','set','c2','today_draw'])k;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN178',100,2,50,'base_number');
insert into public.collectors(id,display_name) values(pg_temp.id('collector'),'Late collector');
insert into public.buyers(id,type,first_name,document_number) values(pg_temp.id('buyer'),'individual','Roster buyer','12345');
insert into public.settlements(id,campaign_id,collector_id,settlement_number,created_by)
values(pg_temp.id('set'),pg_temp.id('c'),pg_temp.id('collector'),1,'b1780000-0000-0000-0000-000000000001');

-- All cash is paid two days ago. n=1 reported today and confirmed (late). n=2 reported yesterday and confirmed (on
-- time for a cutoff yesterday). n=3 legacy office cash with no movement (never listed). n=4 reported today, not
-- confirmed (active sale). n=5 reported today, not confirmed, on a pending sale.
create function pg_temp.fixture(n int) returns void language plpgsql as $$
declare b uuid; s uuid; pp uuid; i uuid; m uuid; pay uuid; day date := pg_temp.today();
begin
  insert into public.bonds(campaign_id,kind,origin,commercial_unit_count,total_value) values(pg_temp.id('c'),'simple','printed',1,100) returning id into b;
  insert into ids values('bond'||n,b);
  insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(pg_temp.id('c'),b,n*10,'base');
  update public.bonds set commercial_status='delivered_to_collector',current_collector_id=pg_temp.id('collector') where id=b;
  if n<>5 then
    update public.bonds set commercial_status='sold',current_buyer_id=pg_temp.id('buyer') where id=b;
  end if;
  insert into public.sales(campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by,status)
    values(pg_temp.id('c'),b,pg_temp.id('buyer'),pg_temp.id('collector'),'installments',100,'b1780000-0000-0000-0000-000000000001',
      case when n=5 then 'pending' else 'active' end) returning id into s;
  insert into public.payment_plans(sale_id,installment_count,total_amount) values(s,1,100) returning id into pp;
  insert into public.installments(payment_plan_id,installment_number,due_date,amount) values(pp,1,day-2,100) returning id into i;
  if n=3 then
    insert into public.payments(campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by) values(pg_temp.id('c'),s,pg_temp.id('collector'),pg_temp.id('buyer'),pg_temp.id('set'),100,'cash',day-2,'pending_in_settlement','b1780000-0000-0000-0000-000000000001') returning id into pay;
    insert into public.payment_installments(payment_id,installment_id,amount_applied) values(pay,i,100);
    update public.payments set status='confirmed' where id=pay;
  else
    insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,registered_at,paid_at_precision,collector_id,custody) values('collector_cash','san178-'||n,'cash',100,(day-2)+time '12:00' at time zone 'America/Argentina/Buenos_Aires', (day-case when n=2 then 1 else 0 end)+time '12:00' at time zone 'America/Argentina/Buenos_Aires','instant',pg_temp.id('collector'),'collector') returning id into m;
    insert into ids values('mov'||n,m);
    insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values(m,'installment',s,i,pp,100,'proposed','manual');
    if n in (1,2) then
      perform public.movement_confirm(m,'san178-confirm-'||n);
      select id into pay from public.payments where received_movement_id=m;
    end if;
  end if;
  if pay is not null then insert into ids values('pay'||n,pay); end if;
end $$;
select pg_temp.act_as(1);
select pg_temp.fixture(n) from generate_series(1,5)n;
-- past_draw: cutoff and draw yesterday. future_draw: cutoff and draw tomorrow. late_only: cutoff yesterday, draw
-- tomorrow (not the draw day yet, but with late reported cash).
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
select pg_temp.id(k),pg_temp.id('c'),'monthly',k,pg_temp.today()+d,
 (pg_temp.today()+c)+time '23:59:59' at time zone 'America/Argentina/Buenos_Aires',1,'b1780000-0000-0000-0000-000000000001'
from (values('past_draw',-1,-1),('future_draw',1,1),('late_only',1,-1))v(k,d,c);
-- A second campaign with no payments and a draw dated today: the draw day alone needs a reason (review of #271).
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c2'),'SAN178 today',100,1,100,'base_number');
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,required_installment_number,created_by)
values(pg_temp.id('today_draw'),pg_temp.id('c2'),'monthly','today_draw',pg_temp.today(),
  pg_temp.today()+time '23:59:59' at time zone 'America/Argentina/Buenos_Aires',1,'b1780000-0000-0000-0000-000000000001');
create function pg_temp.late(k text) returns jsonb language sql as $$ select public.draw_late_reported_payments(pg_temp.id(k)) $$;
grant execute on function pg_temp.late(text) to authenticated;

-- Privileges.
select is((select array[has_function_privilege('authenticated',p.oid,'execute'),has_function_privilege('anon',p.oid,'execute'),
  has_function_privilege('service_role',p.oid,'execute'),has_function_privilege('public',p.oid,'execute')]
  from pg_proc p where p.oid='public.draw_freeze_roster(uuid,text,text)'::regprocedure),
  array[true,false,false,false],'draw_freeze_roster: executable by authenticated only');
select is((select array[has_function_privilege('authenticated',p.oid,'execute'),has_function_privilege('anon',p.oid,'execute'),
  has_function_privilege('service_role',p.oid,'execute'),has_function_privilege('public',p.oid,'execute')]
  from pg_proc p where p.oid='public.draw_late_reported_payments(uuid)'::regprocedure),
  array[true,false,false,false],'draw_late_reported_payments: executable by authenticated only');
select is((select array[has_function_privilege('authenticated',p.oid,'execute'),has_function_privilege('anon',p.oid,'execute'),
  has_function_privilege('service_role',p.oid,'execute'),has_function_privilege('public',p.oid,'execute')]
  from pg_proc p where p.oid='public.draw_late_reported_rows(uuid)'::regprocedure),
  array[false,false,false,false],'draw_late_reported_rows: internal, not executable by API roles');
select is((select count(*)::int from pg_proc where pronamespace='public'::regnamespace and proname='draw_freeze_roster'),
  1,'the two-argument freeze is gone, so no overload skips the reason check');
select is((select count(*)::int from pg_proc p where p.oid in ('public.draw_freeze_roster(uuid,text,text)'::regprocedure,
  'public.draw_late_reported_payments(uuid)'::regprocedure,'public.draw_late_reported_rows(uuid)'::regprocedure)
  and p.prosecdef and p.proconfig @> array['search_path=""']),
  3,'all are SECURITY DEFINER with an empty search_path');

set local role authenticated;
-- The list for the past draw: confirmed late cash, and the two not confirmed yet.
select is((pg_temp.late('past_draw')->>'payments')::int,3,'three late reported entries');
select is((pg_temp.late('past_draw')->>'unconfirmed')::int,2,'two of them are not confirmed yet');
select is((pg_temp.late('past_draw')->>'amount')::numeric,300::numeric,'their amount');
select is((select array[i->>'payment_id',i->>'payment_date',i->>'counts_from_date',i->>'collector',i->>'bond',i->>'confirmed']
  from jsonb_array_elements(pg_temp.late('past_draw')->'items') i where i->>'movement_id'=pg_temp.id('mov1')::text),
  array[pg_temp.id('pay1')::text,(pg_temp.today()-2)::text,pg_temp.today()::text,'Late collector','0010','true'],
  'the confirmed item says which payment, days, collector and bond');
select is((select array[coalesce(i->>'payment_id','null'),i->>'bond',i->>'confirmed',i->>'sale_pending']
  from jsonb_array_elements(pg_temp.late('past_draw')->'items') i where i->>'movement_id'=pg_temp.id('mov4')::text),
  array['null','0040','false','false'],'cash not confirmed yet is listed without a payment');
select is((select array[i->>'bond',i->>'confirmed',i->>'sale_pending']
  from jsonb_array_elements(pg_temp.late('past_draw')->'items') i where i->>'movement_id'=pg_temp.id('mov5')::text),
  array['0050','false','true'],'cash on a pending sale says the sale is pending');
select is((select count(*)::int from jsonb_array_elements(pg_temp.late('past_draw')->'items') i
  where i->>'movement_id'=pg_temp.id('mov2')::text),0,'cash reported on the cutoff day is not late');
select is((pg_temp.late('future_draw')->>'payments')::int,0,'nothing is late for a cutoff that has not come');
-- Who sees what.
select pg_temp.act_as(2);
select is((pg_temp.late('past_draw')->>'detail')::boolean,true,'treasury sees the detail');
select pg_temp.act_as(4);
select is((select array[v->>'payments',v->>'unconfirmed',v->>'detail',coalesce(v->>'amount','null'),v->>'items']
  from (select pg_temp.late('past_draw') v) x),
  array['3','2','false','null','[]'],'a draw reader without financial or movement access sees counts only');
select pg_temp.act_as(3);
select throws_ok($$select pg_temp.late('past_draw')$$,'42501',null,'without draw read access it is denied');
select pg_temp.act_as(1);
select throws_ok($$select public.draw_late_reported_payments(gen_random_uuid())$$,'P0002',null,'unknown draw');
select throws_ok($$select public.draw_late_reported_payments(null)$$,'22023',null,'null draw');
-- Enabled with a reason, confirmed cash no longer counts as late.
select lives_ok($$select public.payment_override_eligibility_date(pg_temp.id('pay1'),pg_temp.today()-1,'Pagó a tiempo','178-override')$$,
  'admin enables the late payment with a reason');
select is((pg_temp.late('past_draw')->>'payments')::int,2,'only the unconfirmed cash is left');

-- Before the draw day, late reported cash alone needs a reason.
insert into ids values('r-late-only',public.draw_generate_roster(pg_temp.id('late_only'),'178-gen-late-only'));
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('late_only'),'178-late-only-no-reason')$$,
  '22023','a reason is required to freeze a roster on or after the draw day or with late reported cash',
  'before the draw day, unresolved late cash needs a reason');
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('late_only'),'178-late-only','Se confirman después')$$,
  'with a reason it freezes');
select is((select array[new_value->>'on_or_after_draw_day',new_value->>'late_reported'] from public.audit_log
  where request_id='178-late-only'),array['false','2'],'the audit row says it was before the draw day, with late cash');

-- On the draw day itself, with nothing late, a reason is still required (00:00 Buenos Aires on).
insert into ids values('r-today',public.draw_generate_roster(pg_temp.id('today_draw'),'178-gen-today'));
select is((pg_temp.late('today_draw')->>'payments')::int,0,'nothing is late for the draw of today');
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('today_draw'),'178-today-no-reason')$$,
  '22023','a reason is required to freeze a roster on or after the draw day or with late reported cash',
  'on the draw day a reason is required even with nothing late');
select is((select array[new_value->>'on_or_after_draw_day',new_value->>'late_reported'] from public.audit_log
  where request_id='178-today-no-reason'),null::text[],'the rejected call writes no audit');

-- Before the draw day, with nothing late, freezing needs no reason.
insert into ids values('r-future',public.draw_generate_roster(pg_temp.id('future_draw'),'178-gen-future'));
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('future_draw'),'178-freeze-future')$$,'freeze before the draw day without reason');
select is((select array[coalesce(reason,'null'),new_value->>'on_or_after_draw_day',new_value->>'late_reported'] from public.audit_log
  where request_id='178-freeze-future'),array['null','false','0'],'the audit row has no reason, before the draw day, nothing late');

-- From the draw day (and here with late cash unresolved too) a reason is required.
insert into ids values('r-past',public.draw_generate_roster(pg_temp.id('past_draw'),'178-gen-past'));
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-no-reason')$$,
  '22023','a reason is required to freeze a roster on or after the draw day or with late reported cash','no reason is rejected');
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-blank',$r$   $r$)$$,
  '22023','a reason is required to freeze a roster on or after the draw day or with late reported cash','a blank reason is rejected');
select throws_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-long',repeat('🧯',1001))$$,
  '22023','reason must be at most 1000 characters','a reason over 1000 characters is rejected');
select is((select status from public.draws where id=pg_temp.id('past_draw')),'roster_generated','rejected calls leave the roster generated');
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-late',' La oficina se atrasó ')$$,
  'with a reason it freezes');
select is((select array[reason,new_value->>'on_or_after_draw_day',new_value->>'late_reported'] from public.audit_log where request_id='178-late'),
  array['La oficina se atrasó','true','2'],'the audit row keeps the trimmed reason, the draw day and the unresolved count');
-- Calling again on the frozen roster is still the idempotent no-op, reason or not.
select lives_ok($$select public.draw_freeze_roster(pg_temp.id('past_draw'),'178-again')$$,'re-freezing a frozen roster is a no-op');
reset role;

select * from finish();
rollback;
