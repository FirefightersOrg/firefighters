begin;
select plan(18);
-- SAN-217: movement_claim_submit serialises on the per-sale reservation lock, replays under it, and takes its row locks
-- in the order of movement_confirm (movement -> campaign share -> bond -> sale -> installments), so it never deadlocks.
reset role;
create extension if not exists dblink with schema extensions;
create temp table r217(k text primary key,v text not null);
create function pg_temp.rv(k text) returns text language sql stable as $$select v from r217 where r217.k=$1$$;
insert into r217 select k,gen_random_uuid()::text from unnest(array['auth','profile','campaign','collector','bond','buyer','sale','plan','n1','n2','n3','n4','n5','n6','admin_auth','admin_profile','m2','m3'])k;
select extensions.dblink_connect(c,format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database())) from unnest(array['c217_setup','c217_a','c217_b','c217_c'])c;
create function pg_temp.rx(c text,q text) returns void language plpgsql as $$begin perform extensions.dblink_exec(c,q);end$$;
create function pg_temp.rf(c text,q text) returns text language sql as $$select v from extensions.dblink(c,q) as t(v text)$$;
create function pg_temp.rwait(pid int) returns boolean language plpgsql as $$begin for i in 1..250 loop if exists(select 1 from pg_stat_activity where pg_stat_activity.pid=$1 and wait_event_type='Lock') then return true;end if;perform pg_sleep(0.02);end loop;return false;end$$;
create function pg_temp.rr(c text) returns text language plpgsql as $$declare v text;e text;begin select t.v into v from extensions.dblink_get_result(c,false)as t(v text);e:=extensions.dblink_error_message(c);perform * from extensions.dblink_get_result(c,false)as t(v text);return case when e='OK' then coalesce(v,'ok') else split_part(e,E'\n',1)end;end$$;
create function pg_temp.claim(sale text,inst text,amount int,op text,req text) returns text language sql stable as $$
  select format($q$select public.movement_claim_submit(%L,jsonb_build_array(jsonb_build_object('installment_id',%L,'amount',%s)),%L,null,null,%L)->>'status'$q$,pg_temp.rv(sale),pg_temp.rv(inst),amount,op,req) $$;
create function pg_temp.notice(sale text,inst text,amount int,op text,req text) returns text language sql stable as $$
  select format($q$select public.portal_transfer_claim_submit(%L,%s,jsonb_build_array(jsonb_build_object('installment_id',%L,'amount_applied',%s)),%L,now(),%L)->>'status'$q$,pg_temp.rv(sale),amount,pg_temp.rv(inst),amount,op,req) $$;
select pg_temp.rx('c217_setup',format($q$
 insert into auth.users(id,email) values(%1$L,%1$L||'@race217.local'),(%15$L,%15$L||'@race217.local');
 insert into public.profiles(id,auth_user_id,full_name,email,status) values(%2$L,%1$L,'Race collector',%1$L||'@race217.local','active'),(%16$L,%15$L,'Race admin',%15$L||'@race217.local','active');
 insert into public.user_roles(user_id,role_id) select %2$L,id from public.roles where name='collector';
 insert into public.user_roles(user_id,role_id) select %16$L,id from public.roles where name='admin';
 insert into public.collectors(id,display_name,user_profile_id) values(%3$L,'Race217',%2$L);
 insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode) values(%4$L,'Race217',1200,6,200,'base_number');
 update public.campaigns set status='active',starts_at=(now() at time zone 'America/Argentina/Buenos_Aires')::date-1,ends_at=(now() at time zone 'America/Argentina/Buenos_Aires')::date+365 where id=%4$L;
 insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status) values(%5$L,%4$L,'simple','printed',1,1200,'available');
 insert into public.buyers(id,type,first_name) values(%6$L,'individual','Race217');
 insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,created_by) values(%7$L,%4$L,%5$L,%6$L,%3$L,'installments',1200,%2$L);
 insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%8$L,%7$L,6,1200);
 insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values
  (%9$L,%8$L,1,'2026-01-01',200),(%10$L,%8$L,2,'2026-02-01',200),(%11$L,%8$L,3,'2026-03-01',200),(%12$L,%8$L,4,'2026-04-01',200),(%13$L,%8$L,5,'2026-05-01',200),(%14$L,%8$L,6,'2026-06-01',200);
 insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
  (%17$L,'manual','race217-m2','transfer',50,now(),'instant'),(%18$L,'manual','race217-m3','transfer',50,now(),'instant');
 insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method,identified_by) values
  (%17$L,'installment',%7$L,%12$L,%8$L,50,'proposed','manual',%16$L),(%18$L,'installment',%7$L,%12$L,%8$L,50,'proposed','manual',%16$L);
