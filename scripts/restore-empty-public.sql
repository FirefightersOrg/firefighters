-- Empties every table of the public schema before loading a data-only export (runbook step 3 in
-- docs/backup-operations.md). Run it in the same transaction as the load:
--
--   psql "$NEW_DATABASE_URL" -v ON_ERROR_STOP=1 -X --single-transaction \
--     -f scripts/restore-empty-public.sql -f data.sql
--
-- The migrations seed some public rows (roles, permissions, role_permissions, movement_settings and
-- the legacy backfill row of audit_log), and the export brings them back with their original ids.
-- Emptying the whole schema, instead of a list of tables, keeps working when a new migration seeds
-- another table. The forbid-truncate triggers are skipped only inside this transaction
-- (session_replication_role is local to it). Never run this against production: as a safety stop it refuses
-- to run when public.campaigns has rows. A freshly migrated project has none (the migrations only insert
-- campaigns from functions), so a wrong $NEW_DATABASE_URL fails and rolls back instead of emptying real data.
set local session_replication_role = replica;

do $$
declare v_sql text;
begin
  if exists (select 1 from public.campaigns) then
    raise exception 'restore-empty-public: public.campaigns has rows; run this only on a freshly migrated project';
  end if;
  select 'truncate ' || string_agg(format('%I.%I', schemaname, tablename), ', ') || ' cascade'
    into v_sql
    from pg_tables
    where schemaname = 'public';
  if v_sql is null then
    raise exception 'restore-empty-public: the public schema has no tables; run supabase db push first';
  end if;
  execute v_sql;
end
$$;
