import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { resolveSeedConfig } from '../../scripts/seed-admin';

/**
 * Recording a tutorial RESETS the database, so it runs only against a local one: `APP_ENV=local`
 * set explicitly AND a localhost Supabase URL (`resolveSeedConfig` rejects a non-local URL under
 * `APP_ENV=local`, the same rule `seed:admin` follows).
 */
export function assertLocalTutorialEnv(env: Record<string, string | undefined> = process.env) {
	if (env.APP_ENV?.trim() !== 'local')
		throw new Error(
			`tutorial: refusing to run, APP_ENV must be 'local' (APP_ENV=${env.APP_ENV ?? '<unset>'}). ` +
				'This command deletes every row of the database.'
		);
	const config = resolveSeedConfig(env);
	const serviceRoleKey = config.serviceRoleKey;
	const anonKey = env.PUBLIC_SUPABASE_ANON_KEY?.trim();
	if (!serviceRoleKey || !anonKey)
		throw new Error(
			'tutorial: PUBLIC_SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY are required.'
		);
	return { supabaseUrl: config.supabaseUrl, anonKey, serviceRoleKey };
}

// As a script (`tsx tests/tutorial/guard.ts`): the check before anything destructive.
if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
	try {
		assertLocalTutorialEnv();
	} catch (err) {
		console.error(err instanceof Error ? err.message : err);
		process.exit(1);
	}
}
