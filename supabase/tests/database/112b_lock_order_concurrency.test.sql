begin;
select plan(15);
-- SAN-221: one lock order for bonds and installments (bond -> installments), and the S1-7 races the review of #233
-- asked for. Rows are committed through dblink, so the file cleans everything of its campaign before and after.
reset role;
create extension if not exists dblink with schema extensions;
create temp table r221(k text primary key,v text not null);
insert into r221 values
 ('auth','a2219999-0000-0000-0000-000000000001'),('profile','b2219999-0000-0000-0000-000000000001'),
 ('campaign','c2219999-0000-0000-0000-000000000001'),('collector','d2219999-0000-0000-0000-000000000001'),
 ('buyer','e2219999-0000-0000-0000-000000000001'),('t1','f2219999-0000-0000-0000-000000000001'),('t2','f2219999-0000-0000-0000-000000000002'),
 ('p1','12219999-0000-0000-0000-000000000001'),
 ('m1','42219999-0000-0000-0000-000000000001'),('m2','42219999-0000-0000-0000-000000000002'),('m3','42219999-0000-0000-0000-000000000003'),('m4','42219999-0000-0000-0000-000000000004');
insert into r221 select 'b'||n,'b3219999-0000-0000-0000-00000000000'||n from generate_series(1,4)n;
insert into r221 select 's'||n,'53219999-0000-0000-0000-00000000000'||n from generate_series(1,4)n;
insert into r221 select 'pp'||n,'63219999-0000-0000-0000-00000000000'||n from generate_series(1,4)n;
insert into r221 select 'i'||n,'73219999-0000-0000-0000-00000000000'||n from generate_series(1,4)n;
create function pg_temp.rv(k text) returns text language sql stable as $$select v from r221 where r221.k=$1$$;
select extensions.dblink_connect(c,format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database())) from unnest(array['c221_setup','c221_a','c221_c','c221_d'])c;
create function pg_temp.rx(c text,q text) returns void language plpgsql as $$begin perform extensions.dblink_exec(c,q);end$$;
create function pg_temp.rf(c text,q text) returns text language sql as $$select v from extensions.dblink(c,q) as t(v text)$$;
create function pg_temp.rwait(pid int) returns boolean language plpgsql as $$begin for i in 1..250 loop if exists(select 1 from pg_stat_activity where pg_stat_activity.pid=$1 and wait_event_type='Lock') then return true;end if;perform pg_sleep(0.02);end loop;return false;end$$;
create function pg_temp.rr(c text) returns text language plpgsql as $$declare v text;e text;begin select t.v into v from extensions.dblink_get_result(c,false)as t(v text);e:=extensions.dblink_error_message(c);perform * from extensions.dblink_get_result(c,false)as t(v text);return case when e='OK' then coalesce(v,'ok') else split_part(e,E'\n',1)end;end$$;
-- Removes every row of the campaign, its people and their audit, with triggers off (FKs included).
create function pg_temp.cleanup() returns void language plpgsql as $$
begin
 perform pg_temp.rx('c221_setup',format($q$
  begin;
  set local session_replication_role = replica;
  do $d$ declare t text; begin
    for t in select c.table_name from information_schema.columns c join information_schema.tables tb
      on tb.table_schema=c.table_schema and tb.table_name=c.table_name and tb.table_type='BASE TABLE'
      where c.table_schema='public' and c.column_name='campaign_id' loop
      execute format('delete from public.%%I where campaign_id=%%L',t,%1$L);
    end loop;
  end $d$;
  delete from public.payment_installments where installment_id::text like '73219999-%%';
  delete from public.movement_allocations where movement_id::text like '42219999-%%';
  delete from public.received_movements where id::text like '42219999-%%';
  delete from public.installments where id::text like '73219999-%%';
  delete from public.payment_plans where id::text like '63219999-%%';
  delete from public.bond_numbers where bond_id::text like 'b3219999-%%';
  delete from public.campaigns where id=%1$L;
  delete from public.collectors where id=%2$L;
  delete from public.buyers where id=%3$L;
  delete from public.audit_log where actor_user_id=%4$L or request_id like 'race221-%%';
  delete from public.user_roles where user_id=%4$L;
  delete from public.profiles where id=%4$L;
  delete from auth.users where id=%5$L;
  commit;
 $q$,pg_temp.rv('campaign'),pg_temp.rv('collector'),pg_temp.rv('buyer'),pg_temp.rv('profile'),pg_temp.rv('auth')));
