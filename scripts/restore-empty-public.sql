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
-- (session_replication_role is local to it). Never run this against production.
set local session_replication_role = replica;

do $$
begin
  execute (
    select 'truncate ' || string_agg(format('%I.%I', schemaname, tablename), ', ') || ' cascade'
    from pg_tables
    where schemaname = 'public'
  );
end
$$;
