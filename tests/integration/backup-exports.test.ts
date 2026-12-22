import { randomUUID } from 'node:crypto';
import { beforeAll, describe, expect, inject, it } from 'vitest';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import type { RequestEvent } from '@sveltejs/kit';
import { parseCsv } from '$lib/domain/csv';
import { GET } from '../../src/routes/campaigns/[id]/backups/export/[kind]/+server';
import { resolveSeedConfig } from '../../scripts/seed-admin';
import { createBuyer, createCollector } from '$lib/server/services/parties';
import { loadPermissions } from './permissions';

const { supabaseUrl, anonKey, seedEnv } = inject('integrationEnv');
const config = resolveSeedConfig(seedEnv);
const run = randomUUID().slice(0, 8);

interface Caller {
	client: SupabaseClient;
	permissions: string[];
}
async function signIn(email: string, password: string): Promise<Caller> {
	const client = createClient(supabaseUrl, anonKey, {
		auth: { autoRefreshToken: false, persistSession: false }
	});
	const { data, error } = await client.auth.signInWithPassword({ email, password });
	if (error || !data.session) throw new Error(`Unable to sign in as ${email}`);
	const scoped = createClient(supabaseUrl, anonKey, {
		global: { headers: { Authorization: `Bearer ${data.session.access_token}` } }
	});
	return { client: scoped, permissions: await loadPermissions(scoped) };
}

let admin: Caller;
let operator: Caller;
let campaignId: string;

async function call(
	caller: Caller,
	kind: string,
	opts: { permissions?: string[] | null; query?: string; id?: string } = {}
) {
	const url = new URL(
		`http://localhost/campaigns/${opts.id ?? campaignId}/backups/export/${kind}${opts.query ?? ''}`
	);
	const event = {
		locals: {
			supabase: caller.client,
			user: { id: 'u' },
			profile: { id: 'p' },
			permissions: opts.permissions === undefined ? caller.permissions : opts.permissions,
			requestId: `it-backup-${run}`
		},
		params: { id: opts.id ?? campaignId, kind },
		url
	} as unknown as RequestEvent;
	try {
		return { response: (await GET(event as never)) as Response };
	} catch (thrown) {
		return { thrown: thrown as { status: number } };
	}
}

beforeAll(async () => {
	admin = await signIn(config.admin.email, config.admin.password);
	const op = config.fixtures.find((f) => f.roleNames.includes('operator'))!;
	operator = await signIn(op.email, op.password);
	const created = await admin.client.rpc('campaign_create', {
		p_name: `it backups ${run}`,
		p_simple_bond_value: '60000.00',
		p_installment_count: 10,
		p_number_digits: 4,
		p_max_number: 9999,
		p_associated_number_offset: 4871,
		p_overflow_policy: 'reject',
		p_barcode_mode: 'base_number',
		p_starts_at: '2027-03-01T00:00:00-03:00',
		p_ends_at: '2027-12-31T23:59:59-03:00'
	});
	if (created.error) throw new Error(created.error.message);
	campaignId = created.data as string;
	for (const n of [1, 2]) {
		const bond = await admin.client.rpc('bond_create', {
			p_campaign_id: campaignId,
			p_base_numbers: [n],
			p_internal_code: n === 1 ? `=INT,${run}` : null,
			p_barcode: null
		});
		if (bond.error) throw new Error(bond.error.message);
	}
});

/**
 * The frozen draw of the frozen-rosters test, reused by the winners-prizes test: run the file whole
 * (the tests are sequential), not the winners-prizes test alone with `-t`.
 */
let frozenDrawId: string;