end $$;
select pg_temp.cleanup();
select pg_temp.rx('c221_setup',format($q$
 insert into auth.users(id,email) values(%1$L,'race221@example.com');
 insert into public.profiles(id,auth_user_id,full_name,email,status) values(%2$L,%1$L,'Race221','race221@example.com','active');
 insert into public.user_roles(user_id,role_id) select %2$L,id from public.roles where name='admin';
 insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values(%3$L,'Race221',100,1,100,'base_number',current_date-100,current_date+365);
 update public.campaigns set status='active' where id=%3$L;
 insert into public.collectors(id,display_name) values(%4$L,'Race221');
 insert into public.buyers(id,type,first_name) values(%5$L,'individual','Race221');
 insert into public.settlements(id,campaign_id,collector_id,settlement_number,created_by) values(%6$L,%3$L,%4$L,1,%2$L),(%7$L,%3$L,%4$L,2,%2$L);
$q$,pg_temp.rv('auth'),pg_temp.rv('profile'),pg_temp.rv('campaign'),pg_temp.rv('collector'),pg_temp.rv('buyer'),pg_temp.rv('t1'),pg_temp.rv('t2')));
select pg_temp.rx('c221_setup',format($q$
 insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(%1$L,%5$L,'simple','printed',1,100);
 insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(%5$L,%1$L,%9$s,'base');
 update public.bonds set commercial_status='delivered_to_collector',current_collector_id=%6$L where id=%1$L;
 update public.bonds set commercial_status='sold',current_buyer_id=%7$L where id=%1$L;
 insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by) values(%2$L,%5$L,%1$L,%7$L,%6$L,'installments',100,'2026-01-01',%8$L);
 insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%3$L,%2$L,1,100);
 insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(%4$L,%3$L,1,'2026-02-01',100);
$q$,pg_temp.rv('b'||n),pg_temp.rv('s'||n),pg_temp.rv('pp'||n),pg_temp.rv('i'||n),pg_temp.rv('campaign'),pg_temp.rv('collector'),pg_temp.rv('buyer'),pg_temp.rv('profile'),n)) from generate_series(1,4)n;
-- P1: legacy payment of 50 pending in T1 on I1; M1: a transfer of 50 proposed to the same installment.
-- M2: confirmed on S2 (P2, unattached). M3: confirmed on S3 (P3, unattached) and proposed again on S4.
select pg_temp.rx('c221_setup',format($q$
 insert into public.payments(id,campaign_id,sale_id,collector_id,buyer_id,settlement_id,amount,payment_method,payment_date,status,created_by)
 values(%1$L,%2$L,%3$L,%4$L,%5$L,%6$L,50,'cash',current_date-1,'pending_in_settlement',%7$L);
 insert into public.payment_installments(payment_id,installment_id,amount_applied) values(%1$L,%8$L,50);
 insert into public.received_movements(id,source,source_ref,method,gross_amount,paid_at,paid_at_precision) values
  (%9$L,'manual','race221-m1','transfer',50,now()-interval '1 day','instant'),
  (%10$L,'manual','race221-m2','transfer',100,now()-interval '1 day','instant'),
  (%11$L,'manual','race221-m3','transfer',200,now()-interval '1 day','instant'),
  (%19$L,'manual','race221-m4','transfer',30,now()-interval '1 day','instant');
 insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values
  (%9$L,'installment',%3$L,%8$L,%12$L,20,'proposed','manual'),
  (%10$L,'installment',%13$L,%14$L,%15$L,100,'proposed','manual'),
  (%11$L,'installment',%16$L,%17$L,%18$L,100,'proposed','manual'),
  (%19$L,'installment',%3$L,%8$L,%12$L,30,'proposed','manual');
$q$,pg_temp.rv('p1'),pg_temp.rv('campaign'),pg_temp.rv('s1'),pg_temp.rv('collector'),pg_temp.rv('buyer'),pg_temp.rv('t1'),pg_temp.rv('profile'),pg_temp.rv('i1'),
  pg_temp.rv('m1'),pg_temp.rv('m2'),pg_temp.rv('m3'),pg_temp.rv('pp1'),pg_temp.rv('s2'),pg_temp.rv('i2'),pg_temp.rv('pp2'),pg_temp.rv('s3'),pg_temp.rv('i3'),pg_temp.rv('pp3'),pg_temp.rv('m4')));
