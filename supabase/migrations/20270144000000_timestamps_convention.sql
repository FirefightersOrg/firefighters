-- SAN-188: timestamp convention.
--
--   * No table has `deleted_at`: rows are never deleted, they change state (status plus a domain
--     `*_at`), DELETE is blocked by triggers and audit_log keeps the trail.
--   * `created_at timestamptz not null default now()` on every table except join/catalog tables
--     (role_permissions, permissions, roles, payment_installments); `user_roles` is the one join
--     table that gets it (when the role was granted). It is immutable after insert (23001).
--   * `updated_at` exists on every table whose rows change and is maintained ONLY by the generic
--     BEFORE INSERT OR UPDATE trigger `zz_set_updated_at` (public.set_updated_at()). The name sorts
--     last among the BEFORE triggers, so a rejected UPDATE never touches updated_at and a guard
--     that still assigns it is overridden.
--   * Append-only tables (audit_log, delivery_notes, draw_roster_entries, prize_delivery_reversals,
--     settlement_corrections) have created_at only, no updated_at and no trigger.
--   * Domain timestamps (assigned_at, occurred_at, reversed_at, ...) are kept: created_at is when
--     the row was recorded, they are when the fact happened.
--
-- Order: (1) generic functions, (2) backfill (user triggers of the touched tables are disabled
-- because their guards reject these updates), (3) constraints, (4) triggers, (5) guard functions
-- redefined without the manual `new.updated_at := ...` (each starts from the latest definition).

-- 1. Generic trigger functions (security invoker; not executable by API roles).
create function public.set_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end; $$;

create function public.guard_created_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.created_at is distinct from old.created_at then
    raise exception '%.created_at cannot be changed', tg_table_name using errcode = '23001';
  end if;
  return new;
end; $$;

revoke all on function public.set_updated_at() from public, anon, authenticated, service_role;
revoke all on function public.guard_created_at() from public, anon, authenticated, service_role;

-- 2. Backfill. There are no old constraints to drop: the columns are new and nullable here.
alter table public.bond_assignments disable trigger user;
alter table public.bond_groups disable trigger user;
alter table public.bond_numbers disable trigger user;
alter table public.collector_ledger_entries disable trigger user;
alter table public.delivery_notes disable trigger user;
alter table public.installments disable trigger user;
alter table public.payment_plans disable trigger user;
alter table public.prize_delivery_reversals disable trigger user;
alter table public.profiles disable trigger user;
alter table public.settlements disable trigger user;
alter table public.user_roles disable trigger user;

-- created_at: best domain timestamp, else now().
alter table public.bond_assignments add column created_at timestamptz;
update public.bond_assignments set created_at = assigned_at;
alter table public.bond_groups add column created_at timestamptz;
update public.bond_groups set created_at = grouped_at;
alter table public.delivery_notes add column created_at timestamptz;
update public.delivery_notes set created_at = issued_at;
alter table public.prize_delivery_reversals add column created_at timestamptz;
update public.prize_delivery_reversals set created_at = reversed_at;
alter table public.settlements add column created_at timestamptz;
update public.settlements set created_at = opened_at;
alter table public.installments add column created_at timestamptz;
update public.installments i set created_at = p.created_at
  from public.payment_plans p where p.id = i.payment_plan_id;
alter table public.user_roles add column created_at timestamptz;
update public.user_roles set created_at = now();

-- updated_at on tables whose rows change and had none: when the row last changed.
alter table public.bond_assignments add column updated_at timestamptz;
update public.bond_assignments set updated_at = coalesce(returned_at, created_at);
alter table public.bond_groups add column updated_at timestamptz;
update public.bond_groups set updated_at = coalesce(ungrouped_at, created_at);
alter table public.bond_numbers add column updated_at timestamptz;
update public.bond_numbers set updated_at = coalesce(released_at, created_at);
alter table public.payment_plans add column updated_at timestamptz;
update public.payment_plans set updated_at = created_at;
alter table public.collector_ledger_entries add column updated_at timestamptz;
update public.collector_ledger_entries set updated_at = created_at;
alter table public.profiles add column updated_at timestamptz;
update public.profiles set updated_at = created_at;

alter table public.bond_assignments enable trigger user;
alter table public.bond_groups enable trigger user;
alter table public.bond_numbers enable trigger user;
alter table public.collector_ledger_entries enable trigger user;
alter table public.delivery_notes enable trigger user;
alter table public.installments enable trigger user;
alter table public.payment_plans enable trigger user;
alter table public.prize_delivery_reversals enable trigger user;
alter table public.profiles enable trigger user;
alter table public.settlements enable trigger user;
alter table public.user_roles enable trigger user;

-- 3. Constraints.
alter table public.bond_assignments
  alter column created_at set default now(), alter column created_at set not null,
  alter column updated_at set default now(), alter column updated_at set not null;
alter table public.bond_groups
  alter column created_at set default now(), alter column created_at set not null,
  alter column updated_at set default now(), alter column updated_at set not null;
alter table public.bond_numbers
  alter column updated_at set default now(), alter column updated_at set not null;
alter table public.payment_plans
  alter column updated_at set default now(), alter column updated_at set not null;
alter table public.collector_ledger_entries
  alter column updated_at set default now(), alter column updated_at set not null;
alter table public.profiles
  alter column updated_at set default now(), alter column updated_at set not null;
alter table public.delivery_notes
  alter column created_at set default now(), alter column created_at set not null;
alter table public.prize_delivery_reversals
  alter column created_at set default now(), alter column created_at set not null;
alter table public.settlements
  alter column created_at set default now(), alter column created_at set not null;
alter table public.installments
  alter column created_at set default now(), alter column created_at set not null;
alter table public.user_roles
  alter column created_at set default now(), alter column created_at set not null;

