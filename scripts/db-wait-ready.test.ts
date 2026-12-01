import { afterEach, describe, expect, it } from 'vitest';
import { mkdtempSync, mkdirSync, copyFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createServer, type Server } from 'node:http';
import { spawn } from 'node:child_process';

const roots: string[] = [];
const servers: Server[] = [];
afterEach(() => {
	for (const server of servers.splice(0)) {
		server.closeAllConnections();
		server.close();
	}
	for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

async function setup(hang: boolean) {
	const root = mkdtempSync(join(tmpdir(), 'db-ready-'));
	roots.push(root);
	mkdirSync(join(root, 'scripts'));
	mkdirSync(join(root, 'supabase'));
	copyFileSync(resolve('scripts/db-wait-ready.sh'), join(root, 'scripts/db-wait-ready.sh'));
	writeFileSync(join(root, 'supabase/config.toml'), 'project_id = "test"\n');
	const keys: string[] = [];
	const server = createServer((req, res) => {
		keys.push(String(req.headers.apikey));
		if (!hang) {
			res.writeHead(200);
			res.end();
		}
	});
	servers.push(server);
	await new Promise<void>((done) => server.listen(0, '127.0.0.1', done));
	const address = server.address();
	if (!address || typeof address === 'string') throw new Error('Missing server address');
	return { root, url: `http://127.0.0.1:${address.port}`, keys };
}

function run(root: string, env: NodeJS.ProcessEnv) {
	return new Promise<{ code: number | null; stderr: string; elapsed: number }>((done, reject) => {
		const start = Date.now();
		// Explicit /bin/bash: macOS ships bash 3.2, so the script must stay 3.2-compatible.
		const child = spawn('/bin/bash', [join(root, 'scripts/db-wait-ready.sh'), '--no-notify'], {
			detached: true,
			env: {
				...process.env,
				PUBLIC_SUPABASE_URL: '',
				SUPABASE_SERVICE_ROLE_KEY: '',
				PUBLIC_SUPABASE_ANON_KEY: '',
				...env
			}
		});
		const watchdog = setTimeout(() => {
			if (child.pid) process.kill(-child.pid, 'SIGKILL');
		}, 5000);
		let stderr = '';
		child.stderr.on('data', (data) => {
			stderr += data;
		});
		child.on('error', reject);
		child.on('close', (code) => {
			clearTimeout(watchdog);
			done({ code, stderr, elapsed: Date.now() - start });
		});
	});
}

describe('db-wait-ready', () => {
	it('reads dotenv values containing spaces without executing them', async () => {
		const { root, url, keys } = await setup(false);
		writeFileSync(
			join(root, '.env'),
			`PUBLIC_INSTITUTION_NAME=Bomberos Voluntarios\nINITIAL_ADMIN_NAME=System Administrator\nPUBLIC_SUPABASE_URL=${url}\nSUPABASE_SERVICE_ROLE_KEY=from-dotenv\n`
		);
		const result = await run(root, {
			DB_WAIT_READY_SECONDS: '5',
			SUPABASE_SERVICE_ROLE_KEY: 'exported-key'
		});
		expect(result.code).toBe(0);
		expect(keys.length).toBeGreaterThanOrEqual(8);
		expect(keys.every((key) => key === 'exported-key')).toBe(true);
		keys.length = 0;
		const fromFile = await run(root, { DB_WAIT_READY_SECONDS: '5' });
		expect(fromFile.code).toBe(0);
		expect(keys.length).toBeGreaterThanOrEqual(8);
		expect(keys.every((key) => key === 'from-dotenv')).toBe(true);
	});

	it('times out when a server accepts a connection but never responds', async () => {
		const { root, url } = await setup(true);
		const result = await run(root, { PUBLIC_SUPABASE_URL: url, DB_WAIT_READY_SECONDS: '2' });
		expect(result.code).toBe(1);
		expect(result.stderr).toContain('did not become ready');
		expect(result.elapsed).toBeLessThan(4500);
	}, 7000);
});