select pg_temp.rx(c,format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('auth'),'role','authenticated')::text)) from unnest(array['c221_a','c221_setup'])c;
select pg_temp.rf('c221_setup',format($q$select public.movement_confirm(%L,'race221-confirm-m2')::text$q$,pg_temp.rv('m2')));
select pg_temp.rf('c221_setup',format($q$select public.movement_confirm(%L,'race221-confirm-m3')::text$q$,pg_temp.rv('m3')));
select pg_temp.rf('c221_setup',format($q$select public.movement_confirm(%L,'race221-confirm-m4')::text$q$,pg_temp.rv('m4')));
select pg_temp.rx('c221_setup','reset role');
select pg_temp.rx('c221_setup',format($q$insert into public.movement_allocations(movement_id,kind,sale_id,installment_id,payment_plan_id,amount,status,method) values(%L,'installment',%L,%L,%L,100,'proposed','manual')$q$,
  pg_temp.rv('m3'),pg_temp.rv('s4'),pg_temp.rv('i4'),pg_temp.rv('pp4')));
insert into r221 values('pid_a',pg_temp.rf('c221_a','select pg_backend_pid()::text'));
insert into r221 select 'p2',id::text from extensions.dblink('c221_setup',format($q$select id from public.payments where received_movement_id=%L$q$,pg_temp.rv('m2'))) as t(id uuid);
insert into r221 select 'p3',id::text from extensions.dblink('c221_setup',format($q$select id from public.payments where received_movement_id=%L$q$,pg_temp.rv('m3'))) as t(id uuid);
-- An installment is free when another session can lock it without waiting.
create function pg_temp.free(inst text) returns boolean language sql as $$
  select (select n from extensions.dblink('c221_d',format($q$select count(*)::int from (select 1 from public.installments where id=%L for update skip locked) x$q$,pg_temp.rv(inst))) as t(n int))=1 $$;

