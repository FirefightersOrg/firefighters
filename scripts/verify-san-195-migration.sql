-- SAN-195 legacy-data check. Run by scripts/verify-san-195-migration.sh against a database reset
-- to the migration BEFORE 20270143000000. Everything is rolled back at the end.
-- The shell script splices the migration file in at the "-- MIGRATION" marker line and runs this
-- three times with -v scenario=ok|corrected|marked_non_active.
begin;

insert into auth.users (id, email) values ('a1950000-0000-0000-0000-000000000001', 'san195-legacy@example.com');
insert into public.profiles (id, auth_user_id, full_name, email, status)
values ('b1950000-0000-0000-0000-000000000001', 'a1950000-0000-0000-0000-000000000001', 'SAN-195 legacy',
  'san195-legacy@example.com', 'active');
insert into public.campaigns (id, name, simple_bond_value, installment_count, installment_value, barcode_mode)
values ('c1950000-0000-0000-0000-000000000001', 'SAN-195', 60000, 10, 6000, 'base_number');
insert into public.collectors (id, display_name) values ('d1950000-0000-0000-0000-000000000001', 'Cobrador 195');
insert into public.buyers (id, type, first_name, last_name)
values ('e1950000-0000-0000-0000-000000000001', 'individual', 'Legacy', 'Buyer');
insert into public.bonds (id, campaign_id, kind, origin, commercial_unit_count, total_value, commercial_status)
select ('f1950000-0000-0000-0000-00000000000' || n)::uuid, 'c1950000-0000-0000-0000-000000000001',
  'simple', 'printed', 1, 60000, 'available' from generate_series(1, 3) n;

-- s1: active with the mark, s2: active without it, s3: annulled.
insert into public.sales (id, campaign_id, bond_id, buyer_id, collector_id, payment_mode, total_amount, created_by)
select ('a2950000-0000-0000-0000-00000000000' || n)::uuid, 'c1950000-0000-0000-0000-000000000001',
  ('f1950000-0000-0000-0000-00000000000' || n)::uuid, 'e1950000-0000-0000-0000-000000000001',
  'd1950000-0000-0000-0000-000000000001', 'full_payment', 60000, 'b1950000-0000-0000-0000-000000000001'
from generate_series(1, 3) n;
update public.sales set uncollectible_at = now(), uncollectible_by = 'b1950000-0000-0000-0000-000000000001',
  uncollectible_reason = 'legacy mark' where id = 'a2950000-0000-0000-0000-000000000001';
update public.sales set status = 'annulled' where id = 'a2950000-0000-0000-0000-000000000003';

select :'scenario' = 'corrected' as is_corrected, :'scenario' = 'marked_non_active' as is_marked \gset
\if :is_corrected
  -- Legacy `corrected` row (the old CHECK and trigger allow it).
  update public.sales set status = 'corrected' where id = 'a2950000-0000-0000-0000-000000000002';
\endif
\if :is_marked
  -- A marked sale that later became non-active (the old schema allowed it).
  update public.sales set status = 'annulled' where id = 'a2950000-0000-0000-0000-000000000001';
\endif

create temp table before_sales as select id, status, uncollectible_at, uncollectible_reason from public.sales;

-- MIGRATION

do $$
declare
  r record;
begin
  if exists (select 1 from public.sales s join before_sales b using (id)
      where s.status is distinct from b.status or s.uncollectible_at is distinct from b.uncollectible_at
        or s.uncollectible_reason is distinct from b.uncollectible_reason) then
    raise exception 'FAIL: legacy rows changed';
  end if;
  raise notice 'ok  legacy rows untouched (active+mark, active, annulled)';

  begin
    update public.sales set status = 'corrected' where id = 'a2950000-0000-0000-0000-000000000002';
    raise exception 'FAIL: corrected is still accepted';
  exception when check_violation then raise notice 'ok  corrected is rejected';
  end;

  begin
    update public.sales set status = 'annulled' where id = 'a2950000-0000-0000-0000-000000000001';
    raise exception 'FAIL: annulling a marked sale is accepted';
  exception when check_violation then raise notice 'ok  a marked sale cannot be annulled';
  end;

  if (select count(*) from pg_constraint where conrelid = 'public.sales'::regclass
      and conname in ('sales_status_check', 'sales_uncollectible_active_check')) <> 2 then
    raise exception 'FAIL: CHECK constraints missing';
  end if;
  if pg_get_functiondef('public.sales_guard_update()'::regprocedure) like '%corrected%' then
    raise exception 'FAIL: trigger still mentions corrected';
  end if;
  raise notice 'ok  CHECKs present, trigger clean';
end;
$$;

rollback;
