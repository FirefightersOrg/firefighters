#!/usr/bin/env bash
# SAN-218: checks migration 20270164000000 against legacy-shaped payments (confirmed, pending in a settlement,
# annulled, adjusted, a collector draft, and a payment of a closed campaign). Resets the slot database to the
# migration just before it, inserts the rows inside a transaction, applies the migration file, asserts counts and
# sums, prints a report and rolls everything back.
# Leaves the database at the previous migration: run `pnpm db:reset` afterwards.
# Usage: pnpm db:slot scripts/verify-san-218-migration.sh   (takes the DB lock and a slot)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
migration="$root/supabase/migrations/20270164000000_legacy_payment_backfill.sql"
checks="$root/scripts/verify-san-218-migration.sql"
previous=$(ls "$root/supabase/migrations" | sed -n 's/^\([0-9]\{14\}\)_.*\.sql$/\1/p' | sort | awk '$1 < "20270164000000"' | tail -1)
project_id=$(sed -n 's/^project_id *= *"\(.*\)"/\1/p' "$root/supabase/config.toml" | head -1)
container=${SUPABASE_DB_CONTAINER:-supabase_db_$project_id}

"$root/scripts/supabase-cli.sh" db reset --version "$previous"
"$root/scripts/db-wait-ready.sh"

{
	sed '/^-- MIGRATION$/,$d' "$checks"
	cat "$migration"
	sed '1,/^-- MIGRATION$/d' "$checks"
} | docker exec -i "$container" psql -U postgres -d postgres -v ON_ERROR_STOP=1 2>&1
echo "SAN-218 migration check passed against $previous (rolled back)."
