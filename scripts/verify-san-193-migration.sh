#!/usr/bin/env bash
# SAN-193: checks migration 20270141000000 against legacy-style import rows.
# Resets the slot database to the last migration before it (20270135000000), inserts legacy rows
# inside a transaction, applies the migration file, asserts the result and rolls everything back.
# Leaves the database at 20270135000000: run `pnpm db:reset` afterwards.
# Usage: pnpm db:slot scripts/verify-san-193-migration.sh   (takes the DB lock and a slot)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
migration="$root/supabase/migrations/20270141000000_import_session_states.sql"
checks="$root/scripts/verify-san-193-migration.sql"
project_id=$(sed -n 's/^project_id *= *"\(.*\)"/\1/p' "$root/supabase/config.toml" | head -1)
container=${SUPABASE_DB_CONTAINER:-supabase_db_$project_id}

"$root/scripts/supabase-cli.sh" db reset --version 20270135000000
"$root/scripts/db-wait-ready.sh"

# psql reads stdin, so the migration file is spliced in at the marker.
{
	sed '/^-- MIGRATION$/,$d' "$checks"
	cat "$migration"
	sed '1,/^-- MIGRATION$/d' "$checks"
} | docker exec -i "$container" psql -U postgres -d postgres -v ON_ERROR_STOP=1
echo "SAN-193 migration check passed (rolled back)."
