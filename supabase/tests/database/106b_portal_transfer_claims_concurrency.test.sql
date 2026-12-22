-- SAN-214: portal transfer notices race with each other and with cash on the same sale (real committed sessions).
begin;
select plan(11);
set local client_min_messages=warning;
create extension if not exists dblink with schema extensions;
create temp table race(k text primary key,v text not null);
create function pg_temp.v(text) returns text language sql stable as $$select v from race where k=$1$$;
create function pg_temp.exec(text,text) returns void language plpgsql as $$begin perform extensions.dblink_exec($1,$2); end$$;
create function pg_temp.fetch(text,text) returns text language sql as $$select v from extensions.dblink($1,$2) as t(v text)$$;
create function pg_temp.drain(text) returns text language plpgsql as $$
declare v text; msg text; rowcount int;
begin
  select t.v into v from extensions.dblink_get_result($1,false) as t(v text);
  msg:=extensions.dblink_error_message($1);
  loop
    perform * from extensions.dblink_get_result($1,false) as t(v text);
    get diagnostics rowcount=row_count;
    exit when rowcount=0;
  end loop;
  return case when msg='OK' then v else msg end;
end$$;
create function pg_temp.waiting(int) returns boolean language plpgsql as $$begin
  for n in 1..100 loop
    if exists(select 1 from pg_stat_activity where pid=$1 and wait_event_type='Lock') then return true; end if;
    perform pg_sleep(0.02);
  end loop;
  return false;
end$$;
select extensions.dblink_connect(n,format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database()))
from unnest(array['cash_setup','cash_a','cash_b','cash_c'])n;
insert into race select k,gen_random_uuid()::text from unnest(array['user','profile','campaign','collector','buyer','bond','sale','plan','installment',
  'bond2','sale2','plan2','installment2','bond3','sale3','plan3','installment3'])k;