create function pg_temp.run() returns setof text language plpgsql as $$
declare s text;
begin
 -- 1. Close vs confirm: while a confirmation holds the bond, the close waits on it before touching the installment.
 perform pg_temp.rx('c221_c','begin');
 perform pg_temp.rf('c221_c',format($q$select '1' from public.bonds where id=%L for update$q$,pg_temp.rv('b1')));
 perform extensions.dblink_send_query('c221_a',format($q$select public.settlement_close(%L,'race221-close')::text$q$,pg_temp.rv('t1')));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_a')::int),'close: waits on the bond a confirmation holds');
 return next ok(pg_temp.free('i1'),'close: it has not locked the installment yet (bond -> installments)');
 perform pg_temp.rx('c221_c','rollback');
 s:=pg_temp.rr('c221_a');
 return next ok(s not like '%deadlock%' and s not like 'ERROR%' and pg_temp.rf('c221_setup',format('select status from public.settlements where id=%L',pg_temp.rv('t1')))='closed','close: completes once the bond is free');
 -- 2. Correction vs confirm: the same order for an annulment.
 perform pg_temp.rx('c221_c','begin');
 perform pg_temp.rf('c221_c',format($q$select '1' from public.bonds where id=%L for update$q$,pg_temp.rv('b1')));
 perform extensions.dblink_send_query('c221_a',format($q$select public.payment_annul(%L,'Race','race221-annul')::text$q$,pg_temp.rv('p1')));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_a')::int),'correction: waits on the bond a confirmation holds');
 return next ok(pg_temp.free('i1'),'correction: it has not locked the installment yet');
 perform pg_temp.rx('c221_c','rollback');
 s:=pg_temp.rr('c221_a');
 return next is(pg_temp.rf('c221_setup',format('select status from public.payments where id=%L',pg_temp.rv('p1'))),'annulled','correction: completes once the bond is free');
 -- 3. Attach vs annul on the same payment: the annulment waits for the attach and then asks to detach first.
 perform pg_temp.rx('c221_c',format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('auth'),'role','authenticated')::text));
 perform pg_temp.rx('c221_c','begin');
 perform pg_temp.rf('c221_c',format($q$select public.settlement_attach_confirmed_payments(%L,array[%L]::uuid[],'race221-attach-p2')::text$q$,pg_temp.rv('t2'),pg_temp.rv('p2')));
 perform extensions.dblink_send_query('c221_a',format($q$select public.payment_annul(%L,'Race','race221-annul-p2')::text$q$,pg_temp.rv('p2')));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_a')::int),'attach vs annul: the annulment waits for the attach');
 perform pg_temp.rx('c221_c','commit');
 s:=pg_temp.rr('c221_a');
 return next ok(s like '%detach the payment from the open settlement%','attach vs annul: then it asks to detach first, no deadlock');
 return next is(pg_temp.rf('c221_setup',format('select status||%L||coalesce(settlement_id::text,%L) from public.payments where id=%L','/','-',pg_temp.rv('p2'))),'confirmed/'||pg_temp.rv('t2'),'attach vs annul: the payment stays confirmed in the settlement');
 -- 4. Attach vs confirm on the same movement: attaching a transfer payment locks only that payment (the movement
 -- is locked for cash), so the next batch of the movement confirms meanwhile, without waiting or deadlocking.
 perform pg_temp.rx('c221_c','begin');
 perform pg_temp.rf('c221_c',format($q$select public.settlement_attach_confirmed_payments(%L,array[%L]::uuid[],'race221-attach-p3')::text$q$,pg_temp.rv('t2'),pg_temp.rv('p3')));
 perform extensions.dblink_send_query('c221_a',format($q$select public.movement_confirm(%L,'race221-confirm-m3b')::text$q$,pg_temp.rv('m3')));
 s:=pg_temp.rr('c221_a');
 return next ok(s not like 'ERROR%' and s not like '%deadlock%','attach vs confirm: the next batch confirms while the attach is open');
 perform pg_temp.rx('c221_c','commit');
 return next is(pg_temp.rf('c221_setup',format('select settlement_id::text from public.payments where id=%L',pg_temp.rv('p3'))),pg_temp.rv('t2'),'attach vs confirm: and the attach commits too');
 return next is(pg_temp.rf('c221_setup',format('select count(*)::text from public.payments where received_movement_id=%L and status=%L',pg_temp.rv('m3'),'confirmed')),'2','attach vs confirm: the movement has both payments');
 -- 5. Revert vs confirm (review of #247): movement_revert locks its payments' installments before the correction,
 -- so it must take the bond first too. M4 has a confirmed payment of 30 on I1, outside any settlement.
 perform pg_temp.rx('c221_c','reset role');
 perform pg_temp.rx('c221_c','begin');
 perform pg_temp.rf('c221_c',format($q$select '1' from public.bonds where id=%L for update$q$,pg_temp.rv('b1')));
 perform extensions.dblink_send_query('c221_a',format($q$select public.movement_revert(%L,'Race','race221-revert')::text$q$,pg_temp.rv('m4')));
 return next ok(pg_temp.rwait(pg_temp.rv('pid_a')::int),'revert: waits on the bond a confirmation holds');
 return next ok(pg_temp.free('i1'),'revert: it has not locked the installment yet');
 perform pg_temp.rx('c221_c','rollback');
 s:=pg_temp.rr('c221_a');
 return next is(pg_temp.rf('c221_setup',format('select status from public.received_movements where id=%L',pg_temp.rv('m4'))),'reverted','revert: completes once the bond is free');
end$$;
select * from pg_temp.run();

select pg_temp.cleanup();
select extensions.dblink_disconnect(c) from unnest(array['c221_setup','c221_a','c221_c','c221_d'])c;
select * from finish();
rollback;
