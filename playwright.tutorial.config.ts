import { defineConfig, devices } from '@playwright/test';
import { INSTITUTION } from './tests/tutorial/data';
import { assertLocalTutorialEnv } from './tests/tutorial/guard';
import { VIEWPORT } from './tests/tutorial/recorder';

/**
 * Tutorial videos (SAN-240, docs/tutorial-videos.md). Run with `pnpm tutorial:record`, which resets
 * the local database first: the scripts need it empty. Not part of the E2E suite.
 */
const local = assertLocalTutorialEnv();
const port = Number(process.env.E2E_PORT ?? 4317);
const host = `--host 127.0.0.1 --port ${port} --strictPort`;

export default defineConfig({
	testDir: 'tests/tutorial',
	testMatch: /\.tutorial\.ts$/,
	outputDir: 'test-results/tutorial',
	// The scripts run in file-name order and each continues where the previous one left the data,
	// so the first failure stops the run.
	fullyParallel: false,
	workers: 1,
	retries: 0,
	maxFailures: 1,
	timeout: 300_000,
	expect: { timeout: 15_000 },
	reporter: [['list']],
	use: {
		...devices['Desktop Chrome'],
		baseURL: `http://127.0.0.1:${port}`,
		// A target that never shows up fails the step, not the whole script's timeout.
		actionTimeout: 20_000,
		locale: 'es-AR',
		timezoneId: 'America/Argentina/Buenos_Aires',
		viewport: VIEWPORT,
		deviceScaleFactor: 1,
		colorScheme: 'light',
		serviceWorkers: 'block',
		// Date inputs follow the browser's own language, not the context locale.
		launchOptions: { args: ['--lang=es-AR'] }
	},
	webServer: {
		command: `pnpm exec vite build && pnpm exec vite preview ${host}`,
		url: `http://127.0.0.1:${port}/login`,
		reuseExistingServer: false,
		timeout: 300_000,
		env: {
			PUBLIC_SUPABASE_URL: local.supabaseUrl,
			PUBLIC_SUPABASE_ANON_KEY: local.anonKey,
			SUPABASE_SERVICE_ROLE_KEY: local.serviceRoleKey,
			APP_ENV: 'local',
			PUBLIC_INSTITUTION_NAME: INSTITUTION,
			PUBLIC_UI_KIT_SHOWCASE: ''
		}
	}
});
