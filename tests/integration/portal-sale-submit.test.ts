import { randomUUID } from 'node:crypto';
import { beforeAll, describe, expect, inject, it, vi } from 'vitest';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { createAdminManagedUser } from '$lib/server/services/user-admin';
import { resolveSeedConfig } from '../../scripts/seed-admin';
import { loadPermissions } from './permissions';
import { createCollector } from '$lib/server/services/parties';
import {
	submitPortalSale,
	reviewPortalSale,
	duplicateBuyerWarning,
	expireOverduePortalSales,
	updatePendingSaleExpiry
} from '$lib/server/services/portal-sales';
import { overduePendingSaleCount, pendingSaleExpiry } from '$lib/server/repositories/portal-sales';
import { buenosAiresToday } from '$lib/portal/labels';
vi.mock('$env/dynamic/private', async () => {
	const { inject } = await import('vitest');
	const e = inject('integrationEnv');
	return { env: { APP_ENV: 'local', SUPABASE_SERVICE_ROLE_KEY: e.serviceRoleKey } };
});
vi.mock('$env/dynamic/public', async () => {
	const { inject } = await import('vitest');
	const e = inject('integrationEnv');
	return { env: { PUBLIC_SUPABASE_URL: e.supabaseUrl, PUBLIC_SUPABASE_ANON_KEY: e.anonKey } };
});
const { supabaseUrl, anonKey, serviceRoleKey, seedEnv } = inject('integrationEnv');
const seed = resolveSeedConfig(seedEnv);
const options = { auth: { autoRefreshToken: false, persistSession: false } };
const run = Date.now().toString();
const req = (s: string) => `177-${run}-${s}-${randomUUID()}`;
const password = 'PortalSales177!';
let admin: SupabaseClient, a: SupabaseClient, b: SupabaseClient, ca: string, cb: string;
let permissions: string[];
async function signed(email: string, password: string) {
	const c = createClient(supabaseUrl, anonKey, options);
	const r = await c.auth.signInWithPassword({ email, password });
	if (r.error) throw r.error;
	return c;
}
async function rpc<T = string>(c: SupabaseClient, name: string, args: Record<string, unknown>) {
	const r = await c.rpc(name, args);
	if (r.error) throw new Error(`${name}: ${r.error.code} ${r.error.message}`);
	return r.data as T;
}
async function row(c: SupabaseClient, table: string, id: string) {
	const r = await c.from(table).select('*').eq('id', id).single();
	if (r.error) throw r.error;
	return r.data;
}
async function fixture() {
	const campaign = await rpc(admin, 'campaign_create', {
		p_name: `Portal sales ${run}`,
		p_simple_bond_value: 200,
		p_installment_count: 2,
		p_number_digits: 4,
		p_max_number: 9999,
		p_associated_number_offset: 5000,
		p_overflow_policy: 'reject',
		p_barcode_mode: 'base_number',
		p_starts_at: '2026-01-01T03:00:00Z',
		p_ends_at: '2099-12-31T03:00:00Z',
		p_request_id: req('campaign')
	});
	await rpc(admin, 'campaign_transition', {
		p_id: campaign,
		p_to_status: 'active',
		p_request_id: req('activate')
	});
	const bond = await rpc(admin, 'bond_create', {
		p_campaign_id: campaign,
		p_base_numbers: [101],
		p_request_id: req('bond')
	});
	await rpc(admin, 'bond_deliver', {
		p_campaign_id: campaign,
		p_collector_id: ca,
		p_bond_ids: [bond],
		p_request_id: req('deliver')
	});
	return { campaign, bond };
}
async function submit(f: { campaign: string; bond: string }, initial = false) {
	return submitPortalSale(
		a,
		{
			campaignId: f.campaign,
			bondId: f.bond,
			buyerId: null,
			newBuyer: {
				firstName: 'Comprador',
				lastName: 'Nuevo',
				phone: '3511234567',
				address: 'Calle 1',
				document: ''
			},
			paymentMode: 'installments',
			saleDate: buenosAiresToday(),
			firstDueDate: buenosAiresToday(),
			collectInitial: initial
		},
		{ permissions: ['sale.view_own', 'sale.create_own'], requestId: req('submit') }
	);
}
beforeAll(async () => {
	admin = await signed(seed.admin.email, seed.admin.password);
	permissions = (await loadPermissions(admin))!;
	const service = createClient(supabaseUrl, serviceRoleKey, options);
	async function collector(label: string) {
		const email = `portal177-${label}-${run}@firefighters.local`;
		await createAdminManagedUser(service, {
			email,
			password,
			fullName: `Portal 177 ${label}`,
			roleNames: ['collector'],
			requestId: req('user')
		});
		const client = await signed(email, password);
		const { data: profile, error } = await client.from('profiles').select('id').single();
		if (error) throw error;
		const id = await createCollector(
			admin,
			{
				displayName: `Portal177 ${label}`,
				phone: null,
				email: null,
				address: null,
				userProfileId: profile.id,
				status: 'active'
			},
			{ permissions, requestId: req('collector') }
		);
		return { client, id };
	}
	const aa = await collector('a'),
		bb = await collector('b');
	a = aa.client;
	ca = aa.id;
	b = bb.client;
	cb = bb.id;
});
describe('SAN-177 real RPC flows', () => {
	it('submit then confirm reserves the bond, excludes pending debt and records actor/request', async () => {
		const f = await fixture();
		const sale = await submit(f);
		expect((await row(admin, 'sales', sale)).status).toBe('pending');
		// SAN-200: the portal stores first and last name apart, like the office buyer form.
		expect(await row(admin, 'buyers', (await row(admin, 'sales', sale)).buyer_id)).toMatchObject({
			first_name: 'Comprador',
			last_name: 'Nuevo'
		});
		expect((await row(admin, 'bonds', f.bond)).commercial_status).toBe('delivered_to_collector');
		const pending = await rpc<{ balance: number; sale_status: string }[]>(a, 'portal_my_sale', {
			p_sale_id: sale
		});
		expect(pending[0]).toMatchObject({ balance: 0, sale_status: 'pending' });
		const rid = req('confirm');
		await reviewPortalSale(
			admin,
			{ saleId: sale, reject: false, reason: '' },
			{ permissions, requestId: rid }
		);
		expect((await row(admin, 'sales', sale)).status).toBe('active');
		expect((await row(admin, 'bonds', f.bond)).commercial_status).toBe('sold');
		const audit = await admin
			.from('audit_log')
			.select('actor_user_id')
			.eq('request_id', rid)
			.eq('entity_type', 'sale');
		expect(audit.error).toBeNull();
		expect(audit.data).toHaveLength(1);
	});
	it('initial cash is confirmed before attachment and close records the ledger', async () => {
		const f = await fixture();
		const sale = await submit(f, true);
		const allocation = await admin
			.from('movement_allocations')
			.select('movement_id')
			.eq('sale_id', sale)
			.single();
		expect(allocation.error).toBeNull();
		const result = await rpc<{ payment_ids: string[] }>(admin, 'movement_confirm', {
			p_movement_id: allocation.data!.movement_id,
			p_request_id: req('confirm-initial')
		});
		const payment = await row(admin, 'payments', result.payment_ids[0]);
		expect(payment.status).toBe('confirmed');
		const settlement = await rpc(admin, 'settlement_open', {
			p_campaign_id: f.campaign,
			p_collector_id: ca,
			p_request_id: req('open')
		});
		await rpc(admin, 'settlement_attach_confirmed_payments', {
			p_settlement_id: settlement,
			p_payment_ids: [payment.id],
			p_request_id: req('attach')
		});
		expect((await row(admin, 'sales', sale)).status).toBe('active');
		expect((await row(admin, 'payments', payment.id)).status).toBe('confirmed');
		await rpc(admin, 'settlement_close', {
			p_settlement_id: settlement,
			p_request_id: req('close')
		});
		expect((await row(admin, 'settlements', settlement)).status).toBe('closed');
		expect((await row(admin, 'payments', payment.id)).status).toBe('confirmed');
		const ledger = await admin
			.from('collector_ledger_entries')
			.select('id')
			.eq('campaign_id', f.campaign)
			.eq('collector_id', ca);
		expect(ledger.error).toBeNull();
		expect(ledger.data!.length).toBeGreaterThan(0);
	});
	it('reject rejects cash movements, preserves the reason and allows another submission on the freed bond', async () => {
		const f = await fixture();
		const sale = await submit(f, true);
		await reviewPortalSale(
			admin,
			{ saleId: sale, reject: true, reason: 'No se verificó el cobro' },
			{ permissions, requestId: req('reject') }
		);
		expect((await row(admin, 'sales', sale)).status).toBe('rejected');
		const submissions = await rpc(a, 'portal_my_sale_submissions', { p_sale_id: sale });
		expect(submissions).toMatchObject([
			{ status: 'annulled', rejection_reason: 'No se verificó el cobro' }
		]);
		expect(await rpc(a, 'portal_sale_review', { p_sale_id: sale })).toEqual([
			{ status: 'rejected', rejection_reason: 'No se verificó el cobro' }
		]);
		const next = await submit(f);
		expect(next).not.toBe(sale);
		expect((await row(admin, 'sales', next)).status).toBe('pending');
	});
	it('collector isolation covers bonds, pending sales, review reasons, payments and buyers', async () => {
		const f = await fixture();
		const sale = await submit(f, true);
		const s = await row(admin, 'sales', sale);
		for (const rpcName of ['portal_my_sale', 'portal_sale_review', 'portal_my_sale_submissions'])
			expect(await rpc(b, rpcName, { p_sale_id: sale })).toEqual([]);
		expect((await b.from('sales').select('id').eq('id', sale)).data).toEqual([]);
		const denied = await b.rpc('portal_sale_submit', {
			p_campaign_id: f.campaign,
			p_bond_id: f.bond,
			p_buyer_id: s.buyer_id,
			p_payment_mode: 'full_payment',
			p_request_id: req('deny-b')
		});
		expect(denied.error?.code).toBe('P0002');
		const bondB = await rpc(admin, 'bond_create', {
			p_campaign_id: f.campaign,
			p_base_numbers: [102],
			p_request_id: req('bond-b')
		});
		await rpc(admin, 'bond_deliver', {
			p_campaign_id: f.campaign,
			p_collector_id: cb,
			p_bond_ids: [bondB],
			p_request_id: req('deliver-b')
		});
		const deniedBuyer = await b.rpc('portal_sale_submit', {
			p_campaign_id: f.campaign,
			p_bond_id: bondB,
			p_buyer_id: s.buyer_id,
			p_payment_mode: 'full_payment',
			p_request_id: req('deny-buyer')
		});
		expect(deniedBuyer.error?.code).toBe('P0002');
		expect((await row(admin, 'bonds', bondB)).commercial_status).toBe('delivered_to_collector');
	});
	it('an initial collection by transfer is rejected and leaves nothing behind', async () => {
		const f = await fixture();
		const rid = req('transfer-initial');
		const res = await a.rpc('portal_sale_submit', {
			p_campaign_id: f.campaign,
			p_bond_id: f.bond,
			p_buyer_id: null,
			p_payment_mode: 'full_payment',
			p_request_id: rid,
			p_new_buyer: { first_name: 'Transferencia', last_name: 'Prueba', phone: '3511230000' },
			p_collect_initial: true,
			p_payment_method: 'transfer'
		});
		expect(res.error?.code).toBe('22023');
		const audit = await admin.from('audit_log').select('id').eq('request_id', rid);
		expect(audit.data).toHaveLength(0);
		const sales = await admin.from('sales').select('id').eq('bond_id', f.bond);
		expect(sales.data).toHaveLength(0);
		expect((await row(admin, 'bonds', f.bond)).commercial_status).toBe('delivered_to_collector');
	});
	it('duplicates warn without blocking and request retries create exactly one buyer and cash movement', async () => {
		const f = await fixture();
		const rid = req('retry');
		const input = {
			campaignId: f.campaign,
			bondId: f.bond,
			buyerId: null,
			newBuyer: {
				firstName: 'Duplicado',
				lastName: 'Prueba',
				phone: '3511234567',
				document: '',
				address: ''
			},
			paymentMode: 'full_payment' as const,
			collectInitial: true
		};
		await submitPortalSale(a, input, {
			permissions: ['sale.view_own', 'sale.create_own'],
			requestId: rid
		});
		expect(
			await duplicateBuyerWarning(
				a,
				{ phone: '351 1234567', document: '' },
				{ permissions: ['sale.view_own', 'sale.create_own'], requestId: rid }
			)
		).toBe(true);
		// SAN-200: the warning compares phones with the campaign search rule (country code, 9, 0 and 15 dropped).
		for (const phone of ['+54 9 351 123-4567', '0351 15 123-4567'])
			expect(
				await duplicateBuyerWarning(
					a,
					{ phone, document: '' },
					{ permissions: ['sale.view_own', 'sale.create_own'], requestId: rid }
				)
			).toBe(true);
		const again = await submitPortalSale(a, input, {
			permissions: ['sale.view_own', 'sale.create_own'],
			requestId: rid
		});
		const payments = await admin.from('movement_allocations').select('id').eq('sale_id', again);
		expect(payments.data).toHaveLength(1);
		const audit = await admin
			.from('audit_log')
			.select('entity_id')
			.eq('request_id', rid)
			.eq('action', 'buyer.collector_create');
		expect(audit.data).toHaveLength(1);
	});
	it('SAN-179: staff reads and changes the deadline; nothing expires before it, and a collector cannot expire', async () => {
		const f = await fixture();
		const sale = await submit(f);
		expect((await pendingSaleExpiry(admin, f.campaign)).data).toEqual({
			expiryDays: 14,
			warningDays: 3
		});
		expect(
			await updatePendingSaleExpiry(
				admin,
				{ campaignId: f.campaign, expiryDays: 7, warningDays: 2 },
				{ permissions, requestId: req('expiry') }
			)
		).toBe(true);
		expect((await pendingSaleExpiry(admin, f.campaign)).data).toEqual({
			expiryDays: 7,
			warningDays: 2
		});
		// Sent a moment ago: not overdue, so the office has nothing to expire.
		const sentBefore = new Date(Date.now() - 7 * 86_400_000).toISOString();
		expect((await overduePendingSaleCount(admin, f.campaign, sentBefore)).data).toBe(0);
		expect(
			await expireOverduePortalSales(
				admin,
				{ campaignId: f.campaign },
				{ permissions, requestId: req('expire') }
			)
		).toBe(0);
		expect((await row(admin, 'sales', sale)).status).toBe('pending');
		// The collector's own client is refused by the database, even with forged app permissions.
		const denied = await a.rpc('sale_expire_overdue', {
			p_campaign_id: f.campaign,
			p_request_id: req('deny')
		});
		expect(denied.error?.code).toBe('42501');
	});
});
