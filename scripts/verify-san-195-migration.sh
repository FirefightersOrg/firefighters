#!/usr/bin/env bash
# SAN-195: checks migration 20270143000000 against legacy-style sale rows.
# Resets the slot database to the migration just before it (20270135000000, the last one on main
# when this was written), inserts legacy rows inside a transaction, applies the migration file,
# asserts the result and rolls everything back. Also asserts the pre-check raises a clear message
# for a `corrected` sale and for a marked non-active sale.
# Leaves the database at 20270135000000: run `pnpm db:reset` afterwards.
# Usage: pnpm db:slot scripts/verify-san-195-migration.sh   (takes the DB lock and a slot)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
migration="$root/supabase/migrations/20270143000000_sale_status_cleanup.sql"
checks="$root/scripts/verify-san-195-migration.sql"
project_id=$(sed -n 's/^project_id *= *"\(.*\)"/\1/p' "$root/supabase/config.toml" | head -1)
container=${SUPABASE_DB_CONTAINER:-supabase_db_$project_id}

"$root/scripts/supabase-cli.sh" db reset --version 20270135000000
"$root/scripts/db-wait-ready.sh"

run() {
	# psql reads stdin, so the migration file is spliced in at the marker.
	{
		sed '/^-- MIGRATION$/,$d' "$checks"
		cat "$migration"
		sed '1,/^-- MIGRATION$/d' "$checks"
	} | docker exec -i "$container" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -v "scenario=$1" 2>&1
}

run ok
echo "scenario ok passed (rolled back)."

expect_failure() {
	if out=$(run "$1"); then
		echo "FAIL: scenario $1 should have been refused" >&2
		exit 1
	fi
	echo "$out" | grep -q "$2" || {
		echo "FAIL: scenario $1 did not raise the expected message ($2):" >&2
		echo "$out" >&2
		exit 1
	}
	echo "scenario $1 refused as expected: $(echo "$out" | grep -m1 "SAN-195:")"
}
expect_failure corrected "SAN-195: 1 sale(s) have status 'corrected'"
expect_failure marked_non_active "SAN-195: 1 non-active sale(s) carry an uncollectible mark"
echo "SAN-195 migration check passed (rolled back)."
