-- Real committed-session races; every async result is drained before connection reuse.
begin;
select plan(10);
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
from unnest(array['corr_setup','corr_a','corr_b'])n;
insert into race select k,gen_random_uuid()::text from unnest(array['user','profile','campaign','collector','buyer',
  'bond1','sale1','plan1','inst1','bond2','sale2','plan2','inst2','bond3','sale3','plan3','inst3','bond4','sale4','plan4','inst4',
  'bond5','sale5','plan5','inst5','m1','m2','m3','m4','settlement'])k;
select pg_temp.exec('corr_setup',format($sql$
insert into auth.users(id,email) values(%1$L,%1$L||'@corr211.example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status) values(%2$L,%1$L,'Corr race',%1$L||'@corr211.example.com','active');
insert into public.user_roles(user_id,role_id) select %2$L,id from public.roles where name='admin';
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at)
values(%3$L,'Corr race '||%3$L,100,1,100,'base_number',now()-interval '1 day',now()+interval '1 year');
update public.campaigns set status='active' where id=%3$L;
insert into public.collectors(id,display_name) values(%4$L,'Corr race');
insert into public.buyers(id,type,first_name) values(%5$L,'individual','Corr race');
$sql$,pg_temp.v('user'),pg_temp.v('profile'),pg_temp.v('campaign'),pg_temp.v('collector'),pg_temp.v('buyer')));
select pg_temp.exec('corr_setup',format($sql$
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(%1$L,%2$L,'simple','printed',1,100);
update public.bonds set commercial_status='delivered_to_collector',current_collector_id=%3$L where id=%1$L;
update public.bonds set commercial_status='sold',current_buyer_id=%4$L where id=%1$L;
insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(%5$L,%2$L,%1$L,%4$L,%3$L,'installments',100,%6$L);
insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%7$L,%5$L,1,100);
insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(%8$L,%7$L,1,(now() at time zone 'America/Argentina/Buenos_Aires')::date,100);
$sql$,pg_temp.v('bond'||n),pg_temp.v('campaign'),pg_temp.v('collector'),pg_temp.v('buyer'),pg_temp.v('sale'||n),pg_temp.v('profile'),pg_temp.v('plan'||n),pg_temp.v('inst'||n)))
from unnest(array['1','2','3','4','5'])n;
-- m1: 100 confirmed on sale1 (attach vs reversal). m2: 200, 50 confirmed on sale2, then 50 more proposed (annul vs confirm).
select pg_temp.exec('corr_setup',format($sql$
insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
  (%1$L,'manual','211b-'||%1$L,'transfer',100,now(),'instant'),(%2$L,'manual','211b-'||%2$L,'transfer',200,now(),'instant'),
  (%3$L,'manual','211b-'||%3$L,'transfer',100,now(),'instant'),(%4$L,'manual','211b-'||%4$L,'transfer',100,now(),'instant');
$sql$,pg_temp.v('m1'),pg_temp.v('m2'),pg_temp.v('m3'),pg_temp.v('m4')));
select pg_temp.fetch(n,format('select set_config(''request.jwt.claims'',%L,false)',jsonb_build_object('sub',pg_temp.v('user'),'role','authenticated')::text))
from unnest(array['corr_a','corr_b'])n;
select pg_temp.exec(n,'set role authenticated; set statement_timeout=''8s''') from unnest(array['corr_a','corr_b'])n;
insert into race values('pid_b',pg_temp.fetch('corr_b','select pg_backend_pid()::text'));
create function pg_temp.alloc(m text,k text,amount int,req text) returns text language sql as $$
select format('select ''ok-''||public.movement_allocate(%L,%L,%L::jsonb,%L)::text',pg_temp.v($1),pg_temp.v('sale'||$2),
  jsonb_build_array(jsonb_build_object('installment_id',pg_temp.v('inst'||$2),'amount',$3))::text,$4)$$;
