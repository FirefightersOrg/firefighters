import { randomUUID } from 'node:crypto';
import { beforeAll, describe, expect, inject, it } from 'vitest';
import { createClient, type SupabaseClient, type User } from '@supabase/supabase-js';
import { isHttpError } from '@sveltejs/kit';
import { resolveSeedConfig } from '../../scripts/seed-admin';
import { loadPermissions } from './permissions';
import type { UserProfile } from '../../src/app';
import { load } from '../../src/routes/campaigns/[id]/reports/movimientos/+page.server';

// SAN-216: the received-money readers against the real database and the real permission grants.
const { supabaseUrl, anonKey, seedEnv } = inject('integrationEnv');
const seed = resolveSeedConfig(seedEnv);
const options = { auth: { autoRefreshToken: false, persistSession: false } };
const RUN_ID = randomUUID().slice(0, 8);
let sequence = 0;
const rid = (label: string) => `it-mrep-${RUN_ID}-${String(++sequence).padStart(3, '0')}-${label}`;

interface Caller {
	user: User;
	client: SupabaseClient;
	profile: UserProfile;
	permissions: string[];
}
type Role = 'admin' | 'operator' | 'treasurer' | 'read-only' | 'collector';
const users = {} as Record<Role, Caller>;
let campaignId: string;

async function signIn(role: Role, email: string, password: string): Promise<Caller> {
	const anon = createClient(supabaseUrl, anonKey, options);
	const { data, error } = await anon.auth.signInWithPassword({ email, password });
	if (error || !data.session || !data.user) throw new Error(`Unable to sign in as ${role}`);
	const client = createClient(supabaseUrl, anonKey, {
		...options,
		global: { headers: { Authorization: `Bearer ${data.session.access_token}` } }
	});
	const { data: profile, error: profileError } = await client
		.from('profiles')
		.select('*')
		.eq('auth_user_id', data.user.id)
		.single();
	if (profileError || !profile) throw new Error(`No profile for ${role}`);
	return {
		user: data.user,
		client,
		profile: profile as UserProfile,
		permissions: await loadPermissions(client)
	};
}

function event(caller: Caller, id = campaignId) {
	return {
		locals: {
			supabase: caller.client,
			safeGetSession: async () => ({ session: null, user: caller.user }),
			session: null,
			user: caller.user,
			profile: caller.profile,
			permissions: caller.permissions,
			requestId: rid('route')
		},
		params: { id },
		url: new URL(`http://localhost/campaigns/${id}/reports/movimientos`)
	} as unknown as Parameters<typeof load>[0];
}

async function status(fn: () => unknown) {
	try {
		await fn();
		return 200;
	} catch (err) {
		if (isHttpError(err)) return err.status;
		throw err;
	}
}

beforeAll(async () => {
	users.admin = await signIn('admin', seed.admin.email, seed.admin.password);
	for (const role of ['operator', 'treasurer', 'read-only', 'collector'] as const) {
		const fixture = seed.fixtures.find((item) => item.roleNames.includes(role))!;
		users[role] = await signIn(role, fixture.email, fixture.password);
	}
	const { data, error } = await users.admin.client.rpc('campaign_create', {
		p_name: `[it-mrep ${RUN_ID}] reports`,
		p_simple_bond_value: '300.00',
		p_installment_count: 3,
		p_number_digits: 4,
		p_max_number: 9999,
		p_associated_number_offset: 1,
		p_overflow_policy: 'reject',
		p_barcode_mode: 'base_number',
		p_starts_at: '2026-01-01T03:00:00Z',
		p_ends_at: '2099-12-31T03:00:00Z',
		p_request_id: rid('campaign')
	});
	if (error || typeof data !== 'string')
		throw new Error(error?.message ?? 'campaign_create failed');
	campaignId = data;
	// An unidentified movement with no campaign, paid ten days ago: it must show in the ageing of any campaign.
	const created = await users.admin.client.rpc('movement_create_manual', {
		p_gross_amount: '123.45',
		p_paid_at: new Date(Date.now() - 10 * 86_400_000).toISOString(),
		p_paid_at_precision: 'instant',
		p_method: 'transfer',
		p_operation_number: null,
		p_receiving_account: null,
		p_concept: 'Pago de prueba',
		p_request_id: rid('movement')
	});
	if (created.error) throw new Error(created.error.message);
});

describe('received money reports (SAN-216)', () => {
	it('lets admin and treasurer read the five reports, the unassigned movement included in the ageing', async () => {
		for (const role of ['admin', 'treasurer'] as const) {
			const data = (await load(event(users[role])))!;
			const bucket = data.aging.rows.find((r: { bucket: string }) => r.bucket === '8_15')!;
			expect(bucket.cells.unidentified.count).toBeGreaterThanOrEqual(1);
			expect(data.aging.totals.withoutCampaignCount).toBeGreaterThanOrEqual(1);
			expect(data.cash.rows).toEqual([]);
			expect(data.delay.rows).toEqual([]);
			expect(data.unsettled.rows).toEqual([]);
			expect(data.reconciliation.rows).toEqual([]);
			expect(data.reconciliation.totals.movementCount).toBe(0);
		}
	});

	it('refuses everyone without both permissions, in the page and in the database', async () => {
		for (const role of ['operator', 'read-only', 'collector'] as const) {
			expect(await status(() => load(event(users[role])))).toBe(403);
			const denied = await users[role].client.rpc('report_movement_inbox_aging', {
				p_campaign_id: campaignId
			});
			expect(denied.error?.code).toBe('42501');
		}
	});

	it('fails closed on an unknown campaign', async () => {
		const missing = await users.admin.client.rpc('report_cash_in_custody', {
			p_campaign_id: randomUUID()
		});
		expect(missing.error?.code).toBe('P0002');
		expect(await status(() => load(event(users.admin, randomUUID())))).toBe(404);
	});

	it('returns no payer data', async () => {
		const { data, error } = await users.admin.client.rpc('report_movement_inbox_aging', {
			p_campaign_id: campaignId
		});
		expect(error).toBeNull();
		expect(JSON.stringify(data)).not.toMatch(/Pago de prueba|payer|concept/i);
	});
});
