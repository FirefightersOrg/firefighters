begin;
select plan(12);
-- SAN-226: sale_correct_buyer / sale_correct_collector (sale_apply_correction) and sale_mark/revert_uncollectible lock
-- the sale's bond before the sale, the order of movement_confirm (bond -> sale -> installments). Rows are committed
-- through dblink, so the file cleans everything of its campaign before and after.
reset role;
create extension if not exists dblink with schema extensions;
create temp table r226(k text primary key,v text not null);
insert into r226 values
 ('auth','a2269999-0000-0000-0000-000000000001'),('profile','b2269999-0000-0000-0000-000000000001'),
 ('campaign','c2269999-0000-0000-0000-000000000001'),('col1','d2269999-0000-0000-0000-000000000001'),('col2','d2269999-0000-0000-0000-000000000002'),
 ('buyer1','e2269999-0000-0000-0000-000000000001'),('buyer2','e2269999-0000-0000-0000-000000000002');
insert into r226 select 'b'||n,'b4269999-0000-0000-0000-00000000000'||n from generate_series(1,3)n;
insert into r226 select 's'||n,'54269999-0000-0000-0000-00000000000'||n from generate_series(1,3)n;
insert into r226 select 'pp'||n,'64269999-0000-0000-0000-00000000000'||n from generate_series(1,3)n;
insert into r226 select 'i'||n,'74269999-0000-0000-0000-00000000000'||n from generate_series(1,3)n;
create function pg_temp.rv(k text) returns text language sql stable as $$select v from r226 where r226.k=$1$$;
select extensions.dblink_connect(c,format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database())) from unnest(array['c226_setup','c226_a','c226_c','c226_d'])c;
create function pg_temp.rx(c text,q text) returns void language plpgsql as $$begin perform extensions.dblink_exec(c,q);end$$;
create function pg_temp.rf(c text,q text) returns text language sql as $$select v from extensions.dblink(c,q) as t(v text)$$;
create function pg_temp.rwait(pid int) returns boolean language plpgsql as $$begin for i in 1..250 loop if exists(select 1 from pg_stat_activity where pg_stat_activity.pid=$1 and wait_event_type='Lock') then return true;end if;perform pg_sleep(0.02);end loop;return false;end$$;
create function pg_temp.rr(c text) returns text language plpgsql as $$declare v text;e text;begin select t.v into v from extensions.dblink_get_result(c,false)as t(v text);e:=extensions.dblink_error_message(c);perform * from extensions.dblink_get_result(c,false)as t(v text);return case when e='OK' then coalesce(v,'ok') else split_part(e,E'\n',1)end;end$$;
create function pg_temp.cleanup() returns void language plpgsql as $$
begin
 perform pg_temp.rx('c226_setup',format($q$
  begin;
  set local session_replication_role = replica;
  do $d$ declare t text; begin
    for t in select c.table_name from information_schema.columns c join information_schema.tables tb
      on tb.table_schema=c.table_schema and tb.table_name=c.table_name and tb.table_type='BASE TABLE'
      where c.table_schema='public' and c.column_name='campaign_id' loop
      execute format('delete from public.%%I where campaign_id=%%L',t,%1$L);
    end loop;
  end $d$;
  delete from public.bond_assignments where bond_id::text like 'b4269999-%%';
  delete from public.installments where id::text like '74269999-%%';
  delete from public.payment_plans where id::text like '64269999-%%';
  delete from public.bond_numbers where bond_id::text like 'b4269999-%%';
  delete from public.campaigns where id=%1$L;
  delete from public.collectors where id in (%2$L,%3$L);
  delete from public.buyers where id in (%4$L,%5$L);
  delete from public.audit_log where actor_user_id=%6$L or request_id like 'race226-%%';
  delete from public.user_roles where user_id=%6$L;
  delete from public.profiles where id=%6$L;
  delete from auth.users where id=%7$L;
  commit;
 $q$,pg_temp.rv('campaign'),pg_temp.rv('col1'),pg_temp.rv('col2'),pg_temp.rv('buyer1'),pg_temp.rv('buyer2'),pg_temp.rv('profile'),pg_temp.rv('auth')));
