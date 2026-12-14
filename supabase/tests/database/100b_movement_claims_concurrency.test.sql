begin;
select plan(8);
-- SAN-210: a claim submission and the ingest of its movement serialise on the operation number.
reset role;
create extension if not exists dblink with schema extensions;
create temp table r210(k text primary key,v text not null);
create function pg_temp.rv(k text) returns text language sql stable as $$select v from r210 where r210.k=$1$$;
insert into r210 select k,gen_random_uuid()::text from unnest(array['auth','profile','campaign','collector','bond','buyer','sale','plan','inst','buyer_sale','bond2','sale2','plan2','inst2'])k;
select extensions.dblink_connect(c,format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database())) from unnest(array['c210_setup','c210_a','c210_b','c210_c'])c;
create function pg_temp.rx(c text,q text) returns void language plpgsql as $$begin perform extensions.dblink_exec(c,q);end$$;
create function pg_temp.rf(c text,q text) returns text language sql as $$select v from extensions.dblink(c,q) as t(v text)$$;
create function pg_temp.rwait(pid int) returns boolean language plpgsql as $$begin for i in 1..200 loop if exists(select 1 from pg_stat_activity where pg_stat_activity.pid=$1 and wait_event_type='Lock') then return true;end if;perform pg_sleep(0.02);end loop;return false;end$$;
create function pg_temp.rr(c text) returns text language plpgsql as $$declare v text;e text;begin select t.v into v from extensions.dblink_get_result(c,false)as t(v text);e:=extensions.dblink_error_message(c);perform * from extensions.dblink_get_result(c,false)as t(v text);return case when e='OK' then coalesce(v,'ok') else split_part(e,E'\n',1)end;end$$;
select pg_temp.rx('c210_setup',format($q$
 insert into auth.users(id,email) values(%1$L,%1$L||'@race210.local');
 insert into public.profiles(id,auth_user_id,full_name,email,status) values(%2$L,%1$L,'Race collector',%1$L||'@race210.local','active');
 insert into public.user_roles(user_id,role_id) select %2$L,id from public.roles where name='collector';
 insert into public.collectors(id,display_name,user_profile_id) values(%3$L,'Race210',%2$L);
 insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode) values(%4$L,'Race210',100,1,100,'base_number');
 update public.campaigns set status='active',starts_at=(now() at time zone 'America/Argentina/Buenos_Aires')::date-1,ends_at=(now() at time zone 'America/Argentina/Buenos_Aires')::date+365 where id=%4$L;
 insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(%5$L,%4$L,'simple','printed',1,100,'available');
 insert into public.buyers(id,type,first_name) values(%6$L,'individual','Race210');
 insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(%7$L,%4$L,%5$L,%6$L,%3$L,'installments',100,%2$L);
 insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%8$L,%7$L,1,100);
 insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(%9$L,%8$L,1,'2026-01-01',100);
 -- A second sale of the same collector: the lock-order scenario claims its own installment (the first one is reserved by the first claim).
 insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(%10$L,%4$L,'simple','printed',1,100,'available');
 insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(%11$L,%4$L,%10$L,%6$L,%3$L,'installments',100,%2$L);
 insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%12$L,%11$L,1,100);
 insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(%13$L,%12$L,1,'2026-01-01',100);
$q$,pg_temp.rv('auth'),pg_temp.rv('profile'),pg_temp.rv('collector'),pg_temp.rv('campaign'),pg_temp.rv('bond'),pg_temp.rv('buyer'),pg_temp.rv('sale'),pg_temp.rv('plan'),pg_temp.rv('inst'),pg_temp.rv('bond2'),pg_temp.rv('sale2'),pg_temp.rv('plan2'),pg_temp.rv('inst2')));
insert into r210 values('pid_b',pg_temp.rf('c210_b','select pg_backend_pid()::text')),('pid_a',pg_temp.rf('c210_a','select pg_backend_pid()::text'));
select pg_temp.rx('c210_a',format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('auth'),'role','authenticated')::text));
create function pg_temp.run210() returns setof text language plpgsql as $$
declare s text;
begin
 perform pg_temp.rx('c210_a','begin');
 s:=pg_temp.rf('c210_a',format($q$select public.movement_claim_submit(%L,jsonb_build_array(jsonb_build_object('installment_id',%L,'amount',100)),'RACE210',null,null,'race210-claim')->>'status'$q$,pg_temp.rv('sale'),pg_temp.rv('inst')));
 return next is(s,'open','concurrency: the claim is open while its movement is not committed');
 perform extensions.dblink_send_query('c210_b',$q$select public.movement_ingest('manual','race210-mv',100,'ARS',now(),'instant','in','RACE210','BOMBEROS',null,null,'{}'::jsonb,'{}'::jsonb,'unverified','transfer',null,null,'race210-ingest')->>'created'$q$);
 return next ok(pg_temp.rwait(pg_temp.rv('pid_b')::int),'concurrency: ingest waits for the uncommitted claim');
 perform pg_temp.rx('c210_a','commit');
 return next is(pg_temp.rr('c210_b'),'true','concurrency: ingest creates the movement after the claim commits');
 return next is(pg_temp.rf('c210_setup',$q$select status from public.movement_claims where request_id='race210-claim'$q$),'matched','concurrency: the claim is matched, not lost');
 return next is(pg_temp.rf('c210_setup',$q$select count(*)::text from public.movement_allocations a join public.received_movements m on m.id=a.movement_id where m.source_ref='race210-mv' and a.method='collector_claim' and a.status='proposed'$q$),'1','concurrency: the allocation was proposed');