$q$,pg_temp.rv('auth'),pg_temp.rv('profile'),pg_temp.rv('collector'),pg_temp.rv('campaign'),pg_temp.rv('bond'),pg_temp.rv('buyer'),pg_temp.rv('sale'),pg_temp.rv('plan'),
  pg_temp.rv('n1'),pg_temp.rv('n2'),pg_temp.rv('n3'),pg_temp.rv('n4'),pg_temp.rv('n5'),pg_temp.rv('n6'),pg_temp.rv('admin_auth'),pg_temp.rv('admin_profile'),pg_temp.rv('m2'),pg_temp.rv('m3')));
insert into r217 values('pid_a',pg_temp.rf('c217_a','select pg_backend_pid()::text')),('pid_b',pg_temp.rf('c217_b','select pg_backend_pid()::text')),('pid_c',pg_temp.rf('c217_c','select pg_backend_pid()::text'));
select pg_temp.rx('c217_a',format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('auth'),'role','authenticated')::text));
select pg_temp.rx('c217_b',format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('auth'),'role','authenticated')::text));
select pg_temp.rx('c217_c',format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('admin_auth'),'role','authenticated')::text));

-- 1. Two claims of the same installment: the second waits for the per-sale lock and is refused.
create function pg_temp.run1() returns setof text language plpgsql as $$
declare s text;
begin
 perform pg_temp.rx('c217_a','begin');
 return next is(pg_temp.rf('c217_a',pg_temp.claim('sale','n1',200,'RACE217A','race217-a')),'open','capacity: the first claim reserves the installment');
 perform extensions.dblink_send_query('c217_b',pg_temp.claim('sale','n1',200,'RACE217B','race217-b'));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_b')::int),'capacity: the second claim waits for the first');
 perform pg_temp.rx('c217_a','commit');
 s:=pg_temp.rr('c217_b');
 return next ok(s like '%payment applications exceed installment amount%','capacity: the second claim is refused after the first commits, no deadlock');
 return next is(pg_temp.rf('c217_setup',$q$select count(*)::text from public.movement_claims where request_id in ('race217-a','race217-b')$q$),'1','capacity: only the first claim exists');
end$$;
select * from pg_temp.run1();

-- 2. Same request id, amount = the whole installment: the waiting twin replays, it is not refused for the capacity it reserved.
create function pg_temp.run2() returns setof text language plpgsql as $$
declare a text; b text;
begin
 perform pg_temp.rx('c217_a','begin');
 a:=pg_temp.rf('c217_a',replace(pg_temp.claim('sale','n2',200,'RACE217S','race217-same'),'->>''status''','->>''claim_id'''));
 perform extensions.dblink_send_query('c217_b',replace(pg_temp.claim('sale','n2',200,'RACE217S','race217-same'),'->>''status''','->>''claim_id'''));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_b')::int),'idempotency: the twin call waits for the per-sale lock');
 perform pg_temp.rx('c217_a','commit');
 b:=pg_temp.rr('c217_b');
 return next is(b,a,'idempotency: the twin returns the same claim (replay), not a capacity error');
 return next is(pg_temp.rf('c217_setup',$q$select count(*)::text from public.audit_log where action='movement_claim.submit' and request_id='race217-same'$q$),'1','idempotency: exactly one audit row');
