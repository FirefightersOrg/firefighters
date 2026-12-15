-- SAN-183: a draw's payment cutoff is at most the end of its draw day in Buenos Aires, on create and on edit.
begin;
set local time zone 'UTC';
select plan(8);
insert into auth.users(id,email) values('a1830000-0000-0000-0000-000000000001','san183-1@example.com');
insert into public.profiles(id,auth_user_id,full_name,email,status)
values('b1830000-0000-0000-0000-000000000001','a1830000-0000-0000-0000-000000000001','SAN183 1','san183-1@example.com','active');
insert into public.user_roles(user_id,role_id) select 'b1830000-0000-0000-0000-000000000001',id from public.roles where name='admin';
select set_config('request.jwt.claims','{"sub":"a1830000-0000-0000-0000-000000000001","role":"authenticated"}',true);
create temp table ids(k text primary key,id uuid not null default gen_random_uuid());
insert into ids(k) select unnest(array['c','old']);
create function pg_temp.id(text) returns uuid language sql stable as $$select id from ids where k=$1$$;
grant select,insert on ids to authenticated;
grant execute on function pg_temp.id(text) to authenticated;
insert into public.campaigns(id,name,simple_bond_value,installment_count,installment_value,barcode_mode)
values(pg_temp.id('c'),'SAN183',100,1,100,'base_number');
-- A draw created before the rule, with its cutoff a month after the draw (the case in the ticket): it keeps existing.
insert into public.draws(id,campaign_id,draw_type,name,draw_date,payment_cutoff_at,created_by)
values(pg_temp.id('old'),pg_temp.id('c'),'final','Extraordinario',date '2026-11-30',timestamptz '2026-12-30 23:58-03',
  'b1830000-0000-0000-0000-000000000001');

set local role authenticated;
-- The session runs in UTC on purpose: 02:59 UTC of 11/12 is still 10/12 in Buenos Aires.
select lives_ok($$select public.draw_create(pg_temp.id('c'),'final','Last minute',date '2026-12-10',
  timestamptz '2026-12-10 23:59:59-03',null,'{}','183-last-minute')$$,'a cutoff at the last second of the draw day is accepted');
select lives_ok($$select public.draw_create(pg_temp.id('c'),'final','UTC edge',date '2026-12-10',
  timestamptz '2026-12-11 02:59:59+00',null,'{}','183-utc-edge')$$,'the day is read in Buenos Aires, not in the session time zone');
select lives_ok($$select public.draw_create(pg_temp.id('c'),'final','Before',date '2026-12-10',
  timestamptz '2026-12-01 00:00-03',null,'{}','183-before')$$,'a cutoff days before the draw is accepted');
select throws_ok($$select public.draw_create(pg_temp.id('c'),'final','Next day',date '2026-12-10',
  timestamptz '2026-12-11 00:00-03',null,'{}','183-next-day')$$,'22023','payment cutoff is after the draw date',
  'midnight after the draw day is refused');
select throws_ok($$select public.draw_create(pg_temp.id('c'),'final','Month after',date '2026-11-30',
  timestamptz '2026-12-30 23:58-03',null,'{}','183-month-after')$$,'22023','payment cutoff is after the draw date',
  'the ticket''s case is refused on create');
select throws_ok($$select public.draw_update(pg_temp.id('old'),'Extraordinario',date '2026-11-30',
  timestamptz '2026-12-30 23:58-03',null,'{}','183-edit-keep')$$,'22023','payment cutoff is after the draw date',
  'editing an existing draw requires a valid cutoff');
select lives_ok($$select public.draw_update(pg_temp.id('old'),'Extraordinario',date '2026-11-30',
  timestamptz '2026-11-29 23:59-03',null,'{}','183-edit-fix')$$,'and accepts the corrected one');
reset role;
select is((select count(*)::int from public.audit_log where request_id in ('183-next-day','183-month-after','183-edit-keep')),0,
  'refused writes leave no audit');

select * from finish();
rollback;
