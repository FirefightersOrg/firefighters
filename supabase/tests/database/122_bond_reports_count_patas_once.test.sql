-- SAN-180: while a manual pata is active, the bond reports count its members only through the pata.
begin;
select plan(6);
insert into auth.users(id,email) values('a1800000-0000-0000-0000-000000000001','san180-1@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status)
values('b1800000-0000-0000-0000-000000000001','a1800000-0000-0000-0000-000000000001','SAN180 1','san180-1@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b1800000-0000-0000-0000-000000000001',id from public.roles where name='admin';
select set_config('request.jwt.claims','{"sub":"a1800000-0000-0000-0000-000000000001","role":"authenticated"}',true);
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','m1','m2','m3','free']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant select,insert on ids to authenticated;
grant execute on function pg_temp.id(text) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN180',100,1,100,'base_number');
-- Three simple bonds to group (1111, 2222, 3333) and one that stays alone (4444).
insert into public.bonds(id,campaign_id,kind,origin,commercial_unit_count,total_value,commercial_status)
select pg_temp.id(k),pg_temp.id('c'),'simple','printed',1,100,'available' from unnest(array['m1','m2','m3','free'])k;
insert into public.bond_numbers(campaign_id,bond_id,number_value,number_kind)
select pg_temp.id('c'),pg_temp.id(k),n,'base' from (values('m1',1111),('m2',2222),('m3',3333),('free',4444))v(k,n);

set local role authenticated;
insert into ids(k,id) values('pata',public.bond_group_into_pata(pg_temp.id('c'),
  array[pg_temp.id('m1'),pg_temp.id('m2'),pg_temp.id('m3')],null,null,'180-group'));
select results_eq($$select commercial_status,bond_count::int,total_value from public.report_bonds_by_status(pg_temp.id('c'))$$,
  $$values ('available'::text,2,'400.00'::text)$$,
  'the pata counts once with the value of its three bonds, and its members are left out');
select results_eq($$select bond_count::int,total_value from public.report_bonds_by_status(pg_temp.id('c'),null,'pata')$$,
  $$values (1,'300.00'::text)$$,'by kind: one pata of 300');
select results_eq($$select bond_count::int,total_value from public.report_bonds_by_status(pg_temp.id('c'),null,'simple')$$,
  $$values (1,'100.00'::text)$$,'by kind: only the simple bond that is not grouped');
select results_eq($$select bond_count::int,total_value from public.report_bonds_by_collector(pg_temp.id('c'))$$,
  $$values (2::int,'400.00'::text)$$,'the collector report counts the same way');

select public.bond_ungroup_pata(pg_temp.id('pata'),'Agrupado por error','180-ungroup');
select results_eq($$select commercial_status,bond_count::int,total_value from public.report_bonds_by_status(pg_temp.id('c'))
  order by commercial_status$$,
  $$values ('annulled'::text,1,'300.00'::text),('available'::text,4,'400.00'::text)$$,
  'once ungrouped, each bond counts on its own again');
select results_eq($$select bond_count::int from public.report_bonds_by_collector(pg_temp.id('c'))$$,
  $$values (5::int)$$,'and in the collector report too');
reset role;

select * from finish();
rollback;