-- 4. Triggers. zy_ and zz_ sort last: created_at changes are rejected after the table guards (which keep their own messages) and before updated_at is set.
do $$
declare t text;
begin
  foreach t in array array[
    'bond_assignments','bond_groups','bond_numbers','bonds','buyers','campaigns',
    'collector_ledger_entries','collectors','commission_rules','draw_rosters','draws',
    'import_session_items','import_sessions','installments','payment_plans','payments',
    'prize_awards','prizes','profiles','sales','settlements','winning_numbers'
  ] loop
    execute format(
      'create trigger zz_set_updated_at before insert or update on public.%I
         for each row execute function public.set_updated_at()', t);
  end loop;
  -- Every table with created_at whose rows can be updated (the append-only ones already reject
  -- every UPDATE).
  foreach t in array array[
    'bond_assignments','bond_groups','bond_numbers','bonds','buyers','campaigns',
    'collector_ledger_entries','collectors','commission_rules','draw_rosters','draws',
    'import_session_items','import_sessions','installments','payment_plans','payments',
    'prize_awards','prizes','profiles','sales','settlements','winning_numbers','user_roles'
  ] loop
    execute format(
      'create trigger zy_guard_created_at before update on public.%I
         for each row execute function public.guard_created_at()', t);
  end loop;
end $$;

-- 5. Guard functions without the manual `new.updated_at := ...` (zz_set_updated_at owns it).
-- A closed settlement whose method totals are corrected used to keep its updated_at frozen; the
-- row does change, so updated_at now advances like for any other update.
CREATE OR REPLACE FUNCTION public.bonds_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_campaign public.campaigns;
  v_members integer;
begin
  if tg_op = 'INSERT' then
    if new.commercial_status not in ('created', 'available') then
      raise exception 'new bonds must start in created or available status (got %)', new.commercial_status using errcode = 'check_violation';
    end if;
    if new.financial_status_snapshot is distinct from 'no_payments' then
      raise exception 'new bonds must start with financial status no_payments (got %)', new.financial_status_snapshot using errcode = 'check_violation';
    end if;
    select * into v_campaign from public.campaigns where id = new.campaign_id for share;
    if found then
      if v_campaign.status not in ('draft', 'active') then
        raise exception 'bonds can only be created while the campaign is draft or active (status: %)', v_campaign.status using errcode = 'object_not_in_prerequisite_state';
      end if;
      if new.total_value is distinct from v_campaign.simple_bond_value * new.commercial_unit_count then
        raise exception 'bond total value must be % (simple bond value % x % units), got %', v_campaign.simple_bond_value * new.commercial_unit_count, v_campaign.simple_bond_value, new.commercial_unit_count, new.total_value using errcode = 'check_violation';
      end if;
    end if;
    new.created_at := now();
    return new;
  end if;

  if new.id is distinct from old.id or new.campaign_id is distinct from old.campaign_id
    or new.kind is distinct from old.kind or new.origin is distinct from old.origin
    or new.commercial_unit_count is distinct from old.commercial_unit_count
    or new.total_value is distinct from old.total_value or new.created_at is distinct from old.created_at
    or new.created_by is distinct from old.created_by then
    raise exception 'bonds.id, campaign_id, kind, origin, commercial_unit_count, total_value, created_at and created_by cannot be changed' using errcode = 'restrict_violation';
  end if;

  if (new.internal_code, new.barcode, new.commercial_status, new.current_collector_id,
      new.current_buyer_id, new.annulled_at, new.annulled_by, new.annul_reason)
    is distinct from (old.internal_code, old.barcode, old.commercial_status, old.current_collector_id,
      old.current_buyer_id, old.annulled_at, old.annulled_by, old.annul_reason) then
    if old.commercial_status in ('annulled', 'closed') then
      raise exception 'bond % is % and cannot be changed', old.id, old.commercial_status using errcode = 'object_not_in_prerequisite_state';
    end if;
    if exists (select 1 from public.bond_groups g where g.member_bond_id = old.id and g.ungrouped_at is null) then
      raise exception 'bond % belongs to a manually grouped pata and cannot be changed individually', old.id using errcode = 'object_not_in_prerequisite_state', hint = 'ungroup the pata first';
    end if;
  end if;

  if new.commercial_status is distinct from old.commercial_status
    and (old.commercial_status, new.commercial_status) not in (
      ('created', 'available'), ('available', 'delivered_to_collector'), ('delivered_to_collector', 'sold'),
      ('delivered_to_collector', 'returned'), ('returned', 'available'), ('available', 'lost'),
      ('delivered_to_collector', 'lost'), ('available', 'annulled'), ('sold', 'annulled'), ('sold', 'closed')
    ) then
    raise exception 'invalid bond status transition: % -> %', old.commercial_status, new.commercial_status using errcode = 'check_violation';
  end if;

  if old.origin = 'manual_grouping' and old.commercial_status = 'available'
    and new.commercial_status <> 'available' then
    select count(*) into v_members from public.bond_groups g
    where g.pata_bond_id = old.id and g.ungrouped_at is null;
    if new.commercial_status = 'annulled' then
      if v_members <> 0 then
        raise exception 'manually grouped pata % has % active members and must be ungrouped before annulment', old.id, v_members using errcode = 'object_not_in_prerequisite_state';
      end if;
    elsif v_members <> old.commercial_unit_count then
      raise exception 'manually grouped pata % has % of % members and cannot leave available', old.id, v_members, old.commercial_unit_count using errcode = 'object_not_in_prerequisite_state';
    end if;
  end if;

  if new.commercial_status = 'annulled' and old.commercial_status <> 'annulled' then
    new.annulled_at := now();
    new.annulled_from_status := old.commercial_status;
  elsif new.annulled_from_status is distinct from old.annulled_from_status then
    raise exception 'bonds.annulled_from_status is set by the database when the bond is annulled and cannot be changed' using errcode = 'restrict_violation';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.campaigns_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_changed_rules text[];
begin
  if tg_op = 'INSERT' then
    if new.status is distinct from 'draft' then
      raise exception 'new campaigns must start in draft status (got %)', new.status
        using errcode = 'check_violation';
    end if;
    new.created_at := now();
    return new;
  end if;

  if new.id is distinct from old.id
    or new.created_at is distinct from old.created_at
    or new.created_by is distinct from old.created_by
  then
    raise exception 'campaigns.id, created_at and created_by cannot be changed'
      using errcode = 'restrict_violation';
  end if;

  if new.status is distinct from old.status
    and (old.status, new.status) not in (
      ('draft', 'active'),
      ('draft', 'annulled'),
      ('active', 'closing'),
      ('closing', 'closed'),
      ('active', 'annulled')
    )
  then
    raise exception 'invalid campaign status transition: % -> %', old.status, new.status
      using errcode = 'check_violation';
  end if;

  if old.status = 'draft' and new.status = 'active'
    and (new.starts_at is null or new.ends_at is null)
  then
    raise exception 'campaign cannot be activated without starts_at and ends_at'
      using errcode = 'check_violation';
  end if;

  if old.status <> 'draft'
    and ((old.starts_at is not null and new.starts_at is null)
      or (old.ends_at is not null and new.ends_at is null))
  then
    raise exception 'campaign starts_at and ends_at cannot be cleared once the campaign was activated (status: %)', old.status
      using errcode = 'check_violation';
  end if;

  if old.status <> 'draft' then
    v_changed_rules := array_remove(array[
      case when new.simple_bond_value is distinct from old.simple_bond_value then 'simple_bond_value' end,
      case when new.installment_count is distinct from old.installment_count then 'installment_count' end,
      case when new.installment_value is distinct from old.installment_value then 'installment_value' end,
      case when new.number_digits is distinct from old.number_digits then 'number_digits' end,
      case when new.max_number is distinct from old.max_number then 'max_number' end,
      case when new.associated_number_offset is distinct from old.associated_number_offset
        then 'associated_number_offset' end,
      case when new.overflow_policy is distinct from old.overflow_policy then 'overflow_policy' end,
      case when new.barcode_mode is distinct from old.barcode_mode then 'barcode_mode' end,
      case when new.barcode_pattern is distinct from old.barcode_pattern then 'barcode_pattern' end,
      case when new.associated_number_mode is distinct from old.associated_number_mode
        then 'associated_number_mode' end
    ], null);

    if cardinality(v_changed_rules) > 0 then
      raise exception 'campaign rules can only be changed while the campaign is draft (status: %)', old.status
        using errcode = 'object_not_in_prerequisite_state',
          detail = format('changed rule columns: %s', array_to_string(v_changed_rules, ', '));
    end if;
  end if;

  if old.status not in ('draft', 'active')
    and (new.starts_at is distinct from old.starts_at or new.ends_at is distinct from old.ends_at)
  then
    raise exception 'campaign dates can only be changed while the campaign is draft or active (status: %)', old.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  if old.status in ('closed', 'annulled') and new.name is distinct from old.name then
    raise exception 'campaign name cannot be changed once the campaign is %', old.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.collectors_buyers_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'INSERT' then
    new.created_at := now();
    return new;
  end if;
  if new.id is distinct from old.id or new.created_by is distinct from old.created_by
     or new.created_at is distinct from old.created_at then
    raise exception '%.id, created_by and created_at cannot be changed', tg_table_name
      using errcode = 'restrict_violation';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.commission_rules_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare v_campaign public.campaigns;
begin
  if tg_op = 'UPDATE' then
    if new.id is distinct from old.id or new.campaign_id is distinct from old.campaign_id
      or new.created_at is distinct from old.created_at or new.created_by is distinct from old.created_by then
      raise exception 'commission_rules.id, campaign_id, created_at and created_by cannot be changed'
        using errcode = 'restrict_violation';
    end if;
    if new.applies_to_collector_id is distinct from old.applies_to_collector_id then
      raise exception 'commission_rules.applies_to_collector_id cannot be changed'
        using errcode = 'restrict_violation';
    end if;
    if old.status = 'annulled' then raise exception 'commission rule % is annulled and cannot be changed', old.id using errcode = 'object_not_in_prerequisite_state'; end if;
  else
    if new.status is distinct from 'active' then raise exception 'new commission rules must start in active status (got %)', new.status using errcode = 'check_violation'; end if;
    new.created_at := now();
  end if;
  -- Only creation requires an active collector; existing rules must remain editable/annullable.
  -- A missing collector is reported by the foreign key; changing its id is forbidden above.
  if tg_op = 'INSERT' and new.applies_to_collector_id is not null and exists (
    select 1 from public.collectors where id = new.applies_to_collector_id and status <> 'active'
  ) then raise exception 'collector must be active' using errcode = 'check_violation'; end if;
  select * into v_campaign from public.campaigns where id = new.campaign_id;
  if found and v_campaign.status not in ('draft','active') then raise exception 'commission rules can only be changed while the campaign is draft or active (status: %)', v_campaign.status using errcode = 'object_not_in_prerequisite_state'; end if;
  if found and new.installment_number is not null and new.installment_number > v_campaign.installment_count then raise exception 'installment number % exceeds the campaign installment count (%)', new.installment_number, v_campaign.installment_count using errcode = 'check_violation'; end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.draw_rosters_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'generated' then
      raise exception 'roster must start generated' using errcode = '23514';
    end if;
  else
    if old.status <> 'generated' then
      raise exception 'frozen or superseded roster is immutable' using errcode = '55000';
    end if;
    if (new.id,new.draw_id,new.generated_at,new.generated_by,new.created_at,new.created_by)
       is distinct from (old.id,old.draw_id,old.generated_at,old.generated_by,old.created_at,old.created_by) then
      raise exception 'roster identity is immutable' using errcode = '23001';
    end if;
    if new.status not in ('generated','frozen','superseded') then
      raise exception 'invalid roster transition' using errcode = '23514';
    end if;
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.draws_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare v_count integer;
begin
  if tg_op = 'INSERT' then
    if new.status <> 'scheduled' then
      raise exception 'draw must start scheduled' using errcode = '23514';
    end if;
  else
    if old.status in ('closed','annulled') then
      raise exception 'terminal draw is immutable' using errcode = '55000';
    end if;
    if (new.id,new.campaign_id,new.created_at,new.created_by) is distinct from
       (old.id,old.campaign_id,old.created_at,old.created_by) then
      raise exception 'draw identity is immutable' using errcode = '23001';
    end if;
    if new.status <> old.status and not (
      (old.status = 'scheduled' and new.status in ('roster_generated','annulled'))
      or (old.status = 'roster_generated' and new.status = 'roster_frozen')
      or (old.status = 'roster_generated' and new.status = 'annulled'
        and old.draw_type = 'extraordinary_full_payment'
        and not exists (select 1 from public.draw_rosters where draw_id = old.id and status = 'frozen'))
      or (old.status = 'roster_frozen' and new.status = 'completed')
      or (old.status = 'completed' and new.status = 'closed')
    ) then raise exception 'invalid draw transition' using errcode = '23514'; end if;
    if old.status <> 'scheduled' and
       (new.draw_type,new.name,new.draw_date,new.payment_cutoff_at,new.required_installment_number,new.eligibility_rule)
       is distinct from
       (old.draw_type,old.name,old.draw_date,old.payment_cutoff_at,old.required_installment_number,old.eligibility_rule) then
      raise exception 'only scheduled draw rules can change' using errcode = '55000';
    end if;
  end if;
  if tg_op = 'INSERT' or new.required_installment_number is distinct from old.required_installment_number then
    -- RPCs changing configuration lock campaign before draw.
    select installment_count into v_count from public.campaigns where id = new.campaign_id for share;
    if new.required_installment_number > v_count then
      raise exception 'required installment exceeds campaign count' using errcode = '23514';
    end if;
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.import_session_items_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_session_status text;
  v_campaign_id uuid;
  v_content_changed boolean;
begin
  -- Lock the session: item writes serialize with its status transitions (validation counts the
  -- items under this lock). A missing session is reported by the foreign key.
  select s.status, s.campaign_id into v_session_status, v_campaign_id
  from public.import_sessions s
  where s.id = new.import_session_id
  for no key update;
  if not found then
    return new;
  end if;

  if tg_op = 'INSERT' then
    if v_session_status not in ('draft', 'validated') then
      raise exception 'items cannot be added to a % import session', v_session_status
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    if new.created_bond_id is not null or new.status = 'removed' or new.removed_at is not null
      or new.removed_by is not null then
      raise exception 'new import session items cannot be linked to a bond or removed'
        using errcode = 'check_violation';
    end if;
    if v_session_status = 'validated' then
      update public.import_sessions set status = 'draft' where id = new.import_session_id;
    end if;
    -- The item's campaign is its session's (the FK to the bond keeps both in the same campaign).
    new.campaign_id := v_campaign_id;
    new.created_at := now();
    return new;
  end if;

  if new.id is distinct from old.id
    or new.import_session_id is distinct from old.import_session_id
    or new.campaign_id is distinct from old.campaign_id
    or new.row_number is distinct from old.row_number
    or new.created_at is distinct from old.created_at
  then
    raise exception 'import_session_items.id, import_session_id, campaign_id, row_number and created_at cannot be changed'
      using errcode = 'restrict_violation';
  end if;

  if v_session_status not in ('draft', 'validated') then
    raise exception 'items of a % import session cannot be changed', v_session_status
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  if old.status = 'removed' then
    raise exception 'import session item % was removed and cannot be changed', old.id
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  if old.created_bond_id is not null and new.created_bond_id is distinct from old.created_bond_id then
    raise exception 'import_session_items.created_bond_id cannot be changed once set'
      using errcode = 'restrict_violation';
  end if;

  v_content_changed :=
    (new.raw_value, new.parsed_value, new.barcode, new.item_type, new.group_key, new.base_number,
     new.status, new.error_code, new.error_message, new.removed_at, new.removed_by, new.remove_reason)
    is distinct from
    (old.raw_value, old.parsed_value, old.barcode, old.item_type, old.group_key, old.base_number,
     old.status, old.error_code, old.error_message, old.removed_at, old.removed_by, old.remove_reason);

  if v_content_changed and new.created_bond_id is not null then
    raise exception 'import session item % is linked to a bond and cannot be edited', old.id
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  if new.created_bond_id is not null and old.created_bond_id is null and v_session_status <> 'validated' then
    raise exception 'items can only be linked to bonds while the import session is validated (status: %)', v_session_status
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  -- A bond belongs to exactly one import session (the rows of one pata share its bond, so this
  -- cannot be a unique index): serialize the writers of one bond and look for another session.
  if new.created_bond_id is not null and old.created_bond_id is null then
    perform pg_advisory_xact_lock(hashtextextended('import_bond_link:' || new.created_bond_id::text, 0));
    if exists (
      select 1 from public.import_session_items x
      where x.created_bond_id = new.created_bond_id and x.import_session_id <> new.import_session_id
    ) then
      raise exception 'bond % already belongs to another import session', new.created_bond_id
        using errcode = 'unique_violation';
    end if;
  end if;

  if new.removed_by is not null and old.removed_by is null then
    new.removed_at := now();
  end if;

  -- Editing the items of a validated session sends it back to draft (validate again).
  if v_content_changed and v_session_status = 'validated' then
    update public.import_sessions set status = 'draft' where id = new.import_session_id;
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.import_sessions_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_campaign_status text;
  v_count integer;
begin
  if tg_op = 'INSERT' then
    if new.status is distinct from 'draft' then
      raise exception 'new import sessions must start in draft status (got %)', new.status
        using errcode = 'check_violation';
    end if;
    -- FOR SHARE serializes with campaign_transition (FOR UPDATE). A missing campaign is reported
    -- by the foreign key.
    select c.status into v_campaign_status from public.campaigns c where c.id = new.campaign_id for share;
    if found and v_campaign_status not in ('draft', 'active') then
      raise exception 'import sessions can only be created while the campaign is draft or active (status: %)', v_campaign_status
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    new.created_at := now();
    return new;
  end if;

  if new.id is distinct from old.id
    or new.campaign_id is distinct from old.campaign_id
    or new.source_type is distinct from old.source_type
    or new.file_name is distinct from old.file_name
    or new.created_by is distinct from old.created_by
    or new.created_at is distinct from old.created_at
  then
    raise exception 'import_sessions.id, campaign_id, source_type, file_name, created_by and created_at cannot be changed'
      using errcode = 'restrict_violation';
  end if;

  if old.status in ('cancelled', 'failed', 'rolled_back') then
    raise exception 'import session % is % and cannot be changed', old.id, old.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  -- Confirmed can only move to rolled_back (the functional rollback of SAN-47), once. The
  -- rollback marker columns are set together with the status.
  if old.status = 'confirmed' then
    if (new.notes, new.validated_at, new.validated_by, new.confirmed_at, new.confirmed_by,
        new.cancelled_at, new.cancelled_by, new.cancel_reason, new.failed_at, new.failed_by,
        new.failure_reason)
      is distinct from
       (old.notes, old.validated_at, old.validated_by, old.confirmed_at, old.confirmed_by,
        old.cancelled_at, old.cancelled_by, old.cancel_reason, old.failed_at, old.failed_by,
        old.failure_reason)
      or new.status not in ('confirmed', 'rolled_back')
    then
      raise exception 'import session % is confirmed and cannot be changed (only rolled back)', old.id
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    if new.status = 'confirmed' then
      if (new.rolled_back_at, new.rolled_back_by, new.rollback_reason)
        is distinct from (old.rolled_back_at, old.rolled_back_by, old.rollback_reason)
      then
        raise exception 'import session % is confirmed: set its status to rolled_back to roll it back', old.id
          using errcode = 'object_not_in_prerequisite_state';
      end if;
      return new;
    end if;
    -- confirmed -> rolled_back: every bond of the import (distinct bonds of its items) must be
    -- annulled first.
    select count(*) into v_count
    from public.bonds b
    where b.commercial_status <> 'annulled'
      and b.id in (
        select i.created_bond_id from public.import_session_items i
        where i.import_session_id = old.id and i.created_bond_id is not null
      );
    if v_count > 0 then
      raise exception 'import session % still has % bond(s) that are not annulled', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state',
          hint = 'annul every bond of the import before marking it as rolled back';
    end if;
    new.rolled_back_at := now();
    return new;
  end if;

  -- old.status is draft or validated.
  if new.status = 'rolled_back' or new.rolled_back_at is not null or new.rolled_back_by is not null
    or new.rollback_reason is not null then
    raise exception 'only a confirmed import session can be rolled back (status: %)', old.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  if new.status is distinct from old.status
    and (old.status, new.status) not in (
      ('draft', 'validated'),
      ('validated', 'draft'),
      ('validated', 'confirmed'),
      ('draft', 'cancelled'),
      ('validated', 'cancelled'),
      ('draft', 'failed'),
      ('validated', 'failed')
    )
  then
    raise exception 'invalid import session status transition: % -> %', old.status, new.status
      using errcode = 'check_violation';
  end if;

  -- Timestamps are the database's: set on the transition, otherwise unchanged.
  new.validated_at := old.validated_at;
  if not (new.status = 'validated' and old.status = 'draft') then
    new.validated_by := old.validated_by;
  end if;
  new.confirmed_at := old.confirmed_at;
  new.cancelled_at := old.cancelled_at;
  new.failed_at := old.failed_at;

  if new.status = 'validated' and old.status = 'draft' then
    new.validated_at := now();
  elsif new.status = 'draft' and old.status = 'validated' then
    new.validated_at := null;
    new.validated_by := null;
  elsif new.status = 'confirmed' then
    new.confirmed_at := now();
  elsif new.status = 'cancelled' then
    new.cancelled_at := now();
  elsif new.status = 'failed' then
    new.failed_at := now();
  end if;

  if new.status in ('validated', 'confirmed') and new.status is distinct from old.status then
    select c.status into v_campaign_status from public.campaigns c where c.id = old.campaign_id for share;
    if v_campaign_status not in ('draft', 'active') then
      raise exception 'import sessions can only be validated or confirmed while the campaign is draft or active (status: %)', v_campaign_status
        using errcode = 'object_not_in_prerequisite_state';
    end if;
  end if;

  if new.status = 'validated' and old.status = 'draft' then
    select count(*) into v_count
    from public.import_session_items i
    where i.import_session_id = old.id and i.status <> 'removed';
    if v_count = 0 then
      raise exception 'import session % has no items to validate', old.id
        using errcode = 'object_not_in_prerequisite_state';
    end if;
    select count(*) into v_count
    from public.import_session_items i
    where i.import_session_id = old.id and i.status <> 'removed' and i.status in ('pending', 'error');
    if v_count > 0 then
      raise exception 'import session % has % item(s) pending or in error', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state',
          hint = 'fix or remove the items in error before validating';
    end if;
  end if;

  if new.status = 'confirmed' then
    -- Keep the session's bonds stable while validating them: a concurrent annulment or barcode
    -- change of one of them cannot interleave with the confirmation.
    perform 1 from public.bonds b
    where b.id in (select x.created_bond_id from public.import_session_items x
        where x.import_session_id = old.id and x.created_bond_id is not null)
    order by b.id
    for share;

    -- Every live item must point to the bond it created (the composite FK keeps it in this
    -- session; the checks below make sure it is the right shape and that the bond is complete).
    select count(*) into v_count
    from public.import_session_items i
    where i.import_session_id = old.id and i.status <> 'removed' and i.created_bond_id is null;
    if v_count > 0 then
      raise exception 'import session % has % item(s) without a created bond', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state';
    end if;

    -- A simple item needs a simple bond; a pata row needs a printed pata.
    select count(*) into v_count
    from public.import_session_items i
    join public.bonds b on b.id = i.created_bond_id
    where i.import_session_id = old.id and i.status <> 'removed'
      and (
        (i.item_type = 'simple' and b.kind <> 'simple')
        or (i.item_type = 'pata' and (b.kind <> 'pata' or b.origin <> 'printed'))
      );
    if v_count > 0 then
      raise exception 'import session % has % item(s) linked to a bond of the wrong kind', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state',
          hint = 'a simple item maps to a simple bond; a grupo_pata maps to one printed pata';
    end if;

    -- A simple item maps one-to-one to its bond (no two simple rows share a bond).
    select count(*) into v_count
    from (
      select i.created_bond_id
      from public.import_session_items i
      where i.import_session_id = old.id and i.status <> 'removed' and i.item_type = 'simple'
      group by i.created_bond_id
      having count(*) <> 1
    ) g;
    if v_count > 0 then
      raise exception 'import session % has % simple bond(s) shared by more than one item', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state';
    end if;

    -- All the rows of one grupo_pata share exactly one bond.
    select count(*) into v_count
    from (
      select i.group_key
      from public.import_session_items i
      where i.import_session_id = old.id and i.status <> 'removed' and i.item_type = 'pata'
      group by i.group_key
      having count(distinct i.created_bond_id) <> 1
    ) g;
    if v_count > 0 then
      raise exception 'import session % has % pata group(s) split across bonds', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state';
    end if;

    -- And one pata bond holds exactly one grupo_pata.
    select count(*) into v_count
    from (
      select i.created_bond_id
      from public.import_session_items i
      where i.import_session_id = old.id and i.status <> 'removed' and i.item_type = 'pata'
      group by i.created_bond_id
      having count(distinct i.group_key) <> 1
    ) g;
    if v_count > 0 then
      raise exception 'import session % has % pata bond(s) shared by more than one group', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state';
    end if;

    -- The pata has one row per unit and its barcode is the grupo_pata.
    select count(*) into v_count
    from (
      select i.group_key, i.created_bond_id, count(*) as items
      from public.import_session_items i
      where i.import_session_id = old.id and i.status <> 'removed' and i.item_type = 'pata'
      group by i.group_key, i.created_bond_id
    ) g
    join public.bonds b on b.id = g.created_bond_id
    where b.commercial_unit_count <> g.items
      or b.barcode is distinct from g.group_key;
    if v_count > 0 then
      raise exception 'import session % has % pata group(s) whose bond is incomplete or has a different barcode', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state',
          hint = 'the pata bond needs one row per unit and its barcode must be the grupo_pata';
    end if;

    -- A simple bond carries the item barcode.
    select count(*) into v_count
    from public.import_session_items i
    join public.bonds b on b.id = i.created_bond_id
    where i.import_session_id = old.id and i.status <> 'removed' and i.item_type = 'simple'
      and b.barcode is distinct from i.barcode;
    if v_count > 0 then
      raise exception 'import session % has % simple item(s) whose bond barcode differs from the item barcode', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state';
    end if;

    -- Every bond of the import must still be available (never created/annulled).
    select count(*) into v_count
    from public.bonds b
    where b.id in (select x.created_bond_id from public.import_session_items x
        where x.import_session_id = old.id and x.created_bond_id is not null) and b.commercial_status <> 'available';
    if v_count > 0 then
      raise exception 'import session % has % bond(s) that are not available', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state';
    end if;

    -- Each unit needs its base and associated number (the pata without numbers case).
    select count(*) into v_count
    from public.bonds b
    where b.id in (select x.created_bond_id from public.import_session_items x
        where x.import_session_id = old.id and x.created_bond_id is not null)
      and (
        (select count(*) from public.bond_numbers n
         where n.bond_id = b.id and n.number_kind = 'base' and n.released_at is null)
          <> b.commercial_unit_count
        or (select count(*) from public.bond_numbers n
            where n.bond_id = b.id and n.number_kind = 'associated' and n.released_at is null)
          <> b.commercial_unit_count
      );
    if v_count > 0 then
      raise exception 'import session % has % bond(s) without a complete set of base and associated numbers', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state',
          hint = 'create one base and one associated number per unit before confirming';
    end if;

    -- The numbers must be the ones the rows announced: each item's base number, and for a pata
    -- row its barcode on that base number.
    select count(*) into v_count
    from public.import_session_items i
    where i.import_session_id = old.id and i.status <> 'removed'
      and not exists (
        select 1 from public.bond_numbers n
        where n.bond_id = i.created_bond_id
          and n.number_kind = 'base'
          and n.released_at is null
          and n.number_value = i.base_number
          -- A pata row must keep its barcode: two nulls are not a match (IS NOT DISTINCT FROM
          -- would accept a base number without a barcode).
          and (i.item_type <> 'pata' or (i.barcode is not null and n.barcode = i.barcode))
      );
    if v_count > 0 then
      raise exception 'import session % has % item(s) whose base number or barcode was not created', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state',
          hint = 'create the base number (and its barcode for a pata row) before confirming';
    end if;

    -- And the other direction: no base number may be left without its row. This catches duplicate
    -- row base numbers that would otherwise hide a missing unit behind equal counts.
    select count(*) into v_count
    from public.bond_numbers n
    join public.bonds b on b.id = n.bond_id
    where b.id in (select x.created_bond_id from public.import_session_items x
        where x.import_session_id = old.id and x.created_bond_id is not null)
      and n.number_kind = 'base'
      and n.released_at is null
      and not exists (
        select 1 from public.import_session_items i
        where i.created_bond_id = n.bond_id
          and i.status <> 'removed'
          and i.base_number = n.number_value
      );
    if v_count > 0 then
      raise exception 'import session % has % base number(s) without a matching item', old.id, v_count
        using errcode = 'object_not_in_prerequisite_state',
          hint = 'every base number needs its row; check for duplicated base numbers';
    end if;
  end if;

  -- Bonds are linked only inside the confirming transaction: a validated session that already
  -- has bonds can only be confirmed.
  if old.status = 'validated' and new.status in ('draft', 'cancelled', 'failed') then
    if exists (
        select 1 from public.import_session_items i
        where i.import_session_id = old.id and i.created_bond_id is not null
      )
    then
      raise exception 'import session % already has bonds and can only be confirmed', old.id
        using errcode = 'object_not_in_prerequisite_state';
    end if;
  end if;

  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.installments_guard_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare v_correction boolean;
begin
  if (new.id,new.payment_plan_id,new.installment_number,new.due_date,new.amount)
    is distinct from (old.id,old.payment_plan_id,old.installment_number,old.due_date,old.amount) then
    raise exception 'only the status of an installment can change' using errcode='restrict_violation';
  end if;
  v_correction:=exists (
    select 1 from public.payment_installments pi join public.payments p on p.id=pi.payment_id
    where pi.installment_id=old.id and
      (p.id::text=current_setting('app.payment_correction',true)
       or p.replaces_payment_id::text=current_setting('app.payment_correction',true))
  );
  if new.status is distinct from old.status and not (
    (old.status='pending' and new.status='paid')
    or (old.status='paid' and new.status='annulled')
    or (v_correction and old.status='paid' and new.status='pending')
  ) then
    raise exception 'installment status cannot go from % to %',old.status,new.status using errcode='check_violation';
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.payments_guard_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if (new.id, new.campaign_id, new.sale_id, new.collector_id, new.buyer_id, new.amount, new.payment_method,
      new.payment_date, new.created_by, new.created_at) is distinct from
     (old.id, old.campaign_id, old.sale_id, old.collector_id, old.buyer_id, old.amount, old.payment_method,
      old.payment_date, old.created_by, old.created_at) then
    raise exception 'payment amount, method, date and parties are immutable' using errcode = 'restrict_violation';
  end if;
  if new.status is distinct from old.status and not (
    (old.status = 'draft' and new.status = 'pending_in_settlement') or
    -- rejecting a collector submission is the only draft -> annulled path (least privilege)
    (old.status = 'draft' and new.status = 'annulled' and old.submitted_by_collector) or
    (old.status = 'pending_in_settlement' and new.status in ('confirmed', 'annulled')) or
    (old.status = 'confirmed' and new.status in ('annulled', 'adjusted'))
  ) then raise exception 'payment status cannot go from % to %', old.status, new.status using errcode = 'check_violation'; end if;
  if new.status in ('draft', 'pending_in_settlement')
     and (new.status = 'pending_in_settlement') is distinct from (new.settlement_id is not null) then
    raise exception 'pending payment settlement is inconsistent' using errcode = 'check_violation';
  end if;
  if old.status <> 'draft' and new.settlement_id is distinct from old.settlement_id then
    raise exception 'payment settlement is immutable after draft' using errcode = 'restrict_violation';
  end if;
  if new.status = 'annulled' and old.status = 'draft' and new.settlement_id is not null then
    raise exception 'a rejected draft has no settlement' using errcode = 'check_violation';
  end if;
  if new.status = 'pending_in_settlement' or new.settlement_id is distinct from old.settlement_id then
    perform public.payments_check_settlement(new.settlement_id, new.collector_id);
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.prize_awards_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'awarded' then
      raise exception 'award must start awarded' using errcode = '23514';
    end if;
  else
    if old.status <> 'awarded' then
      raise exception 'terminal award is immutable' using errcode = '55000';
    end if;
    if (new.id,new.prize_id,new.winning_number_id,new.bond_id,new.buyer_id,new.collector_id,
        new.awarded_at,new.created_at,new.created_by) is distinct from
       (old.id,old.prize_id,old.winning_number_id,old.bond_id,old.buyer_id,old.collector_id,
        old.awarded_at,old.created_at,old.created_by) then
      raise exception 'award identity is immutable' using errcode = '23001';
    end if;
  end if;
  if not exists (
    select 1 from public.winning_numbers w join public.draw_roster_entries e on e.id = w.matched_roster_entry_id
    where w.id = new.winning_number_id and w.prize_id = new.prize_id
      and w.result_status = 'eligible_winner' and e.eligible
      and e.bond_id = new.bond_id and e.buyer_snapshot->>'id' = new.buyer_id::text
      and e.collector_snapshot->>'id' = new.collector_id::text
  ) then raise exception 'award must match eligible winner and frozen parties' using errcode = '23514'; end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.prize_guard_annul()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if current_setting('app.prize_annul',true) = 'on' then
    if tg_op <> 'UPDATE' then
      raise exception 'annulment cannot insert history' using errcode = '55000';
    end if;
    if old.status = 'annulled' or new.status <> 'annulled'
      or (to_jsonb(new) - array['status','annulled_at','annulled_by','annul_reason','updated_at'])
        is distinct from
        (to_jsonb(old) - array['status','annulled_at','annulled_by','annul_reason','updated_at']) then
      raise exception 'annulment must preserve original history' using errcode = '55000';
    end if;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.prize_guard_reverse_delivery()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if current_setting('app.prize_reverse_delivery',true) = 'on' then
    if tg_op <> 'UPDATE' then
      raise exception 'delivery reversal cannot insert' using errcode = '55000';
    end if;
    if old.status <> 'delivered' then
      raise exception 'delivery reversal requires delivered state' using errcode = '55000';
    end if;
    if tg_table_name = 'prizes' then
      if new.status <> 'pending_delivery' or
        (to_jsonb(new) - array['status','updated_at']) is distinct from
        (to_jsonb(old) - array['status','updated_at']) then
        raise exception 'delivery reversal must preserve prize' using errcode = '55000';
      end if;
    else
      if new.status <> 'awarded' or new.delivered_at is not null or new.delivered_by is not null
        or not exists (select 1 from public.prize_delivery_reversals h
          where h.award_id = old.id and h.award_snapshot = to_jsonb(old))
        or (to_jsonb(new) - array['status','delivered_at','delivered_by','notes','updated_at'])
          is distinct from
          (to_jsonb(old) - array['status','delivered_at','delivered_by','notes','updated_at']) then
        raise exception 'delivery reversal must archive original award' using errcode = '55000';
      end if;
    end if;
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.prizes_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if tg_op = 'INSERT' then
    if new.status <> 'pending_validation' then
      raise exception 'prize must start pending validation' using errcode = '23514';
    end if;
  else
    if old.status in ('delivered','unawarded','annulled') then
      raise exception 'terminal prize is immutable' using errcode = '55000';
    end if;
    if (new.id,new.draw_id,new.created_at,new.created_by) is distinct from
       (old.id,old.draw_id,old.created_at,old.created_by) then
      raise exception 'prize identity is immutable' using errcode = '23001';
    end if;
    if old.status <> 'pending_validation' and
      (new.name,new.description,new.position,new.excludes_from_consolation) is distinct from
      (old.name,old.description,old.position,old.excludes_from_consolation) then
      raise exception 'resolved prize configuration is immutable' using errcode = '55000';
    end if;
    if new.status <> old.status and not (
      (old.status = 'pending_validation' and new.status in ('awarded','unawarded'))
      or (old.status = 'awarded' and new.status in ('pending_delivery','annulled'))
      or (old.status = 'pending_delivery' and new.status = 'delivered')
    ) then raise exception 'invalid prize transition' using errcode = '23514'; end if;
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.sales_guard_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.settlements_guard_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if public.settlement_method_totals_allowed(old, new) then
    return new;
  end if;
  if (new.id, new.campaign_id, new.settlement_number, new.collector_id, new.opened_at, new.created_by)
     is distinct from (old.id, old.campaign_id, old.settlement_number, old.collector_id, old.opened_at, old.created_by) then
    raise exception 'settlement identity is immutable' using errcode = 'restrict_violation';
  end if;
  if new.status is distinct from old.status and not (
    (old.status = 'open' and new.status in ('closed', 'annulled')) or (old.status = 'closed' and new.status = 'corrected')
  ) then raise exception 'settlement status cannot go from % to %', old.status, new.status using errcode = 'check_violation'; end if;
  if old.status <> 'open' and (new.total_cash, new.total_transfer, new.total_amount, new.commission_amount,
      new.commission_paid_amount, new.net_to_firefighters, new.notes) is distinct from
     (old.total_cash, old.total_transfer, old.total_amount, old.commission_amount,
      old.commission_paid_amount, old.net_to_firefighters, old.notes) then
    raise exception 'only open settlement totals can change' using errcode = 'restrict_violation';
  end if;
  if old.status <> 'open' and (new.closed_at, new.closed_by, new.collector_balance_at_close) is distinct from
     (old.closed_at, old.closed_by, old.collector_balance_at_close) then
    raise exception 'closed settlement fields are immutable' using errcode = 'restrict_violation';
  end if;
  if new.status in ('open', 'annulled') and new.collector_balance_at_close is not null then
    raise exception 'only closed settlements have a collector balance snapshot' using errcode = 'check_violation';
  end if;
  return new;
end; $function$;

CREATE OR REPLACE FUNCTION public.winning_numbers_guard_write()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare v_campaign uuid; v_max integer; v_status text; v_entry uuid;
  v_eligible boolean;
begin
  if tg_op = 'UPDATE' then
    if old.result_status <> 'pending_review' then
      raise exception 'resolved winning number is immutable' using errcode = '55000';
    end if;
    if (new.id,new.draw_id,new.prize_id,new.number_value,new.matched_roster_entry_id,
        new.loaded_by,new.loaded_at,new.created_by,new.created_at) is distinct from
       (old.id,old.draw_id,old.prize_id,old.number_value,old.matched_roster_entry_id,
        old.loaded_by,old.loaded_at,old.created_by,old.created_at) then
      raise exception 'winning number identity is immutable' using errcode = '23001';
    end if;
  end if;
  select campaign_id into v_campaign from public.draws where id = new.draw_id;
  select max_number into v_max from public.campaigns where id = v_campaign for share;
  select status into v_status from public.draws where id = new.draw_id for share;
  if v_status is not null and v_status not in ('roster_frozen','completed') then
    raise exception 'winning numbers require a frozen draw' using errcode = '55000';
  end if;
  if new.number_value > v_max then
    raise exception 'winning number exceeds campaign maximum' using errcode = '23514';
  end if;
  if exists(select 1 from public.prizes where id = new.prize_id and draw_id <> new.draw_id) then
    raise exception 'prize must belong to draw' using errcode = '23514';
  end if;
  select e.id,e.eligible into v_entry,v_eligible
    from public.draw_roster_entries e join public.draw_rosters r on r.id = e.draw_roster_id
    where r.draw_id = new.draw_id and r.status = 'frozen' and e.number_value = new.number_value;
  if not exists(select 1 from public.draw_rosters where draw_id = new.draw_id and status = 'frozen') then
    raise exception 'draw must have a frozen roster' using errcode = '55000';
  end if;
  if new.matched_roster_entry_id is distinct from v_entry then
    raise exception 'match must be the frozen roster entry for the winning value' using errcode = '23514';
  end if;
  if (new.result_status = 'eligible_winner' and v_eligible is distinct from true)
    or (new.result_status = 'not_eligible' and v_eligible is distinct from false) then
    raise exception 'result must match frozen eligibility' using errcode = '23514';
  end if;
  return new;
end; $function$;