select pg_temp.exec('cash_setup',format($sql$
insert into auth.users(id,email) values(%1$L,%1$L||'@claims214.example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values(%2$L,%1$L,'Claim race',%1$L||'@claims214.example.com','active');
insert into public.user_roles(user_id,role_id) select %2$L,id from public.roles where name in ('admin','collector');
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
values(%3$L,'Claim race '||%3$L,100,1,100,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id=%3$L;
insert into public.collectors(id,display_name,user_profile_id) values(%4$L,'Claim race',%2$L);
insert into public.buyers(id,type,first_name) values(%5$L,'individual','Claim race');
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(%6$L,%3$L,'simple','printed',1,100);
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=%4$L where id=%6$L;
update public.bonds set commercial_status='sold',current_buyer_id=%5$L where id=%6$L;
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by)
values(%7$L,%3$L,%6$L,%5$L,%4$L,'installments',100,%2$L);
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%8$L,%7$L,1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount)
values(%9$L,%8$L,1,(now() at time zone 'America/Argentina/Buenos_Aires')::date,100);
$sql$,pg_temp.v('user'),pg_temp.v('profile'),pg_temp.v('campaign'),pg_temp.v('collector'),pg_temp.v('buyer'),pg_temp.v('bond'),pg_temp.v('sale'),pg_temp.v('plan'),pg_temp.v('installment')));
-- Two more sales of the same collector and campaign: settlement close vs cash, and transfer reservations.
select pg_temp.exec('cash_setup',format($sql$
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(%1$L,%2$L,'simple','printed',1,100);
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=%3$L where id=%1$L;
update public.bonds set commercial_status='sold',current_buyer_id=%4$L where id=%1$L;
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by)
values(%5$L,%2$L,%1$L,%4$L,%3$L,'installments',100,%6$L);
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%7$L,%5$L,1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount)
values(%8$L,%7$L,1,(now() at time zone 'America/Argentina/Buenos_Aires')::date,100);
$sql$,pg_temp.v('bond'||n),pg_temp.v('campaign'),pg_temp.v('collector'),pg_temp.v('buyer'),pg_temp.v('sale'||n),pg_temp.v('profile'),pg_temp.v('plan'||n),pg_temp.v('installment'||n)))
from unnest(array['2','3'])n;
select pg_temp.fetch(n,format('select set_config(''request.jwt.claims'',%L,false)',jsonb_build_object('sub',pg_temp.v('user'),'role','authenticated')::text))
from unnest(array['cash_a','cash_b','cash_c'])n;
select pg_temp.exec('cash_c','set statement_timeout=''8s''');
select pg_temp.exec(n,'set role authenticated; set statement_timeout=''8s''') from unnest(array['cash_a','cash_b'])n;
insert into race values('pid_b',pg_temp.fetch('cash_b','select pg_backend_pid()::text'));
-- The paid_at is now(), not now() - 1 hour: the sale is dated today in Buenos Aires, so between 00:00 and 01:00 an hour earlier
-- is the day before the sale and the notice is refused with "payment date cannot be before the sale date".
create function pg_temp.notice(k text,n numeric,op text,req text) returns text language sql as $$
select format('select (public.portal_transfer_claim_submit(%L,%s,%L::jsonb,%L,%L::timestamptz,%L))::text',pg_temp.v('sale'||$1),$2,
jsonb_build_array(jsonb_build_object('installment_id',pg_temp.v('installment'||$1),'amount_applied',$2))::text,$3,
case when $3 is null then now()::text end,$4)$$;
create function pg_temp.cash(k text,n numeric,req text) returns text language sql as $$
select format('select public.portal_payment_submit(%L,%s,''cash'',%L::jsonb,null,%L)::text',pg_temp.v('sale'||$1),$2,
jsonb_build_array(jsonb_build_object('installment_id',pg_temp.v('installment'||$1),'amount_applied',$2))::text,$3)$$;
-- Notice against notice: the second waits for the per-sale lock and then sees the first reservation.
select pg_temp.exec('cash_a','begin');
select pg_temp.fetch('cash_a',pg_temp.notice('',60,'R1','106b-n1'));
select extensions.dblink_send_query('cash_b',pg_temp.notice('',60,null,'106b-n2'));
select ok(pg_temp.waiting(pg_temp.v('pid_b')::int),'a second notice on the same sale waits for the first');
select pg_temp.exec('cash_a','commit');
select matches(pg_temp.drain('cash_b'),'exceed installment amount','the second notice refuses to oversubscribe the installment');
-- Cash against notice: the 40 left are taken by the cash, so the notice of 40 is refused.
select pg_temp.exec('cash_a','begin');
select pg_temp.fetch('cash_a',pg_temp.cash('',40,'106b-cash'));
select extensions.dblink_send_query('cash_b',pg_temp.notice('',40,'R2','106b-n3'));
select ok(pg_temp.waiting(pg_temp.v('pid_b')::int),'a notice waits for a concurrent cash collection of the same sale');
select pg_temp.exec('cash_a','commit');
select matches(pg_temp.drain('cash_b'),'exceed installment amount','the notice after the cash refuses to oversubscribe');
-- The same request twice at once: one notice, the other answers as its replay.
select pg_temp.exec('cash_a','begin');
select pg_temp.fetch('cash_a',pg_temp.notice('2',30,'R3','106b-replay'));
select extensions.dblink_send_query('cash_b',pg_temp.notice('2',30,'R3','106b-replay'));
select ok(pg_temp.waiting(pg_temp.v('pid_b')::int),'the repeated request waits for the first');
select pg_temp.exec('cash_a','commit');
select matches(pg_temp.drain('cash_b'),'"replay": true','the repeated request answers with the same notice');
select is(pg_temp.fetch('cash_setup',format('select count(*)::text from public.movement_claims where request_id=''106b-replay'' and sale_id=%L',pg_temp.v('sale2'))),'1','the repeated request creates one notice');
select is(pg_temp.fetch('cash_setup',format('select count(*)::text from public.movement_claims where sale_id=%L and status=''open''',pg_temp.v('sale'))),'1','only the first notice of the first sale stays open');
-- Committed rows are scoped to this campaign/profile; trigger bypass is only for test cleanup.
select pg_temp.exec('cash_setup',format($sql$
set session_replication_role=replica;
delete from public.movement_claims where sale_id in (select id from public.sales where campaign_id=%3$L);
delete from public.collector_ledger_entries where campaign_id=%3$L;
delete from public.payment_installments where installment_id in (select i.id from public.installments i join public.payment_plans pp on pp.id=i.payment_plan_id join public.sales s on s.id=pp.sale_id where s.campaign_id=%3$L);
delete from public.movement_allocations where sale_id in (select id from public.sales where campaign_id=%3$L);
delete from public.ingestion_events where movement_id in(select id from public.received_movements where campaign_id=%3$L);
delete from public.payments where campaign_id=%3$L;
delete from public.settlements where campaign_id=%3$L;
delete from public.received_movements where campaign_id=%3$L;
delete from public.installments where payment_plan_id in (select pp.id from public.payment_plans pp join public.sales s on s.id=pp.sale_id where s.campaign_id=%3$L);
delete from public.payment_plans where sale_id in (select id from public.sales where campaign_id=%3$L);
delete from public.sales where campaign_id=%3$L;
delete from public.bonds where campaign_id=%3$L;
delete from public.audit_log where actor_user_id=%6$L;
delete from public.collectors where id=%7$L;
delete from public.buyers where id=%8$L;
delete from public.campaigns where id=%3$L;
delete from public.user_roles where user_id=%6$L;
delete from public.profiles where id=%6$L;
delete from auth.users where id=%9$L;
set session_replication_role=origin;
$sql$,pg_temp.v('installment'),pg_temp.v('sale'),pg_temp.v('campaign'),pg_temp.v('plan'),pg_temp.v('bond'),pg_temp.v('profile'),pg_temp.v('collector'),pg_temp.v('buyer'),pg_temp.v('user')));
select is(pg_temp.fetch('cash_setup',format('select count(*)::text from public.received_movements where campaign_id=%L',pg_temp.v('campaign'))),'0','committed notice fixtures cleaned up');
select is(pg_temp.fetch('cash_setup',format('select count(*)::text from public.movement_claims where sale_id in (%L,%L,%L)',pg_temp.v('sale'),pg_temp.v('sale2'),pg_temp.v('sale3'))),'0','committed notices cleaned up');
select is(pg_temp.fetch('cash_setup',format('select count(*)::text from public.sales where campaign_id=%L',pg_temp.v('campaign'))),'0','committed sales cleaned up');
select extensions.dblink_disconnect(n) from unnest(array['cash_setup','cash_a','cash_b','cash_c'])n;
select * from finish();
rollback;
