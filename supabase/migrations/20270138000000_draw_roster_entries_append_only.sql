-- SAN-192: draw_roster_entries is append-only and its snapshots have a checked shape.
--
-- Entries are historical evidence: regenerating a roster creates a NEW roster and marks the
-- previous one `superseded`; entries are never updated or deleted. Hence:
--   * `updated_at` is dropped (this table is an exception to the "updated_at on mutable tables"
--     convention; it does not get set_updated_at either);
--   * the write guard only runs on INSERT, and a new trigger rejects any UPDATE (23001);
--   * the existing DELETE/TRUNCATE guards are kept;
--   * the API roles keep SELECT only (explicit revoke of UPDATE/DELETE/TRUNCATE).

-- 1. Guard: INSERT only, no updated_at.
create or replace function public.draw_roster_entries_guard_write() returns trigger
language plpgsql set search_path = '' as $$
declare v_status text; v_campaign uuid;
begin
  select r.status,d.campaign_id into v_status,v_campaign
    from public.draw_rosters r join public.draws d on d.id = r.draw_id
    where r.id = new.draw_roster_id for share of r;
  if v_status is not null and v_status <> 'generated' then
    raise exception 'entries require a generated roster' using errcode = '55000';
  end if;
  if v_campaign is not null and not exists (
    select 1 from public.bond_numbers n join public.bonds b on b.id = n.bond_id
    where n.id = new.bond_number_id and b.id = new.bond_id
      and n.campaign_id = v_campaign and b.campaign_id = v_campaign
      and n.number_value = new.number_value
  ) then raise exception 'entry number and bond must match the draw campaign' using errcode = '23514'; end if;
  return new;
end; $$;

drop trigger draw_roster_entries_guard_write on public.draw_roster_entries;
create trigger draw_roster_entries_guard_write before insert on public.draw_roster_entries
  for each row execute function public.draw_roster_entries_guard_write();

-- 2. UPDATE is forbidden for everyone, including the table owner.
create function public.draw_roster_entries_forbid_update() returns trigger
language plpgsql set search_path = '' as $$
begin raise exception 'draw roster entries are append-only' using errcode = '23001'; end; $$;
create trigger draw_roster_entries_forbid_update before update on public.draw_roster_entries
  for each row execute function public.draw_roster_entries_forbid_update();
revoke all on function public.draw_roster_entries_forbid_update() from public,anon,authenticated,service_role;

-- 3. No updated_at.
alter table public.draw_roster_entries drop column updated_at;

-- 4. Explicit grants: SELECT only.
revoke insert, update, delete, truncate on table public.draw_roster_entries from anon, authenticated, service_role;

-- 5. Snapshot shape. Keys are mandatory (a number without buyer/collector carries them as JSON
-- null; `{}` is invalid), every value is a string or null, and ids look like uuids. Extra keys
-- are tolerated so future additions are not blocked. Inline CHECKs (no helper function) so
-- no role needs EXECUTE on a validator.
-- Pre-check with the SAME predicates as the CHECKs below, so a bad legacy row gets a clear
-- message instead of a generic VALIDATE failure.
do $$
declare v_buyer bigint; v_collector bigint;
begin
  select count(*) into v_buyer from public.draw_roster_entries e
  where not (
      jsonb_typeof(e.buyer_snapshot) = 'object'
      and e.buyer_snapshot ?& array['id','first_name','last_name','business_name','document_number','tax_id']
      and jsonb_typeof(e.buyer_snapshot->'id') in ('string','null')
      and jsonb_typeof(e.buyer_snapshot->'first_name') in ('string','null')
      and jsonb_typeof(e.buyer_snapshot->'last_name') in ('string','null')
      and jsonb_typeof(e.buyer_snapshot->'business_name') in ('string','null')
      and jsonb_typeof(e.buyer_snapshot->'document_number') in ('string','null')
      and jsonb_typeof(e.buyer_snapshot->'tax_id') in ('string','null')
      and coalesce(e.buyer_snapshot->>'id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', true)
  );
  select count(*) into v_collector from public.draw_roster_entries e
  where not (
      jsonb_typeof(e.collector_snapshot) = 'object'
      and e.collector_snapshot ?& array['id','display_name','user_profile_id']
      and jsonb_typeof(e.collector_snapshot->'id') in ('string','null')
      and jsonb_typeof(e.collector_snapshot->'display_name') in ('string','null')
      and jsonb_typeof(e.collector_snapshot->'user_profile_id') in ('string','null')
      and coalesce(e.collector_snapshot->>'id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', true)
      and coalesce(e.collector_snapshot->>'user_profile_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', true)
  );
  if v_buyer > 0 or v_collector > 0 then
    raise exception 'SAN-192: % rows with a malformed buyer_snapshot and % with a malformed collector_snapshot in draw_roster_entries; fix them before applying this migration', v_buyer, v_collector;
  end if;
end $$;

alter table public.draw_roster_entries
  add constraint draw_roster_entries_buyer_snapshot_shape check (
    jsonb_typeof(buyer_snapshot) = 'object'
    and buyer_snapshot ?& array['id','first_name','last_name','business_name','document_number','tax_id']
    and jsonb_typeof(buyer_snapshot->'id') in ('string','null')
    and jsonb_typeof(buyer_snapshot->'first_name') in ('string','null')
    and jsonb_typeof(buyer_snapshot->'last_name') in ('string','null')
    and jsonb_typeof(buyer_snapshot->'business_name') in ('string','null')
    and jsonb_typeof(buyer_snapshot->'document_number') in ('string','null')
    and jsonb_typeof(buyer_snapshot->'tax_id') in ('string','null')
    and coalesce(buyer_snapshot->>'id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', true)
  ) not valid,
  add constraint draw_roster_entries_collector_snapshot_shape check (
    jsonb_typeof(collector_snapshot) = 'object'
    and collector_snapshot ?& array['id','display_name','user_profile_id']
    and jsonb_typeof(collector_snapshot->'id') in ('string','null')
    and jsonb_typeof(collector_snapshot->'display_name') in ('string','null')
    and jsonb_typeof(collector_snapshot->'user_profile_id') in ('string','null')
    and coalesce(collector_snapshot->>'id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', true)
    and coalesce(collector_snapshot->>'user_profile_id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$', true)
  ) not valid;

alter table public.draw_roster_entries validate constraint draw_roster_entries_buyer_snapshot_shape;
alter table public.draw_roster_entries validate constraint draw_roster_entries_collector_snapshot_shape;
