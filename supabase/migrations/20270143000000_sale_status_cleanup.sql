-- SAN-195: remove the phantom sale status `corrected` and tie the uncollectible mark to active sales.
-- Nothing writes `corrected`: buyer and collector corrections edit the sale in place and leave it
-- `active` (the audited memo/audit rows carry the change). `annulled` stays, reserved for a future
-- audited annulment (no flow writes it yet). That future annulment must clear the uncollectible mark
-- in the same audited operation, leaving the previous mark in the audit `old_value`.
-- Order: pre-check -> drop old CHECK -> (nothing to backfill: the pre-check guarantees it) -> new CHECKs.

do $$
declare
  v_corrected int;
  v_marked int;
begin
  select count(*) into v_corrected from public.sales where status = 'corrected';
  if v_corrected > 0 then
    raise exception 'SAN-195: % sale(s) have status ''corrected'', a status nothing writes; review them before migrating', v_corrected
      using errcode = 'check_violation';
  end if;
  select count(*) into v_marked from public.sales where uncollectible_at is not null and status <> 'active';
  if v_marked > 0 then
    raise exception 'SAN-195: % non-active sale(s) carry an uncollectible mark; revert or clear the mark before migrating', v_marked
      using errcode = 'check_violation';
  end if;
end $$;

alter table public.sales drop constraint sales_status_check;
alter table public.sales add constraint sales_status_check
  check (status in ('active', 'annulled', 'pending', 'rejected'));
alter table public.sales add constraint sales_uncollectible_active_check
  check (uncollectible_at is null or status = 'active');

comment on constraint sales_uncollectible_active_check on public.sales is
  'SAN-195: the uncollectible mark only exists on active sales. A future annulment must clear it in the same audited operation.';

create or replace function public.sales_guard_update() returns trigger
language plpgsql set search_path='' as $$
declare
  v_correction boolean := current_setting('app.sale_correction',true) is not distinct from old.id::text;
  v_revert boolean := current_setting('app.uncollectible_revert',true) is not distinct from old.id::text;
begin
  if (to_jsonb(new)-array['buyer_id','collector_id','updated_at','status',
        'uncollectible_at','uncollectible_by','uncollectible_reason','rejection_reason','reviewed_by','reviewed_at'])
    is distinct from (to_jsonb(old)-array['buyer_id','collector_id','updated_at','status',
        'uncollectible_at','uncollectible_by','uncollectible_reason','rejection_reason','reviewed_by','reviewed_at']) then
    raise exception 'sale identity is immutable' using errcode='restrict_violation';
  end if;
  if (new.buyer_id,new.collector_id) is distinct from (old.buyer_id,old.collector_id)
    and not (v_correction and old.status='active' and new.status='active') then
    raise exception 'sale parties require an audited correction' using errcode='restrict_violation';
  end if;
  if new.status is distinct from old.status
    and not ((old.status='active' and new.status = 'annulled')
      or (old.status='pending' and new.status in ('active','rejected')
        and current_setting('app.sale_review',true) is not distinct from old.id::text)) then
    raise exception 'invalid sale transition' using errcode='check_violation';
  end if;
  if (new.uncollectible_at,new.uncollectible_by,new.uncollectible_reason)
    is distinct from (old.uncollectible_at,old.uncollectible_by,old.uncollectible_reason)
    and not (old.uncollectible_at is null and old.status='active' and new.status='active')
    and not (v_revert and old.uncollectible_at is not null and old.status='active' and new.status='active'
             and new.uncollectible_at is null and new.uncollectible_by is null and new.uncollectible_reason is null) then
    raise exception 'an uncollectible mark is set once, on an active sale, and only cleared by an audited revert'
      using errcode='restrict_violation';
  end if;
  if (new.rejection_reason,new.reviewed_by,new.reviewed_at)
    is distinct from (old.rejection_reason,old.reviewed_by,old.reviewed_at)
    and not (old.status='pending' and new.status in ('active','rejected')
      and current_setting('app.sale_review',true) is not distinct from old.id::text) then
    raise exception 'sale review is immutable' using errcode='restrict_violation';
  end if;
  new.updated_at:=now(); return new;
end $$;
