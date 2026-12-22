import { createClient } from '@supabase/supabase-js';
import { ensureUser, retryOnSchemaCache } from '../../scripts/seed-admin';
import { USERS } from './data';
import { assertLocalTutorialEnv } from './guard';

/** The users of the tutorials (one per role) on a freshly reset local database. */
async function main() {
	const { supabaseUrl, serviceRoleKey } = assertLocalTutorialEnv();
	const client = createClient(supabaseUrl, serviceRoleKey, {
		auth: { autoRefreshToken: false, persistSession: false }
	});
	for (const user of Object.values(USERS))
		await retryOnSchemaCache(() => ensureUser(client, user, 'seed-tutorial'));
}

main().catch((err) => {
	console.error('tutorial: seeding failed:', err);
	process.exit(1);
});