describe('backup export route (local Supabase)', () => {
	it('exports the campaign bonds as CSV for an administrator', async () => {
		const { response } = await call(admin, 'bonds');
		expect(response?.status).toBe(200);
		expect(response?.headers.get('content-type')).toContain('text/csv');
		expect(response?.headers.get('content-disposition')).toContain('bonds-');
		const rows = parseCsv(await response!.text()).map((r) => r.cells);
		expect(rows[0]).toContain('total_value');
		expect(rows).toHaveLength(3);
		const header = rows[0]!;
		const col = (name: string) => header.indexOf(name);
		const byCode = rows.slice(1).map((r) => r[col('internal_code')]);
		expect(byCode).toContain(`'=INT,${run}`);
		expect(rows[1]![col('total_value')]).toBe('60000.00');
		expect(rows[1]![col('numbers')]).toContain('base:1');
	});

	it('returns only the header for exports without rows', async () => {
		for (const kind of ['payments', 'settlements', 'collector-ledger', 'settlement-corrections']) {
			const { response } = await call(admin, kind, { query: '?from=2027-01-01&to=2027-12-31' });
			expect(response?.status, kind).toBe(200);
			expect(parseCsv(await response!.text())).toHaveLength(1);
		}
	});

	it('exports only frozen rosters with their entries (draw, snapshots, Buenos Aires time)', async () => {
		const draw = await admin.client.rpc('draw_create', {
			p_campaign_id: campaignId,
			p_draw_type: 'final',
			p_name: `=Final ${run}`,
			p_draw_date: '2027-12-20',
			p_payment_cutoff_at: '2027-12-15T23:59:59-03:00',
			p_required_installment_number: null,
			p_eligibility_rule: {}
		});
		expect(draw.error).toBeNull();
		const generated = await admin.client.rpc('draw_generate_roster', { p_draw_id: draw.data });
		expect(generated.error).toBeNull();
		// Generated but not frozen yet: not part of the export.
		let res = await call(admin, 'frozen-rosters');
		expect(res.response?.status).toBe(200);
		expect(parseCsv(await res.response!.text())).toHaveLength(1);

		const frozen = await admin.client.rpc('draw_freeze_roster', {
			p_draw_id: draw.data,
			p_reason: 'SAN-178: motivo de prueba'
		});
		expect(frozen.error).toBeNull();
		frozenDrawId = draw.data as string;
		res = await call(admin, 'frozen-rosters');
		expect(res.response?.headers.get('content-disposition')).toContain('frozen-rosters-');
		const rows = parseCsv(await res.response!.text()).map((r) => r.cells);
		const header = rows[0]!;
		const get = (r: string[], h: string) => r[header.indexOf(h)];
		// Each bond contributes its base and associated number; ordered by number within the roster.
		const numbers = rows.slice(1).map((r) => Number(get(r!, 'number')));
		expect(numbers).toHaveLength(4);
		expect(numbers).toEqual([...numbers].sort((a, b) => a - b));
		expect(numbers.slice(0, 2)).toEqual([1, 2]);
		// The number kind tells base numbers from associated ones (and extraordinary extras).
		expect(get(rows[1]!, 'bond_number_id')).toMatch(/^[0-9a-f-]{36}$/);
		const kinds = rows.slice(1).map((r) => get(r!, 'number_kind'));
		expect(kinds.filter((k) => k === 'base')).toHaveLength(2);
		expect(kinds.filter((k) => k === 'associated')).toHaveLength(2);
		for (const r of rows.slice(1)) {
			expect(get(r!, 'source_base_number_id') !== '').toBe(get(r!, 'number_kind') !== 'base');
		}
		expect(get(rows[1]!, 'draw_id')).toBe(draw.data);
		expect(get(rows[1]!, 'draw_name')).toBe(`'=Final ${run}`);
		expect(get(rows[1]!, 'draw_date')).toBe('2027-12-20');
		expect(get(rows[1]!, 'frozen_at')).toMatch(/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/);
		expect(get(rows[1]!, 'eligible')).toBe('false');
		expect(get(rows[1]!, 'ineligibility_reason')).toBe('not_sold');
	});

	it('exports winners and prizes: winning number, result and award (SAN-92)', async () => {
		// Header only while the campaign has no prizes.
		let res = await call(admin, 'winners-prizes');
		expect(res.response?.status).toBe(200);
		expect(parseCsv(await res.response!.text())).toHaveLength(1);

		const first = await admin.client.rpc('prize_create', {
			p_draw_id: frozenDrawId,
			p_name: '=Primer premio',
			p_description: null,
			p_position: 1
		});
		expect(first.error).toBeNull();
		const second = await admin.client.rpc('prize_create', {
			p_draw_id: frozenDrawId,
			p_name: 'Segundo premio',
			p_description: 'Sin cargar',
			p_position: 2
		});
		expect(second.error).toBeNull();
		// Number 1 is in the frozen roster but its bond was never sold: not eligible, no award.
		const loaded = await admin.client.rpc('draw_load_winning_number', {
			p_prize_id: first.data,
			p_number_value: 1,
			p_notes: null
		});
		expect(loaded.error).toBeNull();

		res = await call(admin, 'winners-prizes');
		expect(res.response?.headers.get('content-disposition')).toContain('winners-prizes-');
		const rows = parseCsv(await res.response!.text()).map((r) => r.cells);
		const header = rows[0]!;
		const get = (r: string[], h: string) => r[header.indexOf(h)];
		expect(rows).toHaveLength(3);
		// Ordered by draw, then position.
		expect(rows.slice(1).map((r) => get(r!, 'position'))).toEqual(['1', '2']);
		expect(get(rows[1]!, 'prize_id')).toBe(first.data);
		expect(get(rows[1]!, 'prize')).toBe("'=Primer premio");
		expect(get(rows[1]!, 'draw_id')).toBe(frozenDrawId);
		expect(get(rows[1]!, 'winning_number')).toBe('1');
		expect(get(rows[1]!, 'result_status')).toBe('not_eligible');
		expect(get(rows[1]!, 'matched_roster_entry_id')).toMatch(/^[0-9a-f-]{36}$/);
		expect(get(rows[1]!, 'winner_loaded_at')).toMatch(/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$/);
		expect(get(rows[1]!, 'award_id')).toBe('');
		expect(get(rows[1]!, 'awards_count')).toBe('0');
		expect(get(rows[2]!, 'winning_number')).toBe('');
		expect(get(rows[2]!, 'prize_status')).toBe('pending_validation');
	});

	it('requires draw.view for frozen rosters and 404s for a missing campaign', async () => {
		const { thrown } = await call(admin, 'frozen-rosters', { permissions: ['report.export'] });
		expect(thrown?.status).toBe(403);
		expect((await call(admin, 'frozen-rosters', { permissions: null })).thrown?.status).toBe(500);
		expect((await call(admin, 'frozen-rosters', { id: randomUUID() })).thrown?.status).toBe(404);
		expect(
			(await call(operator, 'frozen-rosters', { permissions: ['report.export'] })).thrown?.status
		).toBe(403);
	});

	it('denies a user without report.export with 403', async () => {
		// SAN-87 grants report.export to the operator, so drop it to test the denial.
		const { thrown, response } = await call(operator, 'bonds', { permissions: ['campaign.view'] });
		expect(response).toBeUndefined();
		expect(thrown?.status).toBe(403);
	});

	it('answers 500 when the permissions could not be loaded (null)', async () => {
		const { thrown } = await call(admin, 'bonds', { permissions: null });
		expect(thrown?.status).toBe(500);
	});

	it('rejects unknown kinds, bad campaign ids and malformed periods', async () => {
		expect((await call(admin, 'prizes')).thrown?.status).toBe(404);
		expect((await call(admin, 'bonds', { id: 'nope' })).thrown?.status).toBe(404);
		expect((await call(admin, 'bonds', { id: randomUUID() })).thrown?.status).toBe(404);
		expect(
			(await call(admin, 'payments', { query: '?from=2027-02-01&to=2027-01-01' })).thrown?.status
		).toBe(400);
	});
});

