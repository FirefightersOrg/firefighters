import { randomUUID } from 'node:crypto';
import { beforeAll, describe, expect, inject, it } from 'vitest';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { resolveSeedConfig } from '../../scripts/seed-admin';
import { loadPermissions } from './permissions';
import {
	createManualMovement,
	readInbox,
	readMovement,
	setReportedCollector
} from '../../src/lib/server/services/movements';

// SAN-254: the collector who reported a transfer and the inbox filters, against the real database and grants.
const { supabaseUrl, anonKey, seedEnv } = inject('integrationEnv');
const seed = resolveSeedConfig(seedEnv);
const options = { auth: { autoRefreshToken: false, persistSession: false } };
const RUN_ID = randomUUID().slice(0, 8);
let sequence = 0;
const rid = (label: string) => `it-mfil-${RUN_ID}-${String(++sequence).padStart(3, '0')}-${label}`;

type Role = 'admin' | 'operator' | 'collector';
interface Caller {
	client: SupabaseClient;
	permissions: string[];
}
const users = {} as Record<Role, Caller>;
const ctx = (role: Role, label: string = role) => ({
	permissions: users[role].permissions,
	requestId: rid(label)
});
let campaignId: string;
let pedro: string;
let ana: string;

async function signIn(role: Role, email: string, password: string): Promise<Caller> {
	const anon = createClient(supabaseUrl, anonKey, options);
	const { data, error } = await anon.auth.signInWithPassword({ email, password });
	if (error || !data.session) throw new Error(`Unable to sign in as ${role}`);
	const client = createClient(supabaseUrl, anonKey, {
		...options,
		global: { headers: { Authorization: `Bearer ${data.session.access_token}` } }
	});
	return { client, permissions: await loadPermissions(client) };
}
async function rpc<T>(name: string, args: Record<string, unknown>): Promise<T> {
	const { data, error } = await users.admin.client.rpc(name, args);
	if (error) throw new Error(`${name}: ${error.message}`);
	return data as T;
}
const collector = (name: string) =>
	rpc<string>('collector_create', {
		p_display_name: `${name} ${RUN_ID}`,
		p_phone: null,
		p_address: null,
		p_user_profile_id: null
	});

beforeAll(async () => {
	users.admin = await signIn('admin', seed.admin.email, seed.admin.password);
	for (const role of ['operator', 'collector'] as const) {
		const fixture = seed.fixtures.find((item) => item.roleNames.includes(role))!;
		users[role] = await signIn(role, fixture.email, fixture.password);
	}
	campaignId = await rpc<string>('campaign_create', {
		p_name: `[it-mfil ${RUN_ID}] filters`,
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
	pedro = await collector('Pedro');
	ana = await collector('Ana');
});

describe('SAN-254: the collector who reported a transfer and the inbox filters', () => {
	it('the operator enters a transfer Pedro reported; the inbox finds it by Pedro, by operation number and by amount', async () => {
		const operation = `OP${RUN_ID.toUpperCase().replace(/[^A-Z0-9]/g, '')}`;
		const { movementId } = await createManualMovement(
			users.operator.client,
			{
				amount: '20.000',
				paidDate: '2026-12-01',
				operationNumber: operation,
				reportedCollectorId: pedro
			},
			ctx('operator', 'manual')
		);
		const detail = await readMovement(users.operator.client, movementId, ctx('operator'));
		expect(detail.movement.reported_collector_name).toBe(`Pedro ${RUN_ID}`);
		expect(detail.movement.collector_name).toBeNull();

		const ids = async (search: Parameters<typeof readInbox>[5]) =>
			(
				await readInbox(users.operator.client, campaignId, 'pending', 1, ctx('operator'), search)
			).items.map((row) => row.movement_id);
		expect(await ids({ collectorId: pedro })).toEqual([movementId]);
		expect(await ids({ collectorId: ana })).toEqual([]);
		expect(await ids({ q: operation.slice(2).toLowerCase() })).toContain(movementId);
		expect(await ids({ collectorId: pedro, q: '20.000' })).toEqual([movementId]);
		const filtered = await readInbox(
			users.operator.client,
			campaignId,
			'pending',
			1,
			ctx('operator'),
			{ collectorId: pedro }
		);
		expect(filtered.counts.pending).toBe(1);
		expect(filtered.items[0].reported_collector_name).toBe(`Pedro ${RUN_ID}`);

		// Changed to Ana by the admin; a collector cannot change it.
		await expect(
			setReportedCollector(
				users.admin.client,
				{ movementId, collectorId: ana },
				ctx('admin', 'change')
			)
		).resolves.toBe(true);
		expect(await ids({ collectorId: ana })).toEqual([movementId]);
		expect(await ids({ collectorId: pedro })).toEqual([]);
		await expect(
			setReportedCollector(
				users.collector.client,
				{ movementId, collectorId: pedro },
				ctx('collector', 'collector')
			)
		).rejects.toMatchObject({ kind: 'permission' });
		const direct = await users.collector.client.rpc('movement_set_reported_collector', {
			p_movement_id: movementId,
			p_collector_id: pedro,
			p_request_id: rid('direct')
		});
		expect(direct.error?.code).toBe('42501');
	});
});
