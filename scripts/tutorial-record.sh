#!/usr/bin/env bash
# Records the tutorial videos (SAN-240, docs/tutorial-videos.md): DELETES the local database, creates
# one user per role and runs tests/tutorial/*.tutorial.ts in order with video.
# Usage: pnpm tutorial:record   (takes a DB slot through scripts/with-db-lock.sh)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

# Without a slot (DB_SLOTS=1) nothing is exported: read .env, never overriding the shell.
if [ -z "${SUPABASE_SLOT:-}" ] && [ -f .env ]; then
	while IFS='=' read -r key value; do
		case "$key" in
		APP_ENV | PUBLIC_SUPABASE_URL | PUBLIC_SUPABASE_ANON_KEY | SUPABASE_SERVICE_ROLE_KEY)
			value=${value%$'\r'}
			value=${value#[\"\']}
			value=${value%[\"\']}
			[ -n "${!key:-}" ] || export "$key=$value"
			;;
		esac
	done <.env
fi

# Both checks run before anything destructive.
command -v "${FFMPEG:-ffmpeg}" >/dev/null 2>&1 || {
	echo "tutorial: ffmpeg is required (macOS: brew install ffmpeg; Debian: apt install ffmpeg)" >&2
	exit 1
}
pnpm exec tsx tests/tutorial/guard.ts
scripts/db-reset.sh
pnpm exec tsx tests/tutorial/seed.ts
pnpm exec playwright test --config playwright.tutorial.config.ts "$@"