end$$;
select * from pg_temp.run2();

-- 3. Lock order: a confirm-like session holds bond and sale; the claim waits before taking any installment lock, so the
-- confirm side can lock the installment without a deadlock.
create function pg_temp.run3() returns setof text language plpgsql as $$
declare s text;
begin
 perform pg_temp.rx('c217_setup','begin');
 perform pg_temp.rf('c217_setup',format($q$select '1' from public.bonds where id=%L for update$q$,pg_temp.rv('bond')));
 perform pg_temp.rf('c217_setup',format($q$select '1' from public.sales where id=%L for update$q$,pg_temp.rv('sale')));
 perform extensions.dblink_send_query('c217_b',pg_temp.claim('sale','n3',100,'RACE217LO','race217-lo'));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_b')::int),'lock order: the claim waits for bond and sale before any installment');
 return next is(pg_temp.rf('c217_setup',format($q$select '1' from public.installments where id=%L for update$q$,pg_temp.rv('n3'))),'1','lock order: the confirm side takes the installment, no deadlock');
 perform pg_temp.rx('c217_setup','commit');
 s:=pg_temp.rr('c217_b');
 return next is(s,'open','lock order: the claim completes after the confirm side commits');
end$$;
select * from pg_temp.run3();

-- 4. A real movement_confirm of another movement of the same sale, in both orders: no deadlock, consistent state.
create function pg_temp.run4() returns setof text language plpgsql as $$
declare s text;
begin
 -- confirm first, claim arrives while it is open
 perform pg_temp.rx('c217_c','begin');
 perform pg_temp.rf('c217_c',format($q$select public.movement_confirm(%L,'race217-confirm-1')->>'status'$q$,pg_temp.rv('m2')));
 -- the portal transfer notice (portal_transfer_claim_submit -> movement_claim_submit) is the claim side here
 perform extensions.dblink_send_query('c217_b',pg_temp.notice('sale','n5',100,'RACE217D1','race217-d1'));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_b')::int),'confirm first: the transfer notice waits for the confirm');
 perform pg_temp.rx('c217_c','commit');
 return next is(pg_temp.rr('c217_b'),'open','confirm first: the transfer notice completes');
 -- claim first (uncommitted), confirm of another movement arrives
 perform pg_temp.rx('c217_a','begin');
 perform pg_temp.rf('c217_a',pg_temp.claim('sale','n6',100,'RACE217D2','race217-d2'));
 perform extensions.dblink_send_query('c217_c',format($q$select public.movement_confirm(%L,'race217-confirm-2')->>'status'$q$,pg_temp.rv('m3')));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_c')::int),'claim first: the confirm waits for the claim');
 perform pg_temp.rx('c217_a','commit');
 s:=pg_temp.rr('c217_c');
 return next ok(s !~* 'deadlock|ERROR','claim first: the confirm completes without a deadlock');
 return next is(pg_temp.rf('c217_setup',format($q$select count(*)::text from public.payments where sale_id=%L and status='confirmed'$q$,pg_temp.rv('sale'))),'2','both confirms and both claims end consistent');
end$$;
select * from pg_temp.run4();


