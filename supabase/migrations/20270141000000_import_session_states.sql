-- SAN-193: import sessions without vague states, even audit columns and one bond <-> import link.
--
--   1. `rolled_back` is a real import_sessions.status (confirmed -> rolled_back); the rollback
--      columns are tied to it by the CHECK like every other state.
--   2. `import_session_items.status = 'removed'` is a real item status tied to removed_at/by/reason.
--      A removed item drops its error_code/error_message (the audit entry import.remove_item keeps
--      the row as it was before the removal).
--   3. import_sessions.validated_by is written wherever validated_at is set. failed_by stays
--      optional: it is only for failures caused by a person; system failures leave it null.
--   4. The bond <-> import link is import_session_items.created_bond_id only. bonds.import_session_id,
--      its composite FK, unique key, index and the bonds_guard_write_import_session guard are dropped.
--      The index on created_bond_id is NOT unique: the rows of a pata share one bond. That a bond
--      belongs to a single session is guaranteed by import_session_items_guard_write instead.
--      A bond's session is `select distinct import_session_id from import_session_items where
--      created_bond_id = <bond>`; the rollback walks `distinct created_bond_id` of the session's items.
--      The protections of the dropped guard (a bond created by an import starts `available`; its
--      session must be `validated`) are now implied: only import_session_confirm creates linked
--      bonds (it inserts them `available`, inside a validated session) and the item guard only
--      accepts a link while the session is `validated`.
--   5. Every reader of removed_at / bonds.import_session_id is rewritten from its latest definition.

-- ---------------------------------------------------------------------------
-- 0. Safety check before dropping bonds.import_session_id
-- ---------------------------------------------------------------------------
do $$
declare
  v_count integer;
begin
  -- Every bond with an import session must be linked from at least one item of that same session
  -- (one item for a simple bond, one per unit for a pata).
  select count(*) into v_count
  from public.bonds b
  where b.import_session_id is not null
    and not exists (
      select 1 from public.import_session_items i
      where i.created_bond_id = b.id and i.import_session_id = b.import_session_id
    );
  if v_count > 0 then
    raise exception 'SAN-193: % bond(s) have an import_session_id without a matching import_session_items.created_bond_id', v_count;
  end if;

  -- Every linked item must point to a bond of its own session.
  select count(*) into v_count
  from public.import_session_items i
  join public.bonds b on b.id = i.created_bond_id
  where b.import_session_id is distinct from i.import_session_id;
  if v_count > 0 then
    raise exception 'SAN-193: % item(s) are linked to a bond whose import_session_id differs', v_count;
  end if;

  -- A bond is linked from the items of a single session.
  select count(*) into v_count
  from (
    select i.created_bond_id
    from public.import_session_items i
    where i.created_bond_id is not null
    group by i.created_bond_id
    having count(distinct i.import_session_id) > 1
  ) g;
  if v_count > 0 then
    raise exception 'SAN-193: % bond(s) are linked from items of more than one session', v_count;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 1. Schema changes (the write guards are paused only for the backfills)
-- ---------------------------------------------------------------------------
alter table public.import_sessions disable trigger import_sessions_guard_write;
alter table public.import_session_items disable trigger import_session_items_guard_write;

-- Items: campaign_id (the session's, for the same-campaign FK to the bond) and the `removed` status.
alter table public.import_session_items add column campaign_id uuid;
update public.import_session_items i
set campaign_id = s.campaign_id
from public.import_sessions s
where s.id = i.import_session_id;
alter table public.import_session_items alter column campaign_id set not null;

-- Old CHECKs go first: the backfill below would violate them.
alter table public.import_session_items
  drop constraint import_session_items_status_check,
  drop constraint import_session_items_error_consistent,
  drop constraint import_session_items_bond_when_accepted,
  drop constraint import_session_items_created_bond_fkey;

update public.import_session_items
set status = 'removed', error_code = null, error_message = null
where removed_at is not null;

alter table public.import_session_items
  add constraint import_session_items_status_check
    check (status in ('pending', 'valid', 'warning', 'error', 'removed')),
  add constraint import_session_items_removed_status_consistent
    check ((status = 'removed') = (removed_at is not null)),
  add constraint import_session_items_error_consistent check (
    case
      when status in ('pending', 'valid', 'removed') then error_code is null and error_message is null
      else error_message is not null and btrim(error_message) <> ''
    end
  ),
  add constraint import_session_items_bond_when_accepted
    check (created_bond_id is null or status in ('valid', 'warning')),
  -- The item's campaign is its session's, and the bond it created is of that campaign.
  add constraint import_session_items_session_campaign_fkey
    foreign key (import_session_id, campaign_id)
    references public.import_sessions (id, campaign_id) on delete restrict,
  add constraint import_session_items_created_bond_fkey
    foreign key (created_bond_id, campaign_id)
    references public.bonds (id, campaign_id) on delete restrict;

comment on column public.import_session_items.status is
  'pending, valid, warning, error or removed (soft removal: removed_at/by/reason are set, error_code/message cleared).';
comment on column public.import_session_items.campaign_id is
  'Campaign of the item''s session (set by import_session_items_guard_write; immutable). Makes the bond FK same-campaign.';
comment on column public.import_session_items.created_bond_id is
  'Bond created from this item on confirmation. The only bond <-> import link (SAN-193). Not unique: all the rows of a pata share one bond; a bond belongs to one session (guard).';

drop index public.import_session_items_created_bond_idx;
create index import_session_items_created_bond_idx
  on public.import_session_items (created_bond_id) where created_bond_id is not null;

-- Sessions: rolled_back status, validated_by.
-- Old CHECKs go first: the backfills below would violate them.
alter table public.import_sessions
  drop constraint import_sessions_status_check,
  drop constraint import_sessions_validated_consistent,
  drop constraint import_sessions_confirmation_consistent,
  drop constraint import_sessions_rollback_consistent;

update public.import_sessions set status = 'rolled_back' where rolled_back_at is not null;

alter table public.import_sessions add column validated_by uuid
  references public.profiles (id) on delete restrict;
-- Old rows: the actor of the latest import.validate audit entry; else the confirmer (a confirmation
-- validates again) and finally the creator. Nothing is invented: every value is a person who acted
-- on the session.
update public.import_sessions s
set validated_by = coalesce(
  (select a.actor_user_id from public.audit_log a
   where a.entity_type = 'import_session' and a.entity_id = s.id::text and a.action = 'import.validate'
     and a.actor_user_id is not null
   order by a.created_at desc limit 1),
  s.confirmed_by,
  s.created_by)
where s.validated_at is not null;
create index import_sessions_validated_by_idx on public.import_sessions (validated_by);

alter table public.import_sessions
  add constraint import_sessions_status_check
    check (status in ('draft', 'validated', 'confirmed', 'rolled_back', 'cancelled', 'failed')),
  add constraint import_sessions_validated_consistent check (
    case
      when status = 'draft' then validated_at is null
      when status in ('validated', 'confirmed', 'rolled_back') then validated_at is not null
      else true
    end
    and (validated_at is null) = (validated_by is null)
  ),
  add constraint import_sessions_confirmation_consistent check (
    (status in ('confirmed', 'rolled_back')) = (confirmed_at is not null)
    and (confirmed_at is null) = (confirmed_by is null)
  ),
  add constraint import_sessions_rollback_consistent check (
    case
      when status = 'rolled_back' then rolled_back_at is not null and rolled_back_by is not null
        and rollback_reason is not null and btrim(rollback_reason) <> ''
      else rolled_back_at is null and rolled_back_by is null and rollback_reason is null
    end
  );

comment on column public.import_sessions.validated_by is
  'Who validated the session (set with validated_at; cleared when it goes back to draft) (SAN-193).';
comment on column public.import_sessions.failed_by is
  'Optional: who marked the session as failed. Null for failures caused by the system (SAN-193). '
  'No function writes failed today: the status is reserved for trusted server code (service role).';
comment on column public.import_sessions.status is
  'draft, validated, confirmed, rolled_back (functional rollback of a confirmed import), cancelled or failed.';
comment on column public.import_sessions.rolled_back_at is
  'Set with status = rolled_back once all the session''s bonds are annulled (SAN-47, SAN-193).';

alter table public.import_sessions enable trigger import_sessions_guard_write;
alter table public.import_session_items enable trigger import_session_items_guard_write;

-- ---------------------------------------------------------------------------
-- 2. Drop bonds.import_session_id (FK, unique key, index) and its guard
-- ---------------------------------------------------------------------------
drop trigger bonds_guard_write_import_session on public.bonds;
drop function public.bonds_guard_write_import_session();
drop index public.bonds_import_session_idx;
alter table public.bonds
  drop constraint bonds_import_session_fkey,
  drop constraint bonds_id_import_session_key,
  drop column import_session_id;

-- ---------------------------------------------------------------------------
-- 3. Write guards (latest definitions + SAN-193)
-- ---------------------------------------------------------------------------
create or replace function public.import_sessions_guard_write()
returns trigger
language plpgsql
set search_path = ''
as $$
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
    new.updated_at := now();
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
      new.updated_at := now();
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
    new.updated_at := now();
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

  new.updated_at := now();
  return new;
end;
$$;

create or replace function public.import_session_items_guard_write()
returns trigger
language plpgsql
set search_path = ''
as $$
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
    new.updated_at := now();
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

  new.updated_at := now();
  return new;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Functions (latest definitions; removed items read from status, bonds through the items)
-- ---------------------------------------------------------------------------
-- import_session_revalidate
create or replace function public.import_session_revalidate(p_session_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_session public.import_sessions;
  v_offset integer;
  v_digits integer;
  v_max integer;
  v_mode text;
begin
  select * into v_session from public.import_sessions where id = p_session_id;
  if not found then
    raise exception 'import session % not found', p_session_id using errcode = 'no_data_found';
  end if;
  select c.number_digits, c.associated_number_offset, c.max_number, c.associated_number_mode
  into v_digits, v_offset, v_max, v_mode
  from public.campaigns c where c.id = v_session.campaign_id;

  -- Back to pending: everything except parser errors (they can only be fixed by re-uploading).
  update public.import_session_items i
  set status = 'pending', error_code = null, error_message = null
  where i.import_session_id = p_session_id
    and i.status <> 'removed'
    and i.created_bond_id is null
    and (i.error_code is null or i.error_code not like 'parse\_%');

  -- Structural gaps.
  update public.import_session_items i
  set status = 'error', error_code = 'missing_type',
      error_message = 'The row does not say whether it is a simple bond or a pata.'
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null and i.item_type is null;

  update public.import_session_items i
  set status = 'error', error_code = 'missing_base_number',
      error_message = 'The row has no base number.'
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null and i.base_number is null;

  update public.import_session_items i
  set status = 'error', error_code = 'missing_barcode',
      error_message = 'Every row of a pata needs its barcode.'
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null
    and i.item_type = 'pata' and i.barcode is null;

  update public.import_session_items i
  set status = 'error', error_code = 'missing_group',
      error_message = 'Every row of a pata needs its grupo_pata.'
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null
    and i.item_type = 'pata' and i.group_key is null;

  -- Range: the base number and its associated number must fit the campaign.
  update public.import_session_items i
  set status = 'error', error_code = 'number_out_of_range',
      error_message = case
        when v_mode = 'circular' and i.base_number <= v_max then
          format('Number %s does not fit the campaign (circular mode: base numbers go up to %s).',
            public.bond_format_number(i.base_number, v_digits),
            public.bond_format_number((v_max::bigint + 1) / 2 - 1, v_digits))
        else
          format('Number %s does not fit the campaign (maximum %s).',
            public.bond_format_number(i.base_number, v_digits),
            public.bond_format_number(v_max, v_digits))
      end
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null
    and i.base_number is not null
    and (i.base_number > v_max
      or public.bond_associated_number(i.base_number, v_offset, v_max, v_mode) is null
      or public.bond_associated_number(i.base_number, v_offset, v_max, v_mode) > v_max);

  -- The same base number on two or more live rows of the session (SAN-100). It goes before the
  -- participating-number check, so number_conflict is left for a base number that only meets
  -- another row's associated number (or its own, when the offset is 0).
  update public.import_session_items i
  set status = 'error', error_code = 'duplicate_number',
      error_message = format('Base number %s is repeated in the import.',
        public.bond_format_number(i.base_number, v_digits))
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null and i.base_number is not null
    and exists (
      select 1 from public.import_session_items x
      where x.import_session_id = p_session_id and x.status <> 'removed'
        and x.created_bond_id is null and x.id <> i.id and x.base_number = i.base_number
    );

  -- Participating numbers repeated among the live rows of the session (base or associated).
  with numbers as (
    select i.id, i.base_number::bigint as n
    from public.import_session_items i
    where i.import_session_id = p_session_id and i.status <> 'removed'
      and i.created_bond_id is null and i.base_number is not null
    union all
    select i.id, public.bond_associated_number(i.base_number, v_offset, v_max, v_mode)
    from public.import_session_items i
    where i.import_session_id = p_session_id and i.status <> 'removed'
      and i.created_bond_id is null and i.base_number is not null
  ), repeated as (
    select id from numbers group by id, n having count(*) > 1
    union
    select n2.id
    from numbers n2
    join (
      select n from numbers group by n having count(distinct id) > 1
    ) d on d.n = n2.n
  )
  update public.import_session_items i
  set status = 'error', error_code = 'number_conflict',
      error_message = 'This number (or its associated number) is repeated in the import.'
  from repeated r
  where i.id = r.id and i.error_code is null;

  -- Participating numbers already held by a live bond of the campaign.
  update public.import_session_items i
  set status = 'error', error_code = 'number_in_use',
      error_message = format('Number %s is already used by a bond of this campaign.',
        public.bond_format_number((
          select min(n.number_value)
          from public.bond_numbers n
          where n.campaign_id = v_session.campaign_id and n.released_at is null
            and n.number_value in (
              i.base_number,
              public.bond_associated_number(i.base_number, v_offset, v_max, v_mode))
        ), v_digits))
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null and i.base_number is not null
    and exists (
      select 1 from public.bond_numbers n
      where n.campaign_id = v_session.campaign_id and n.released_at is null
        and n.number_value in (
          i.base_number,
          public.bond_associated_number(i.base_number, v_offset, v_max, v_mode))
    );

  -- Barcodes repeated among the live rows of the session.
  with repeated as (
    select i.id
    from public.import_session_items i
    join (
      select barcode
      from public.import_session_items x
      where x.import_session_id = p_session_id and x.status <> 'removed'
        and x.created_bond_id is null and x.barcode is not null
        and (x.error_code is null or x.error_code not like 'parse\_%')
      group by barcode
      having count(*) > 1
    ) d on d.barcode = i.barcode
    where i.import_session_id = p_session_id and i.status <> 'removed'
      and i.created_bond_id is null and i.error_code is null
  )
  update public.import_session_items i
  set status = 'error', error_code = 'duplicate_barcode',
      error_message = format('Barcode %s is repeated in the import.', i.barcode)
  from repeated r
  where i.id = r.id and i.error_code is null;

  -- Barcodes already held by a live bond or a live base number of the campaign.
  update public.import_session_items i
  set status = 'error', error_code = 'barcode_in_use',
      error_message = format('Barcode %s is already used in this campaign.', i.barcode)
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null and i.barcode is not null
    and (
      exists (
        select 1 from public.bonds b
        where b.campaign_id = v_session.campaign_id and b.barcode = i.barcode
          and (b.commercial_status <> 'annulled' or b.annulled_from_status is distinct from 'available')
      )
      or exists (
        select 1 from public.bond_numbers n
        where n.campaign_id = v_session.campaign_id and n.barcode = i.barcode
          and n.released_at is null
      )
    );

  -- The pata bond's code is the grupo_pata: it must not collide with another live code either.
  update public.import_session_items i
  set status = 'error', error_code = 'barcode_in_use',
      error_message = format('The pata code %s is already used in this campaign.', i.group_key)
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null
    and i.item_type = 'pata' and i.group_key is not null
    and (
      exists (
        select 1 from public.bonds b
        where b.campaign_id = v_session.campaign_id and b.barcode = i.group_key
          and (b.commercial_status <> 'annulled' or b.annulled_from_status is distinct from 'available')
      )
      or exists (
        select 1 from public.bond_numbers n
        where n.campaign_id = v_session.campaign_id and n.barcode = i.group_key
          and n.released_at is null
      )
    );

  update public.import_session_items i
  set status = 'error', error_code = 'duplicate_barcode',
      error_message = format('The pata code %s is also used as a row barcode in this import.', i.group_key)
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null
    and i.item_type = 'pata' and i.group_key is not null
    and exists (
      select 1 from public.import_session_items x
      where x.import_session_id = p_session_id and x.status <> 'removed'
        and x.barcode = i.group_key
        and (x.error_code is null or x.error_code not like 'parse\_%')
    );

  -- Whatever survived is valid.
  update public.import_session_items i
  set status = 'valid'
  where i.import_session_id = p_session_id and i.status <> 'removed'
    and i.created_bond_id is null and i.error_code is null;
end;
$$;

-- import_session_check_groups
create or replace function public.import_session_check_groups(p_session_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update public.import_session_items i
  set status = 'error', error_code = 'incomplete_pata',
      error_message = format('A pata needs at least %s rows (this group has %s).', 2, g.items)
  from (
    select i2.id, i2.group_key, count(*) over (partition by i2.group_key) as items
    from public.import_session_items i2
    where i2.import_session_id = p_session_id and i2.status <> 'removed'
      and i2.item_type = 'pata' and i2.group_key is not null
  ) g
  where i.id = g.id and g.items < 2 and i.error_code is null;
$$;

-- import_session_summary
create or replace function public.import_session_summary(p_session_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_session public.import_sessions;
  v_offset integer;
  v_max integer;
  v_mode text;
  v_summary jsonb;
begin
  if public.current_profile_id() is null
    or not (public.has_permission('bond.import') or public.has_permission('bond.scan')) then
    raise exception 'permission denied: bond.import or bond.scan is required'
      using errcode = 'insufficient_privilege';
  end if;
  select * into v_session from public.import_sessions where id = p_session_id;
  if not found then
    raise exception 'import session % not found', p_session_id using errcode = 'no_data_found';
  end if;
  select c.associated_number_offset, c.max_number, c.associated_number_mode
  into v_offset, v_max, v_mode
  from public.campaigns c where c.id = v_session.campaign_id;

  select jsonb_build_object(
    'session_id', v_session.id,
    'campaign_id', v_session.campaign_id,
    'source_type', v_session.source_type,
    'file_name', v_session.file_name,
    'status', v_session.status,
    'items', count(*),
    'live_items', count(*) filter (where i.status <> 'removed'),
    'removed_items', count(*) filter (where i.status = 'removed'),
    'simple_items', count(*) filter (where i.status <> 'removed' and i.item_type = 'simple'),
    'pata_rows', count(*) filter (where i.status <> 'removed' and i.item_type = 'pata'),
    'pata_groups', count(distinct i.group_key) filter (where i.status <> 'removed' and i.item_type = 'pata'),
    'errors', count(*) filter (where i.status = 'error'),
    'warnings', count(*) filter (where i.status = 'warning'),
    'pending', count(*) filter (where i.status = 'pending'),
    'duplicates', count(*) filter (
      where i.status = 'error'
        and i.error_code in ('duplicate_number', 'number_conflict', 'duplicate_barcode',
                             'number_in_use', 'barcode_in_use')
    ),
    'valid', (
      count(*) filter (where i.status <> 'removed') > 0
      and count(*) filter (where i.status in ('pending', 'error')) = 0
    )
  ) into v_summary
  from public.import_session_items i
  where i.import_session_id = p_session_id;

  v_summary := v_summary || jsonb_build_object(
    'base_numbers', (
      select count(distinct i.base_number)
      from public.import_session_items i
      where i.import_session_id = p_session_id and i.status <> 'removed' and i.base_number is not null
    ),
    'participating_numbers', (
      select count(distinct n)
      from (
        select i.base_number::bigint as n
        from public.import_session_items i
        where i.import_session_id = p_session_id and i.status <> 'removed' and i.base_number is not null
        union
        select public.bond_associated_number(i.base_number, v_offset, v_max, v_mode)
        from public.import_session_items i
        where i.import_session_id = p_session_id and i.status <> 'removed' and i.base_number is not null
      ) q
    )
  );
  return v_summary;
end;
$$;

-- import_session_confirm
create or replace function public.import_session_confirm(p_session_id uuid, p_request_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid;
  v_session public.import_sessions;
  v_campaign public.campaigns;
  v_item record;
  v_group record;
  v_bond public.bonds;
  v_base_id uuid;
  v_bonds integer := 0;
  v_numbers integer := 0;
  v_summary jsonb;
begin
  select * into v_session from public.import_sessions where id = p_session_id for update;
  if not found then raise exception 'import session % not found', p_session_id using errcode = 'no_data_found'; end if;
  v_actor := public.import_require_actor(public.import_session_permission(v_session.source_type));
  if v_session.status <> 'validated' then
    raise exception 'only a validated import session can be confirmed (status: %)', v_session.status
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  v_campaign := public.bond_lock_campaign(v_session.campaign_id);
  -- Validation is a preview, not a reservation: calculate it again while holding the session lock.
  perform public.import_session_revalidate(p_session_id);
  perform public.import_session_check_groups(p_session_id);
  if not (public.import_session_summary(p_session_id) ->> 'valid')::boolean then
    return public.import_session_reject_confirmation(v_actor, p_session_id, p_request_id);
  end if;
  -- Revalidation rewrites item statuses. Its write guard deliberately moves the session back to
  -- draft, so return it to validated only after the fresh preview is clean; item-to-bond links
  -- are permitted exclusively in that state.
  update public.import_sessions set status = 'validated', validated_by = v_actor where id = p_session_id;

  -- A concurrent confirmation of overlapping numbers/codes can commit between the revalidation
  -- above and these inserts: the unique indexes then raise 23505. Roll back this block only and
  -- report the session as stale (revalidated, back to draft) instead of a raw error.
  begin
  -- Simple rows create one printed simple bond each.
  for v_item in select * from public.import_session_items
    where import_session_id = p_session_id and status <> 'removed' and item_type = 'simple'
    order by row_number for update
  loop
    insert into public.bonds (campaign_id, kind, origin, barcode, commercial_status,
      commercial_unit_count, total_value, created_by)
    values (v_campaign.id, 'simple', 'printed', v_item.barcode, 'available', 1,
      v_campaign.simple_bond_value, v_actor) returning * into v_bond;
    insert into public.bond_numbers (campaign_id, bond_id, number_value, number_kind)
    values (v_campaign.id, v_bond.id, v_item.base_number, 'base') returning id into v_base_id;
    insert into public.bond_numbers (campaign_id, bond_id, number_value, number_kind, source_base_number_id)
    values (v_campaign.id, v_bond.id, public.bond_associated_number(
        v_item.base_number, v_campaign.associated_number_offset, v_campaign.max_number,
        v_campaign.associated_number_mode),
      'associated', v_base_id);
    update public.import_session_items set created_bond_id = v_bond.id where id = v_item.id;
    perform public.import_audit_bond_create(v_actor, v_bond, p_session_id, p_request_id);
    v_bonds := v_bonds + 1;
    v_numbers := v_numbers + 2;
  end loop;

  -- Each grupo_pata is one printed pata; row barcodes live on its base numbers.
  for v_group in select group_key, count(*)::integer as units
    from public.import_session_items where import_session_id = p_session_id and status <> 'removed'
      and item_type = 'pata' group by group_key order by group_key
  loop
    insert into public.bonds (campaign_id, kind, origin, barcode, commercial_status,
      commercial_unit_count, total_value, created_by)
    values (v_campaign.id, 'pata', 'printed', v_group.group_key, 'available', v_group.units,
      v_campaign.simple_bond_value * v_group.units, v_actor) returning * into v_bond;
    for v_item in select * from public.import_session_items
      where import_session_id = p_session_id and status <> 'removed' and group_key = v_group.group_key
      order by row_number
    loop
      insert into public.bond_numbers (campaign_id, bond_id, number_value, number_kind, barcode)
      values (v_campaign.id, v_bond.id, v_item.base_number, 'base', v_item.barcode) returning id into v_base_id;
      insert into public.bond_numbers (campaign_id, bond_id, number_value, number_kind, source_base_number_id)
      values (v_campaign.id, v_bond.id, public.bond_associated_number(
        v_item.base_number, v_campaign.associated_number_offset, v_campaign.max_number,
        v_campaign.associated_number_mode),
        'associated', v_base_id);
      update public.import_session_items set created_bond_id = v_bond.id where id = v_item.id;
      v_numbers := v_numbers + 2;
    end loop;
    perform public.import_audit_bond_create(v_actor, v_bond, p_session_id, p_request_id);
    v_bonds := v_bonds + 1;
  end loop;
  update public.import_sessions set status = 'confirmed', confirmed_by = v_actor where id = p_session_id;
  exception when unique_violation then
    perform public.import_session_revalidate(p_session_id);
    return public.import_session_reject_confirmation(v_actor, p_session_id, p_request_id);
  end;

  v_summary := public.import_session_summary(p_session_id);
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, request_id)
  values (v_actor, 'import.confirm', 'import_session', p_session_id::text,
    jsonb_build_object('status', 'confirmed', 'source_type', v_session.source_type,
      'file_name', v_session.file_name, 'bonds_created', v_bonds, 'numbers_created', v_numbers,
      'summary', v_summary),
    p_request_id);
  return v_summary
    || jsonb_build_object('confirmed', true, 'bonds_created', v_bonds, 'numbers_created', v_numbers);
end;
$$;

-- import_session_rollback
create or replace function public.import_session_rollback(p_session_id uuid, p_reason text, p_request_id text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := public.import_require_actor('bond.annul');
  v_session public.import_sessions;
  v_reason text := nullif(btrim(p_reason), '');
  v_count integer;
  v_bond record;
  v_ids uuid[];
  v_skipped integer;
begin
  if v_reason is null then raise exception 'a rollback reason is required' using errcode = 'invalid_parameter_value'; end if;
  select * into v_session from public.import_sessions where id = p_session_id for update;
  if not found then raise exception 'import session % not found', p_session_id using errcode = 'no_data_found'; end if;
  if v_session.status <> 'confirmed' then
    raise exception 'import session % cannot be rolled back', p_session_id using errcode = 'object_not_in_prerequisite_state';
  end if;
  -- Like bond_annul: imported bonds can only be annulled while the campaign is draft or active.
  perform public.bond_lock_campaign(v_session.campaign_id);
  -- The session's bonds are the distinct bonds of its items (a pata's rows share one bond).
  perform 1 from public.bonds b
  where b.id in (select i.created_bond_id from public.import_session_items i
    where i.import_session_id = p_session_id and i.created_bond_id is not null)
  order by b.id for update;
  -- Bonds already annulled (by hand) are skipped as they are: their own bond.annul entry, reason,
  -- author and numbers stay untouched (a bond annulled from sold keeps its numbers held). Any
  -- other unavailable status, or an active manual grouping, blocks the whole rollback.
  select count(*) into v_count from public.bonds b
  where b.id in (select i.created_bond_id from public.import_session_items i
      where i.import_session_id = p_session_id and i.created_bond_id is not null)
    and (b.commercial_status not in ('available', 'annulled') or exists (
      select 1 from public.bond_groups g where (g.member_bond_id = b.id or g.pata_bond_id = b.id)
        and g.ungrouped_at is null));
  if v_count > 0 then raise exception 'import session % has % bond(s) that cannot be rolled back', p_session_id, v_count
    using errcode = 'object_not_in_prerequisite_state'; end if;
  select coalesce(array_agg(b.id order by b.id), '{}') into v_ids
  from public.bonds b
  where b.id in (select i.created_bond_id from public.import_session_items i
      where i.import_session_id = p_session_id and i.created_bond_id is not null)
    and b.commercial_status = 'available';
  select count(*) into v_skipped
  from public.bonds b
  where b.id in (select i.created_bond_id from public.import_session_items i
      where i.import_session_id = p_session_id and i.created_bond_id is not null)
    and b.commercial_status = 'annulled';
  -- One bond.annul entry per annulled bond (same shape as bond_annul), snapshotted before the release.
  for v_bond in
    select b.id, public.bond_audit_snapshot(b) -> 'numbers' as numbers
    from public.bonds b where b.id = any (v_ids) order by b.id
  loop
    insert into public.audit_log
      (actor_user_id, action, entity_type, entity_id, old_value, new_value, reason, request_id)
    values (v_actor, 'bond.annul', 'bond', v_bond.id::text,
      jsonb_build_object('commercial_status', 'available', 'numbers', v_bond.numbers),
      jsonb_build_object('commercial_status', 'annulled', 'numbers', '[]'::jsonb,
        'released_numbers', v_bond.numbers, 'import_session_id', p_session_id),
      v_reason, p_request_id);
  end loop;
  update public.bonds set commercial_status = 'annulled', annulled_by = v_actor, annul_reason = v_reason
  where id = any (v_ids);
  update public.bond_numbers set released_at = now(), released_by = v_actor
  where bond_id = any (v_ids) and released_at is null;
  update public.import_sessions
  set status = 'rolled_back', rolled_back_by = v_actor, rollback_reason = v_reason
  where id = p_session_id;
  insert into public.audit_log (actor_user_id, action, entity_type, entity_id, new_value, reason, request_id)
  values (v_actor, 'import.rollback', 'import_session', p_session_id::text,
    jsonb_build_object('status', 'rolled_back',
      'bonds_annulled', cardinality(v_ids), 'bonds_skipped', v_skipped), v_reason, p_request_id);
end;
$$;

-- import_session_remove_item
create or replace function public.import_session_remove_item(
  p_item_id uuid,
  p_reason text default null,
  p_request_id text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_actor uuid;
  v_item public.import_session_items;
  v_before jsonb;
  v_session public.import_sessions;
  v_session_id uuid;
begin
  select import_session_id into v_session_id from public.import_session_items where id = p_item_id;
  if not found then
    raise exception 'import session item % not found', p_item_id using errcode = 'no_data_found';
  end if;
  v_session := public.import_lock_session(v_session_id);
  select * into v_item from public.import_session_items where id = p_item_id for update;
  v_actor := public.import_require_actor(public.import_session_permission(v_session.source_type));

  if v_item.status = 'removed' then
    raise exception 'import session item % was already removed', p_item_id
      using errcode = 'object_not_in_prerequisite_state';
  end if;
  if v_item.created_bond_id is not null then
    raise exception 'import session item % is linked to a bond and cannot be removed', p_item_id
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  v_before := to_jsonb(v_item);

  update public.import_session_items
  set status = 'removed', error_code = null, error_message = null,
    removed_by = v_actor, remove_reason = nullif(btrim(p_reason), '')
  where id = p_item_id
  returning * into v_item;

  perform public.import_session_revalidate(v_session.id);

  insert into public.audit_log
    (actor_user_id, action, entity_type, entity_id, old_value, new_value, reason, request_id)
  values (
    v_actor, 'import.remove_item', 'import_session', v_session.id::text,
    v_before - 'removed_at' - 'removed_by' - 'remove_reason',
    jsonb_build_object('item_id', p_item_id, 'row_number', v_item.row_number),
    nullif(btrim(p_reason), ''), p_request_id
  );

  return public.import_session_summary(v_session.id);
end;
$$;

-- import_session_validate
create or replace function public.import_session_validate(
  p_session_id uuid,
  p_request_id text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_actor uuid;
  v_session public.import_sessions;
  v_summary jsonb;
  v_validated boolean := false;
begin
  v_session := public.import_lock_session(p_session_id);
  v_actor := public.import_require_actor(public.import_session_permission(v_session.source_type));

  if v_session.status = 'validated' then
    return public.import_session_summary(p_session_id);
  end if;

  perform public.import_session_revalidate(p_session_id);
  perform public.import_session_check_groups(p_session_id);
  v_summary := public.import_session_summary(p_session_id);

  if (v_summary ->> 'valid')::boolean then
    update public.import_sessions
    set status = 'validated', validated_by = v_actor
    where id = p_session_id;
    v_validated := true;
    v_summary := public.import_session_summary(p_session_id);

    insert into public.audit_log
      (actor_user_id, action, entity_type, entity_id, new_value, request_id)
    values (
      v_actor, 'import.validate', 'import_session', p_session_id::text, v_summary, p_request_id
    );
  end if;

  return v_summary || jsonb_build_object('validated', v_validated);
end;
$$;

-- import_session_update_item
create or replace function public.import_session_update_item(
  p_item_id uuid,
  p_item_type text,
  p_group_key text,
  p_base_number integer,
  p_barcode text,
  p_request_id text default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_actor uuid;
  v_item public.import_session_items;
  v_session public.import_sessions;
  v_session_id uuid;
  v_type text := nullif(btrim(p_item_type), '');
  v_group text := nullif(btrim(p_group_key), '');
  v_barcode text := nullif(btrim(p_barcode), '');
  v_before jsonb;
  v_after jsonb;
  v_check record;
begin
  select import_session_id into v_session_id from public.import_session_items where id = p_item_id;
  if not found then
    raise exception 'import session item % not found', p_item_id using errcode = 'no_data_found';
  end if;
  -- Locks the session and rejects one that is no longer draft or validated (55000).
  v_session := public.import_lock_session(v_session_id);
  select * into v_item from public.import_session_items where id = p_item_id for update;
  v_actor := public.import_require_actor(public.import_session_permission(v_session.source_type));

  if v_item.status = 'removed' then
    raise exception 'import session item % was removed and cannot be changed', p_item_id
      using errcode = 'object_not_in_prerequisite_state';
  end if;

  -- Malformed input is a client bug (same rules as import_session_add_items).
  if v_type is not null and v_type not in ('simple', 'pata') then
    raise exception 'item_type must be simple or pata' using errcode = 'invalid_parameter_value';
  end if;
  if v_type = 'pata' and v_group is null then
    raise exception 'a pata row needs its grupo_pata' using errcode = 'invalid_parameter_value';
  end if;
  if v_type is distinct from 'pata' and v_group is not null then
    raise exception 'only a pata row can have a grupo_pata' using errcode = 'invalid_parameter_value';
  end if;
  if p_base_number < 0 then
    raise exception 'base_number must be a non-negative integer' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(coalesce(v_barcode, '')) > 200 or char_length(coalesce(v_group, '')) > 200 then
    raise exception 'barcode and grupo_pata are limited to 200 characters' using errcode = 'invalid_parameter_value';
  end if;

  v_before := jsonb_build_object('item_type', v_item.item_type, 'group_key', v_item.group_key,
    'base_number', v_item.base_number, 'barcode', v_item.barcode,
    'status', v_item.status, 'error_code', v_item.error_code);
  v_after := jsonb_build_object('item_type', v_type, 'group_key', v_group,
    'base_number', p_base_number, 'barcode', v_barcode);

  -- The typed values replace the parsed ones, so the old parser error goes away, but the campaign's
  -- barcode rule is applied again: a code that does not match its number stays a parse_* error
  -- (revalidation keeps those), so it can never be confirmed.
  select * into v_check from public.import_check_code(v_session.campaign_id, v_barcode, p_base_number);
  update public.import_session_items
  set item_type = v_type, group_key = v_group, base_number = p_base_number, barcode = v_barcode,
      status = case when v_check.error_code is null then 'pending' else 'error' end,
      error_code = v_check.error_code, error_message = v_check.error_message
  where id = p_item_id;

  perform public.import_session_revalidate(v_session.id);

  insert into public.audit_log
    (actor_user_id, action, entity_type, entity_id, old_value, new_value, request_id)
  values (
    v_actor, 'import.update_item', 'import_session', v_session.id::text,
    v_before || jsonb_build_object('item_id', p_item_id, 'row_number', v_item.row_number),
    v_after || jsonb_build_object('item_id', p_item_id, 'row_number', v_item.row_number),
    p_request_id
  );

  return public.import_session_summary(v_session.id);
end;
$$;

-- create or replace keeps the privileges; stated again for review.
revoke all on function public.import_sessions_guard_write() from public, anon, authenticated, service_role;
revoke all on function public.import_session_items_guard_write() from public, anon, authenticated, service_role;
revoke all on function public.import_session_revalidate(uuid) from public, anon, authenticated, service_role;
revoke all on function public.import_session_check_groups(uuid) from public, anon, authenticated, service_role;
revoke all on function public.import_session_summary(uuid) from public, anon, authenticated, service_role;
revoke all on function public.import_session_confirm(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.import_session_rollback(uuid, text, text) from public, anon, authenticated, service_role;
revoke all on function public.import_session_remove_item(uuid, text, text) from public, anon, authenticated, service_role;
revoke all on function public.import_session_validate(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.import_session_update_item(uuid, text, text, integer, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.import_session_summary(uuid) to authenticated;
grant execute on function public.import_session_confirm(uuid, text) to authenticated;
grant execute on function public.import_session_rollback(uuid, text, text) to authenticated;
grant execute on function public.import_session_remove_item(uuid, text, text) to authenticated;
grant execute on function public.import_session_validate(uuid, text) to authenticated;
grant execute on function public.import_session_update_item(uuid, text, text, integer, text, text) to authenticated;