end$$;
select * from pg_temp.run210();
-- Lock order movement -> sale: a claim submission must not hold the sale (FK KEY SHARE) while waiting for a movement
-- that movement_confirm holds and is about to take the same sale FOR UPDATE.
select pg_temp.rx('c210_setup',$q$insert into public.received_movements(source,source_ref,method,gross_amount,paid_at,paid_at_precision,operation_number,receiving_account) values('manual','race210b-mv','transfer',100,now(),'instant','RACE210B','BOMBEROS')$q$);
create function pg_temp.run210b() returns setof text language plpgsql as $$
declare s text;
begin
 perform pg_temp.rx('c210_c','begin');
 perform pg_temp.rf('c210_c',$q$select '1' from public.received_movements where source_ref='race210b-mv' for update$q$);
 perform extensions.dblink_send_query('c210_a',format($q$select public.movement_claim_submit(%L,jsonb_build_array(jsonb_build_object('installment_id',%L,'amount',100)),'RACE210B',null,null,'race210b-claim')->>'status'$q$,pg_temp.rv('sale2'),pg_temp.rv('inst2')));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_a')::int),'lock order: the claim waits for the movement before touching the sale');
 s:=pg_temp.rf('c210_c',format($q$select '1' from public.sales where id=%L for update$q$,pg_temp.rv('sale2')));
 return next is(s,'1','lock order: the confirm side takes the sale without a deadlock');
 perform pg_temp.rx('c210_c','commit');
 return next is(pg_temp.rr('c210_a'),'matched','lock order: the claim completes after the movement is released');
end$$;
select * from pg_temp.run210b();
select pg_temp.rx('c210_setup',format($q$
 begin;
 alter table public.audit_log disable trigger user;
 alter table public.movement_allocations disable trigger user;
 alter table public.movement_claims disable trigger user;
 alter table public.ingestion_events disable trigger user;
 alter table public.received_movements disable trigger user;
 alter table public.installments disable trigger user;
 alter table public.payment_plans disable trigger user;
 alter table public.sales disable trigger user;
 alter table public.bonds disable trigger user;
 alter table public.buyers disable trigger user;
 alter table public.collectors disable trigger user;
 alter table public.campaigns disable trigger user;
 delete from public.audit_log where request_id like 'race210%%' or actor_user_id=%2$L;
 delete from public.movement_allocations where movement_id in (select id from public.received_movements where source_ref like 'race210%%');
 delete from public.movement_claims where request_id like 'race210%%';
 delete from public.ingestion_events where source_ref like 'race210%%';
 delete from public.received_movements where source_ref like 'race210%%';
 delete from public.installments where payment_plan_id in (select id from public.payment_plans where sale_id in (select id from public.sales where campaign_id=%4$L));
 delete from public.payment_plans where sale_id in (select id from public.sales where campaign_id=%4$L);
 delete from public.sales where campaign_id=%4$L;
 delete from public.bonds where campaign_id=%4$L;
 delete from public.buyers where id=%5$L;
 delete from public.collectors where id=%6$L;
 delete from public.campaigns where id=%4$L;
 delete from public.user_roles where user_id=%2$L;
 delete from public.profiles where id=%2$L;
 delete from auth.users where id=%1$L;
 alter table public.audit_log enable trigger user;
 alter table public.movement_allocations enable trigger user;
 alter table public.movement_claims enable trigger user;
 alter table public.ingestion_events enable trigger user;
 alter table public.received_movements enable trigger user;
 alter table public.installments enable trigger user;
 alter table public.payment_plans enable trigger user;
 alter table public.sales enable trigger user;
 alter table public.bonds enable trigger user;
 alter table public.buyers enable trigger user;
 alter table public.collectors enable trigger user;
 alter table public.campaigns enable trigger user;
 commit;
$q$,pg_temp.rv('auth'),pg_temp.rv('profile'),pg_temp.rv('plan'),pg_temp.rv('campaign'),pg_temp.rv('buyer'),pg_temp.rv('collector')));
select extensions.dblink_disconnect(c) from unnest(array['c210_setup','c210_a','c210_b','c210_c'])c;
select * from finish();
rollback;