end $$;
select pg_temp.cleanup();
select pg_temp.rx('c226_setup',format($q$
 insert into auth.users(id,email) values(%1$L,'race226@example.com');
 insert into public.profiles(id,auth_user_id,full_name,email,status) values(%2$L,%1$L,'Race226','race226@example.com','active');
 insert into public.user_roles(user_id,role_id) select %2$L,id from public.roles where name='admin';
 insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode,starts_at,ends_at) values(%3$L,'Race226',100,1,100,'base_number',current_date-100,current_date+365);
 update public.campaigns set status='active' where id=%3$L;
 insert into public.collectors(id,display_name) values(%4$L,'Race226 A'),(%5$L,'Race226 B');
 insert into public.buyers(id,type,first_name) values(%6$L,'individual','Race226 A'),(%7$L,'individual','Race226 B');
$q$,pg_temp.rv('auth'),pg_temp.rv('profile'),pg_temp.rv('campaign'),pg_temp.rv('col1'),pg_temp.rv('col2'),pg_temp.rv('buyer1'),pg_temp.rv('buyer2')));
select pg_temp.rx('c226_setup',format($q$
 insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value) values(%1$L,%5$L,'simple','printed',1,100);
 insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind) values(%5$L,%1$L,%9$s,'base');
 update public.bonds set commercial_status='delivered_to_collector',current_collector_id=%6$L where id=%1$L;
 update public.bonds set commercial_status='sold',current_buyer_id=%7$L where id=%1$L;
 insert into public.sales(id,campaign_id,bond_id,buyer_id,collector_id,payment_mode,total_amount,sold_at,created_by) values(%2$L,%5$L,%1$L,%7$L,%6$L,'installments',100,'2026-01-01',%8$L);
 insert into public.payment_plans(id,sale_id,installment_count,total_amount) values(%3$L,%2$L,1,100);
 insert into public.installments(id,payment_plan_id,installment_number,due_date,amount) values(%4$L,%3$L,1,'2026-02-01',100);
$q$,pg_temp.rv('b'||n),pg_temp.rv('s'||n),pg_temp.rv('pp'||n),pg_temp.rv('i'||n),pg_temp.rv('campaign'),pg_temp.rv('col1'),pg_temp.rv('buyer1'),pg_temp.rv('profile'),n)) from generate_series(1,3)n;
select pg_temp.rx('c226_a',format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('auth'),'role','authenticated')::text));
insert into r226 values('pid_a',pg_temp.rf('c226_a','select pg_backend_pid()::text'));
-- A sale is free when another session can lock it without waiting.
create function pg_temp.free(s text) returns boolean language sql as $$
  select (select n from extensions.dblink('c226_d',format($q$select count(*)::int from (select 1 from public.sales where id=%L for update skip locked) x$q$,pg_temp.rv(s))) as t(n int))=1 $$;
-- While a confirmation holds the bond, `call` waits on it without having locked the sale, then completes.
create function pg_temp.race(name text,b text,s text,call text,done text) returns setof text language plpgsql as $$
declare r text;
begin
 perform pg_temp.rx('c226_c','begin');
 perform pg_temp.rf('c226_c',format($q$select '1' from public.bonds where id=%L for update$q$,pg_temp.rv(b)));
 perform extensions.dblink_send_query('c226_a',call);
 return next ok(pg_temp.rwait(pg_temp.rv('pid_a')::int),name||': waits on the bond a confirmation holds');
 return next ok(pg_temp.free(s),name||': it has not locked the sale yet (bond -> sale)');
 perform pg_temp.rx('c226_c','rollback');
 r:=pg_temp.rr('c226_a');
 return next ok(r not like 'ERROR%' and r not like '%deadlock%' and pg_temp.rf('c226_setup',done)='true',name||': completes once the bond is free'||case when r like 'ERROR%' then ' ('||r||')' else '' end);
end$$;
select * from pg_temp.race('correct buyer','b1','s1',
  format($q$select public.sale_correct_buyer(%L,%L,'Race','race226-buyer')::text$q$,pg_temp.rv('s1'),pg_temp.rv('buyer2')),
  format($q$select (buyer_id=%L)::text from public.sales where id=%L$q$,pg_temp.rv('buyer2'),pg_temp.rv('s1')));
select * from pg_temp.race('correct collector','b2','s2',
  format($q$select public.sale_correct_collector(%L,%L,'Race','race226-collector')::text$q$,pg_temp.rv('s2'),pg_temp.rv('col2')),
  format($q$select (collector_id=%L)::text from public.sales where id=%L$q$,pg_temp.rv('col2'),pg_temp.rv('s2')));
select * from pg_temp.race('mark uncollectible','b3','s3',
  format($q$select public.sale_mark_uncollectible(%L,'Race','race226-mark')::text$q$,pg_temp.rv('s3')),
  format($q$select (uncollectible_at is not null)::text from public.sales where id=%L$q$,pg_temp.rv('s3')));
select * from pg_temp.race('revert uncollectible','b3','s3',
  format($q$select public.sale_revert_uncollectible(%L,'Race','race226-revert')::text$q$,pg_temp.rv('s3')),
  format($q$select (uncollectible_at is null)::text from public.sales where id=%L$q$,pg_temp.rv('s3')));

select pg_temp.cleanup();
select extensions.dblink_disconnect(c) from unnest(array['c226_setup','c226_a','c226_c','c226_d'])c;
select * from finish();
rollback;