const SECRET = `PAGADOR-SECRETO-${run}`;
const FORBIDDEN_HEADERS = /payer|payload|concept|collector_note|verification_result/i;

describe('received money backups (SAN-216, local Supabase)', () => {
	let campaign2: string;
	let identifiedMovement: string;
	let unassignedMovement: string;
	let allocationId: string;

	const table = async (kind: string, id?: string) => {
		const { response } = await call(admin, kind, { id });
		expect(response?.status, kind).toBe(200);
		const rows = parseCsv(await response!.text()).map((r) => r.cells);
		const header = rows[0]!;
		return {
			header,
			rows: rows.slice(1),
			get: (r: string[], h: string) => r[header.indexOf(h)]
		};
	};

	beforeAll(async () => {
		const created = await admin.client.rpc('campaign_create', {
			p_name: `it backups movements ${run}`,
			p_simple_bond_value: '300.00',
			p_installment_count: 3,
			p_number_digits: 4,
			p_max_number: 9999,
			p_associated_number_offset: 1,
			p_overflow_policy: 'reject',
			p_barcode_mode: 'base_number',
			p_starts_at: '2026-01-01T03:00:00Z',
			p_ends_at: '2099-12-31T03:00:00Z'
		});
		if (created.error) throw new Error(created.error.message);
		campaign2 = created.data as string;
		const active = await admin.client.rpc('campaign_transition', {
			p_id: campaign2,
			p_to_status: 'active',
			p_request_id: `it-bk-activate-${run}`
		});
		if (active.error) throw new Error(active.error.message);
		const ctx = { requestId: `it-bk-party-${run}`, permissions: admin.permissions };
		const collectorId = await createCollector(
			admin.client,
			{
				displayName: `it backups ${run}`,
				phone: null,
				email: null,
				address: null,
				userProfileId: null,
				status: 'active'
			},
			ctx
		);
		const buyerId = await createBuyer(
			admin.client,
			{
				type: 'individual',
				firstName: 'Backup',
				lastName: run,
				businessName: null,
				documentNumber: `8${Math.floor(Math.random() * 1e7)}`,
				taxId: null,
				phone: '1111',
				address: 'Calle 1',
				usualCollectorId: null,
				notes: null
			},
			ctx
		);
		const bond = await admin.client.rpc('bond_create', {
			p_campaign_id: campaign2,
			p_base_numbers: [100 + Math.floor(Math.random() * 1000) * 8],
			p_request_id: `it-bk-bond-${run}`
		});
		if (bond.error) throw new Error(bond.error.message);
		const delivered = await admin.client.rpc('bond_deliver', {
			p_campaign_id: campaign2,
			p_collector_id: collectorId,
			p_bond_ids: [bond.data],
			p_notes: null,
			p_request_id: `it-bk-deliver-${run}`
		});
		if (delivered.error) throw new Error(delivered.error.message);
		const day = new Date(Date.now() - 10 * 86400e3).toISOString().slice(0, 10);
		const sale = await admin.client.rpc('sale_register', {
			p_campaign_id: campaign2,
			p_bond_id: bond.data,
			p_buyer_id: buyerId,
			p_payment_mode: 'installments',
			p_first_due_date: day,
			p_sale_date: day,
			p_request_id: `it-bk-sale-${run}`
		});
		if (sale.error) throw new Error(sale.error.message);
		const plan = await admin.client
			.from('payment_plans')
			.select('id')
			.eq('sale_id', sale.data)
			.single();
		const inst = await admin.client
			.from('installments')
			.select('id')
			.eq('payment_plan_id', plan.data!.id)
			.order('installment_number')
			.limit(1)
			.single();

		const paidAt = new Date(Date.now() - 3600e3).toISOString();
		const mk = async (amount: number, op: string | null, label: string) => {
			const r = await admin.client.rpc('movement_create_manual', {
				p_gross_amount: amount,
				p_paid_at: paidAt,
				p_paid_at_precision: 'instant',
				p_method: 'transfer',
				p_operation_number: op,
				p_receiving_account: op ? `CUENTA${run.toUpperCase()}` : null,
				p_concept: `${SECRET} ${label}`,
				p_request_id: `it-bk-mov-${label}-${run}`
			});
			if (r.error) throw new Error(r.error.message);
			const id =
				(r.data as { movement_id?: string; id?: string }).movement_id ??
				(r.data as { id?: string }).id;
			if (!id) throw new Error(`no movement id in ${JSON.stringify(r.data)}`);
			return id as string;
		};
		identifiedMovement = await mk(100, `OPA${run.toUpperCase().replace(/-/g, '')}`, 'a');
		unassignedMovement = await mk(250, `OPB${run.toUpperCase().replace(/-/g, '')}`, 'b');
		const alloc = await admin.client.rpc('movement_allocate', {
			p_movement_id: identifiedMovement,
			p_sale_id: sale.data,
			p_items: [{ installment_id: inst.data!.id, amount: 100 }],
			p_request_id: `it-bk-alloc-${run}`
		});
		if (alloc.error) throw new Error(alloc.error.message);
		const row = await admin.client
			.from('movement_allocations')
			.select('id')
			.eq('movement_id', identifiedMovement)
			.single();
		allocationId = row.data!.id as string;
	});

	it('exports a movement with its campaign, keeping the operation number and account', async () => {
		const t = await table('received-movements', campaign2);
		const row = t.rows.find((r) => t.get(r, 'movement_id') === identifiedMovement)!;
		expect(row).toBeDefined();
		expect(t.get(row, 'campaign_id')).toBe(campaign2);
		expect(t.get(row, 'gross_amount')).toBe('100.00');
		expect(t.get(row, 'operation_number')).toMatch(/^OPA/);
		expect(t.get(row, 'receiving_account')).toMatch(/^CUENTA/);
		expect(t.rows.map((r) => t.get(r, 'movement_id'))).not.toContain(unassignedMovement);
		// The other campaign never sees them.
		const other = await table('received-movements');
		expect(other.rows.map((r) => other.get(r, 'movement_id'))).not.toContain(identifiedMovement);
	});

	it('exports unidentified movements (null campaign) as a separate kind', async () => {
		const t = await table('received-movements-unassigned');
		const ids = t.rows.map((r) => t.get(r, 'movement_id'));
		expect(ids).toContain(unassignedMovement);
		expect(ids).not.toContain(identifiedMovement);
		for (const r of t.rows) expect(t.get(r, 'campaign_id')).toBe('');
	});

	it('scopes allocations through their movement, with an unassigned counterpart', async () => {
		const t = await table('movement-allocations', campaign2);
		expect(t.rows.map((r) => t.get(r, 'allocation_id'))).toEqual([allocationId]);
		const row = t.rows[0]!;
		expect(t.get(row, 'amount')).toBe('100.00');
		expect(t.get(row, 'movement_campaign_id')).toBe(campaign2);
		expect(t.get(row, 'status')).toBe('proposed');
		const unassigned = await table('movement-allocations-unassigned');
		expect(unassigned.rows.map((r) => unassigned.get(r, 'allocation_id'))).not.toContain(
			allocationId
		);
	});

	it('exports claims (header only without claims) and the single settings row', async () => {
		const claims = await table('movement-claims', campaign2);
		expect(claims.header).toContain('installments');
		expect(claims.rows).toHaveLength(0);
		const settings = await table('movement-settings');
		expect(settings.rows).toHaveLength(1);
		expect(settings.get(settings.rows[0]!, 'match_window_hours')).toMatch(/^\d+$/);
		expect(settings.header).toContain('legacy_payments_enabled');
		expect(settings.get(settings.rows[0]!, 'legacy_payments_enabled')).toMatch(/^(true|false)$/);
	});

	it('payments export carries the movement columns', async () => {
		const t = await table('payments', campaign2);
		for (const h of [
			'received_movement_id',
			'paid_at',
			'confirmed_at',
			'counts_from_date_overridden'
		]) {
			expect(t.header).toContain(h);
		}
	});

	it('never returns payer data: no forbidden column and no concept text in any new kind', async () => {
		for (const kind of [
			'received-movements',
			'received-movements-unassigned',
			'movement-allocations',
			'movement-allocations-unassigned',
			'movement-claims',
			'movement-settings',
			'payments'
		]) {
			for (const id of [campaign2, undefined]) {
				const { response } = await call(admin, kind, { id });
				const body = await response!.text();
				const header = parseCsv(body)[0]!.cells;
				for (const h of header) expect(h, `${kind} header`).not.toMatch(FORBIDDEN_HEADERS);
				expect(body, kind).not.toContain(SECRET);
			}
		}
	});

	it('requires movement.view (and sale.view for claims)', async () => {
		for (const kind of ['received-movements', 'movement-allocations', 'movement-settings']) {
			expect(
				(await call(admin, kind, { permissions: ['report.export'] })).thrown?.status,
				kind
			).toBe(403);
		}
		expect(
			(await call(admin, 'movement-claims', { permissions: ['report.export', 'movement.view'] }))
				.thrown?.status
		).toBe(403);
		expect(
			(await call(operator, 'received-movements', { permissions: ['report.export'] })).thrown
				?.status
		).toBe(403);
	});
});
