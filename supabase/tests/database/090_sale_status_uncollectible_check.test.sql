-- SAN-195: `corrected` is no longer a sale status, and the uncollectible mark only exists on
-- active sales. A correction keeps the sale active and keeps the mark.
begin;
select plan(12);

insert into auth.users (id, email) values ('a6950000-0000-0000-0000-000000000001', 'san195@example.com');
insert into public.profiles (id, auth_user_id, full_name, email, status)
values ('b6950000-0000-0000-0000-000000000001', 'a6950000-0000-0000-0000-000000000001', 'SAN-195 admin',
  'san195@example.com', 'active');
insert into public.user_roles (user_id, role_id)
select 'b6950000-0000-0000-0000-000000000001', id from public.roles where name = 'admin';
create function pg_temp.act_as() returns void language sql as $$
  select set_config('request.jwt.claims',
    '{"sub":"a6950000-0000-0000-0000-000000000001","role":"authenticated"}', true)
$$;
grant execute on function pg_temp.act_as() to authenticated;
create temporary table ids (k text primary key, id uuid not null);
grant select, insert on ids to authenticated;
create function pg_temp.id(k text) returns uuid language sql stable as $$ select id from ids where ids.k = $1 $$;
grant execute on function pg_temp.id(text) to authenticated;

with c as (
  insert into public.campaigns (name, simple_bond_value, installment_count, installment_value, barcode_mode)
  values ('SAN-195', 60000, 10, 6000, 'base_number') returning id
) insert into ids select 'campaign', id from c;
update public.campaigns set status = 'active', starts_at = current_date - 1, ends_at = current_date + 365
where id = pg_temp.id('campaign');
with c as (insert into public.collectors (display_name) values ('Old collector') returning id)
insert into ids select 'old', id from c;
with c as (insert into public.collectors (display_name) values ('New collector') returning id)
insert into ids select 'new', id from c;
with b as (insert into public.buyers (type, first_name, last_name) values ('individual', 'Old', 'Buyer') returning id)
insert into ids select 'buyer', id from b;
with b as (insert into public.buyers (type, first_name, last_name) values ('individual', 'New', 'Buyer') returning id)
insert into ids select 'buyer2', id from b;
with b as (
  insert into public.bonds (campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
  select pg_temp.id('campaign'), 'simple', 'printed', 1, 60000, 'available' from generate_series(1, 3)
  returning id
) insert into ids select 'b' || row_number() over (order by id), id from b;

set local role authenticated;
select pg_temp.act_as();
select public.bond_deliver(pg_temp.id('campaign'), pg_temp.id('old'),
  array[pg_temp.id('b1'), pg_temp.id('b2'), pg_temp.id('b3')]);
with s as (select public.sale_register(pg_temp.id('campaign'), pg_temp.id('b1'), pg_temp.id('buyer'), 'full_payment') id)
insert into ids select 'marked', id from s;
with s as (select public.sale_register(pg_temp.id('campaign'), pg_temp.id('b2'), pg_temp.id('buyer'), 'full_payment') id)
insert into ids select 'plain', id from s;

-- `corrected` is gone from the status CHECK.
reset role;
select throws_ok($$update public.sales set status = 'corrected' where id = pg_temp.id('plain')$$,
  '23514', null, 'corrected is not a sale status');
select is((select pg_get_constraintdef(oid) like '%corrected%' from pg_constraint
  where conrelid = 'public.sales'::regclass and conname = 'sales_status_check'), false,
  'the status CHECK no longer lists corrected');

-- An active sale can be marked and reverted.
set local role authenticated;
select pg_temp.act_as();
select lives_ok($$select public.sale_mark_uncollectible(pg_temp.id('marked'), 'Buyer moved away')$$,
  'an active sale can be marked uncollectible');
select isnt((select uncollectible_at from public.sales where id = pg_temp.id('marked')), null, 'the mark is set');

-- A correction keeps the sale active and keeps the mark.
select lives_ok($$select public.sale_correct_buyer(pg_temp.id('marked'), pg_temp.id('buyer2'), 'wrong buyer')$$,
  'a buyer correction of a marked sale works');
select lives_ok($$select public.sale_correct_collector(pg_temp.id('marked'), pg_temp.id('new'), 'wrong collector')$$,
  'a collector correction of a marked sale works');
select is((select row(status, uncollectible_at is not null, uncollectible_reason)::text from public.sales
  where id = pg_temp.id('marked')), '(active,t,"Buyer moved away")', 'the sale stays active and keeps its mark');

reset role;
-- A marked sale cannot become annulled, even by a privileged write.
select throws_ok($$update public.sales set status = 'annulled' where id = pg_temp.id('marked')$$,
  '23514', null, 'a marked sale cannot be annulled without clearing the mark');
-- A non-active sale cannot be marked, even by a privileged write that skips the guard trigger.
select lives_ok($$update public.sales set status = 'annulled' where id = pg_temp.id('plain')$$,
  'an unmarked sale can still move to annulled (reserved status)');
alter table public.sales disable trigger sales_guard_update;
select throws_ok(
  $$update public.sales set uncollectible_at = now(), uncollectible_by = 'b6950000-0000-0000-0000-000000000001',
    uncollectible_reason = 'x' where id = pg_temp.id('plain')$$,
  '23514', null, 'the CHECK rejects marking a non-active sale');
alter table public.sales enable trigger sales_guard_update;

-- The mark of an active sale can still be reverted.
set local role authenticated;
select pg_temp.act_as();
select lives_ok($$select public.sale_revert_uncollectible(pg_temp.id('marked'), 'Paid after all')$$,
  'an active marked sale can be reverted');
select is((select uncollectible_at from public.sales where id = pg_temp.id('marked')), null, 'the mark is cleared');

select * from finish();
rollback;