-- 5. FOR KEY SHARE on the bond: a settlement_close-like session holds the installment and then updates the bond (a no-key update).
-- The claim waits for the installment holding only KEY SHARE on the bond, so the update never waits for it: no 40P01.
create function pg_temp.run5() returns setof text language plpgsql as $$
declare s text;
begin
 perform pg_temp.rx('c217_setup','begin');
 perform pg_temp.rf('c217_setup',format($q$select '1' from public.installments where id=%L for update$q$,pg_temp.rv('n3')));
 perform extensions.dblink_send_query('c217_b',pg_temp.claim('sale','n3',100,'RACE217CL','race217-cl'));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_b')::int),'close race: the claim waits for the installment held by the close');
 perform pg_temp.rx('c217_setup',format($q$update public.bonds set financial_status_snapshot = financial_status_snapshot where id=%L$q$,pg_temp.rv('bond')));
 perform pg_temp.rx('c217_setup','commit');
 s:=pg_temp.rr('c217_b');
 return next is(s,'open','close race: the close updates the bond while the claim holds KEY SHARE, and the claim completes (no 40P01)');
 return next is(pg_temp.rf('c217_setup',$q$select count(*)::text from public.movement_claims where request_id in ('race217-lo','race217-cl')$q$),'2','close race: both claims of the installment exist (2 x 100 of 200)');
end$$;
select * from pg_temp.run5();

select pg_temp.rx('c217_setup',format($q$
 begin;
 alter table public.audit_log disable trigger user;
 alter table public.user_roles disable trigger user;
 alter table public.profiles disable trigger user;
 alter table public.movement_allocations disable trigger user;
 alter table public.movement_claims disable trigger user;
 alter table public.ingestion_events disable trigger user;
 alter table public.received_movements disable trigger user;
 alter table public.payment_installments disable trigger user;
 alter table public.payments disable trigger user;
 alter table public.installments disable trigger user;
 alter table public.payment_plans disable trigger user;
 alter table public.sales disable trigger user;
 alter table public.bonds disable trigger user;
 alter table public.buyers disable trigger user;
 alter table public.collectors disable trigger user;
 alter table public.campaigns disable trigger user;
 delete from public.audit_log where request_id like 'race217%%' or actor_user_id in (%2$L,%7$L);
 delete from public.movement_allocations where movement_id in (select id from public.received_movements where source_ref like 'race217%%');
 delete from public.movement_claims where request_id like 'race217%%';
 delete from public.ingestion_events where source_ref like 'race217%%';
 delete from public.payment_installments where payment_id in (select id from public.payments where campaign_id=%4$L);
 delete from public.payments where campaign_id=%4$L;
 delete from public.received_movements where source_ref like 'race217%%';
 delete from public.installments where payment_plan_id=%3$L;
 delete from public.payment_plans where id=%3$L;
 delete from public.sales where campaign_id=%4$L;
 delete from public.bonds where campaign_id=%4$L;
 delete from public.buyers where id=%5$L;
 delete from public.collectors where id=%6$L;
 delete from public.campaigns where id=%4$L;
 delete from public.user_roles where user_id in (%2$L,%7$L);
 delete from public.profiles where id in (%2$L,%7$L);
 delete from auth.users where id in (%1$L,%8$L);
 alter table public.audit_log enable trigger user;
 alter table public.user_roles enable trigger user;
 alter table public.profiles enable trigger user;
 alter table public.movement_allocations enable trigger user;
 alter table public.movement_claims enable trigger user;
 alter table public.ingestion_events enable trigger user;
 alter table public.received_movements enable trigger user;
 alter table public.payment_installments enable trigger user;
 alter table public.payments enable trigger user;
 alter table public.installments enable trigger user;
 alter table public.payment_plans enable trigger user;
 alter table public.sales enable trigger user;
 alter table public.bonds enable trigger user;
 alter table public.buyers enable trigger user;
 alter table public.collectors enable trigger user;
 alter table public.campaigns enable trigger user;
 commit;
$q$,pg_temp.rv('auth'),pg_temp.rv('profile'),pg_temp.rv('plan'),pg_temp.rv('campaign'),pg_temp.rv('buyer'),pg_temp.rv('collector'),pg_temp.rv('admin_profile'),pg_temp.rv('admin_auth')));
select extensions.dblink_disconnect(c) from unnest(array['c217_setup','c217_a','c217_b','c217_c'])c;
select * from finish();
rollback;
