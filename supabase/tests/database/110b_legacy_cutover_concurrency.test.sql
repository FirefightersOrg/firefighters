begin;
select plan(5);
-- SAN-218: settlement_add_payment share-locks the movement_settings row and movement_legacy_cutover locks it for
-- update, so a cutover never passes its reconciliation while a legacy payment is being added.
reset role;
create extension if not exists dblink with schema extensions;
create temp table r218(k text primary key,v text not null);
create function pg_temp.rv(k text) returns text language sql stable as $$select v from r218 where r218.k=$1$$;
insert into r218 select k,gen_random_uuid()::text from unnest(array['admin_auth','admin_profile'])k;
select extensions.dblink_connect(c,format('host=%s port=%s dbname=%s user=postgres password=postgres',coalesce(host(inet_server_addr()),'127.0.0.1'),coalesce(inet_server_port(),5432),current_database())) from unnest(array['c218_setup','c218_a','c218_b'])c;
create function pg_temp.rx(c text,q text) returns void language plpgsql as $$begin perform extensions.dblink_exec(c,q);end$$;
create function pg_temp.rf(c text,q text) returns text language sql as $$select v from extensions.dblink(c,q) as t(v text)$$;
create function pg_temp.rwait(pid int) returns boolean language plpgsql as $$begin for i in 1..250 loop if exists(select 1 from pg_stat_activity where pg_stat_activity.pid=$1 and wait_event_type='Lock') then return true;end if;perform pg_sleep(0.02);end loop;return false;end$$;
create function pg_temp.rr(c text) returns text language plpgsql as $$declare v text;e text;begin select t.v into v from extensions.dblink_get_result(c,false)as t(v text);e:=extensions.dblink_error_message(c);perform * from extensions.dblink_get_result(c,false)as t(v text);return case when e='OK' then coalesce(v,'ok') else split_part(e,E'\n',1)end;end$$;
select pg_temp.rx('c218_setup',format($q$
 insert into auth.users(id,email) values(%1$L,%1$L||'@race218.local');
 insert into public.profiles(id,auth_user_id,full_name,email,status) values(%2$L,%1$L,'Race admin',%1$L||'@race218.local','active');
 insert into public.user_roles(user_id,role_id) select %2$L,id from public.roles where name='admin';
$q$,pg_temp.rv('admin_auth'),pg_temp.rv('admin_profile')));
insert into r218 values('pid_b',pg_temp.rf('c218_b','select pg_backend_pid()::text'));
select pg_temp.rx('c218_b',format('set role authenticated; set request.jwt.claims=%L',jsonb_build_object('sub',pg_temp.rv('admin_auth'),'role','authenticated')::text));

create function pg_temp.run() returns setof text language plpgsql as $$
declare s text;
begin
 -- A holds the share lock exactly as settlement_add_payment takes it.
 perform pg_temp.rx('c218_a','begin');
 return next is(pg_temp.rf('c218_a','select legacy_payments_enabled::text from public.movement_settings for share'),'true','a legacy add holds the flag');
 perform extensions.dblink_send_query('c218_b',$q$select (public.movement_legacy_cutover(false,'Race','race218-cut')->>'legacy_payments_enabled')$q$);
 return next ok(pg_temp.rwait(pg_temp.rv('pid_b')::int),'the cutover waits for the legacy add to finish');
 perform pg_temp.rx('c218_a','commit');
 s:=pg_temp.rr('c218_b');
 return next ok(s in ('false') or s like '%do not reconcile%','after it, the cutover decides on committed data, without deadlock');
 -- back to the default for the other files
 if s = 'false' then
   return next is(pg_temp.rf('c218_b',$q$select (public.movement_legacy_cutover(true,'Race back','race218-back')->>'legacy_payments_enabled')$q$),'true','rollback restores the legacy path');
 else
   return next pass('nothing to roll back');
 end if;
 return next is(pg_temp.rf('c218_setup','select legacy_payments_enabled::text from public.movement_settings'),'true','the flag is on again');
end$$;
select * from pg_temp.run();

select pg_temp.rx('c218_setup',format($q$
 begin;
 alter table public.audit_log disable trigger user;
 alter table public.user_roles disable trigger user;
 alter table public.profiles disable trigger user;
 alter table public.movement_settings disable trigger user;
 delete from public.audit_log where request_id in ('race218-cut','race218-back');
 update public.movement_settings set legacy_cutover_at=null,legacy_cutover_by=null,updated_by=null where updated_by=%2$L or legacy_cutover_by=%2$L;
 delete from public.user_roles where user_id=%2$L;
 delete from public.profiles where id=%2$L;
 delete from auth.users where id=%1$L;
 alter table public.audit_log enable trigger user;
 alter table public.user_roles enable trigger user;
 alter table public.profiles enable trigger user;
 alter table public.movement_settings enable trigger user;
 commit;
$q$,pg_temp.rv('admin_auth'),pg_temp.rv('admin_profile')));
select extensions.dblink_disconnect(c) from unnest(array['c218_setup','c218_a','c218_b'])c;
select * from finish();
rollback;