select pg_temp.fetch('corr_a',pg_temp.alloc('m1','1',100,'211b-a1')) is not null;
select pg_temp.fetch('corr_a',format('select public.movement_confirm(%L,''211b-c1'')::text',pg_temp.v('m1'))) is not null;
select pg_temp.fetch('corr_a',pg_temp.alloc('m2','2',50,'211b-a2')) is not null;
select pg_temp.fetch('corr_a',format('select public.movement_confirm(%L,''211b-c2'')::text',pg_temp.v('m2'))) is not null;
insert into race values('settlement_id',pg_temp.fetch('corr_a',format('select public.settlement_open(%L,%L,''211b-open'')::text',pg_temp.v('campaign'),pg_temp.v('collector'))));
insert into race values('p1',pg_temp.fetch('corr_setup',format('select id::text from public.payments where received_movement_id=%L',pg_temp.v('m1'))));
insert into race values('p2',pg_temp.fetch('corr_setup',format('select id::text from public.payments where received_movement_id=%L',pg_temp.v('m2'))));
-- Attach holds the settlement and the payment (a transfer's movement is not locked); the reversal waits at the
-- payment inside payment_apply_correction and is refused there: nothing is annulled, no deadlock.
select pg_temp.exec('corr_a','begin');
select pg_temp.fetch('corr_a',format('select ''attached'' from (select public.settlement_attach_confirmed_payments(%L,array[%L::uuid],''211b-attach'')) x',pg_temp.v('settlement_id'),pg_temp.v('p1')));
select extensions.dblink_send_query('corr_b',format('select public.movement_revert(%L,''Contracargo'',''211b-revert'')::text',pg_temp.v('m1')));
select ok(pg_temp.waiting(pg_temp.v('pid_b')::int),'reversal waits for the attach');
select pg_temp.exec('corr_a','commit');
select matches(pg_temp.drain('corr_b'),'detach the (movement )?payments? from the open settlement','reversal refuses the newly attached payment without deadlock');
-- An annul holds the movement before installments; confirming the rest of the same movement waits, no deadlock.
select pg_temp.fetch('corr_a',pg_temp.alloc('m2','2',50,'211b-a3')) is not null;
select pg_temp.exec('corr_a','begin');
select pg_temp.fetch('corr_a',format('select ''annulled'' from (select public.payment_annul(%L,''Mal cargado'',''211b-annul'')) x',pg_temp.v('p2')));
select extensions.dblink_send_query('corr_b',format('select public.movement_confirm(%L,''211b-c3'')->>''status''',pg_temp.v('m2')));
select ok(pg_temp.waiting(pg_temp.v('pid_b')::int),'confirmation waits for the correction at the movement');
select pg_temp.exec('corr_a','commit');
select is(pg_temp.drain('corr_b'),'partially_applied','confirmation completes after the annul without deadlock');
select is(pg_temp.fetch('corr_setup',format('select count(*)::text from public.payments where received_movement_id=%L and status=''confirmed''',pg_temp.v('m2'))),'1','only the new payment is live');
-- Closing the settlement holds it; the reversal waits at the settlement (its first lock) and then reverts the
-- now-rendered payment through the audited correction. No deadlock.
select pg_temp.exec('corr_a','begin');
select pg_temp.fetch('corr_a',format('select ''closed'' from (select public.settlement_close(%L,''211b-close'')) x',pg_temp.v('settlement_id')));
select extensions.dblink_send_query('corr_b',format('select public.movement_revert(%L,''Contracargo'',''211b-revert-closed'')->>''status''',pg_temp.v('m1')));
select ok(pg_temp.waiting(pg_temp.v('pid_b')::int),'reversal waits for the settlement close');
select pg_temp.exec('corr_a','commit');
select is(pg_temp.drain('corr_b'),'reverted','reversal of the closed payment completes without deadlock');
-- Two reassociations into the same installment: the second waits for the installment and is refused, no overpayment.
select pg_temp.fetch('corr_a',pg_temp.alloc('m3','4',100,'211b-a4')) is not null;
select pg_temp.fetch('corr_a',format('select public.movement_confirm(%L,''211b-c4'')::text',pg_temp.v('m3'))) is not null;
select pg_temp.fetch('corr_a',pg_temp.alloc('m4','5',100,'211b-a5')) is not null;
select pg_temp.fetch('corr_a',format('select public.movement_confirm(%L,''211b-c5'')::text',pg_temp.v('m4'))) is not null;
create function pg_temp.reassoc(m text,req text) returns text language sql as $$
select format('select ''moved'' from (select public.payment_reassociate_transfer((select id from public.payments where received_movement_id=%L and status=''confirmed''),%L,%L::jsonb,''Bono equivocado'',%L)) x',
  pg_temp.v($1),pg_temp.v('sale3'),jsonb_build_array(jsonb_build_object('installment_id',pg_temp.v('inst3'),'amount_applied',100))::text,$2)$$;
select pg_temp.exec('corr_a','begin');
select pg_temp.fetch('corr_a',pg_temp.reassoc('m3','211b-reassoc-a'));
select extensions.dblink_send_query('corr_b',pg_temp.reassoc('m4','211b-reassoc-b'));
select ok(pg_temp.waiting(pg_temp.v('pid_b')::int),'second reassociation waits for the destination installment');
select pg_temp.exec('corr_a','commit');
select matches(pg_temp.drain('corr_b'),'insufficient remaining amount','second reassociation is refused, the installment is not overpaid');
select pg_temp.exec('corr_setup',format($sql$
set session_replication_role=replica;
delete from public.collector_ledger_entries where campaign_id=%1$L;
delete from public.payment_installments where payment_id in (select id from public.payments where campaign_id=%1$L);
delete from public.movement_allocations where movement_id in (%2$L,%3$L,%8$L,%9$L);
delete from public.ingestion_events where movement_id in (%2$L,%3$L,%8$L,%9$L);
delete from public.payments where campaign_id=%1$L;
delete from public.settlements where campaign_id=%1$L;
delete from public.received_movements where id in (%2$L,%3$L,%8$L,%9$L);
delete from public.installments where payment_plan_id in (select pp.id from public.payment_plans pp join public.sales s on s.id=pp.sale_id where s.campaign_id=%1$L);
delete from public.payment_plans where sale_id in (select id from public.sales where campaign_id=%1$L);
delete from public.sales where campaign_id=%1$L;
delete from public.bonds where campaign_id=%1$L;
delete from public.audit_log where actor_user_id=%4$L;
delete from public.collectors where id=%5$L;
delete from public.buyers where id=%6$L;
delete from public.campaigns where id=%1$L;
delete from public.user_roles where user_id=%4$L;
delete from public.profiles where id=%4$L;
delete from auth.users where id=%7$L;
set session_replication_role=origin;
$sql$,pg_temp.v('campaign'),pg_temp.v('m1'),pg_temp.v('m2'),pg_temp.v('profile'),pg_temp.v('collector'),pg_temp.v('buyer'),pg_temp.v('user'),pg_temp.v('m3'),pg_temp.v('m4')));
select is(pg_temp.fetch('corr_setup',format('select count(*)::text from public.received_movements where id in (%L,%L)',pg_temp.v('m1'),pg_temp.v('m2'))),'0','committed fixtures cleaned up');
select extensions.dblink_disconnect(n) from unnest(array['corr_setup','corr_a','corr_b'])n;
select * from finish();
rollback;
