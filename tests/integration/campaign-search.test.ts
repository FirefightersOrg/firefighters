import { beforeAll, describe, expect, inject, it } from 'vitest';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import { resolveSeedConfig } from '../../scripts/seed-admin';
import { todayInBuenosAires } from '$lib/domain/reports';
import { searchCampaign } from '$lib/server/repositories/campaign-search';
const { supabaseUrl, anonKey, serviceRoleKey, seedEnv } = inject('integrationEnv');
const seed = resolveSeedConfig(seedEnv);
const options = { auth: { autoRefreshToken: false, persistSession: false } };
const run = String(Date.now());
let admin: SupabaseClient;
let collector: SupabaseClient;
let campaign: string;
let other: string;
let buyer: string;
let bond: string;
let collectorId: string;
async function signIn(email: string, password: string) {
	const client = createClient(supabaseUrl, anonKey, options);
	const { error } = await client.auth.signInWithPassword({ email, password });
	if (error) throw error;
	return client;
}
async function rpc(name: string, args: Record<string, unknown>) {
	const { data, error } = await admin.rpc(name, {
		...args,
		p_request_id: `search-${run}-${name}-${crypto.randomUUID()}`
	});
	if (error) throw error;
	return data as string;
}
async function createCampaign(name: string) {
	const id = await rpc('campaign_create', {
		p_name: `Search ${run} ${name}`,
		p_simple_bond_value: 100,
		p_installment_count: 1,
		p_number_digits: 4,
		p_max_number: 9999,
		p_associated_number_offset: 5000,
		p_overflow_policy: 'reject',
		p_barcode_mode: 'base_number',
		p_starts_at: '2026-01-01T03:00:00Z',
		p_ends_at: '2099-12-31T03:00:00Z'
	});
	await rpc('campaign_transition', { p_id: id, p_to_status: 'active' });
	return id;
}
beforeAll(async () => {
	admin = await signIn(seed.admin.email, seed.admin.password);
	const fixture = seed.fixtures.find((f) => f.roleNames.includes('collector'))!;
	collector = await signIn(fixture.email, fixture.password);
	campaign = await createCampaign('one');
	other = await createCampaign('other');
	collectorId = await rpc('collector_create', {
		p_display_name: `José Rodríguez ${run}`,
		p_phone: null,
		p_address: null,
		p_user_profile_id: null
	});
	buyer = await rpc('buyer_create', {
		p_type: 'individual',
		p_first_name: 'Stella',
		p_last_name: `Rodríguez ${run}`,
		p_business_name: null,
		p_document_number: null,
		p_tax_id: null,
		p_phone: '+54 9 11 2345-6789',
		p_address: null,
		p_usual_collector_id: null
	});
	bond = await rpc('bond_create', { p_campaign_id: campaign, p_base_numbers: [100] });
	await rpc('bond_deliver', {
		p_campaign_id: campaign,
		p_collector_id: collectorId,
		p_bond_ids: [bond],
		p_notes: null
	});
	await rpc('sale_register', {
		p_campaign_id: campaign,
		p_bond_id: bond,
		p_buyer_id: buyer,
		p_payment_mode: 'full_payment',
		p_first_due_date: null,
		p_sale_date: todayInBuenosAires()
	});
});
describe('campaign search through the real RPC', () => {
	it('returns exactly the permitted buyer and collector, accent insensitive and scoped', async () => {
		expect(await searchCampaign(admin, campaign, `RODRIGUEZ ${run}`)).toEqual({
			error: null,
			data: [
				{
					kind: 'buyer',
					id: buyer,
					label: `Stella Rodríguez ${run}`,
					detail: '+54 9 11 2345-6789'
				},
				{ kind: 'collector', id: collectorId, label: `José Rodríguez ${run}`, detail: null }
			]
		});
		expect(await searchCampaign(admin, other, `Rodríguez ${run}`)).toEqual({
			error: null,
			data: []
		});
	});
	it('normalizes phone and retains the exact bond lookup', async () => {
		expect(await searchCampaign(admin, campaign, '011 15 2345-6789')).toEqual({
			error: null,
			data: [
				{ kind: 'buyer', id: buyer, label: `Stella Rodríguez ${run}`, detail: '+54 9 11 2345-6789' }
			]
		});
		expect(await searchCampaign(admin, campaign, '0100')).toEqual({
			error: null,
			data: [{ kind: 'bond', id: bond, label: 'Bono 0100', detail: null }]
		});
	});
	it('does not expose staff records to the collector role and does not change state or audit', async () => {
		const state = () =>
			admin
				.from('bonds')
				.select('id,current_buyer_id,current_collector_id')
				.eq('id', bond)
				.single();
		const audits = () =>
			admin
				.from('audit_log')
				.select('id', { count: 'exact', head: true })
				.in('entity_id', [buyer, bond, collectorId]);
		const before = await state();
		const auditBefore = await audits();
		expect(before.error).toBeNull();
		expect(auditBefore.error).toBeNull();
		for (const query of [`Stella ${run}`, `José ${run}`, '100', '1123456789'])
			expect(await searchCampaign(collector, campaign, query)).toEqual({ error: null, data: [] });
		expect(await state()).toEqual(before);
		expect((await audits()).count).toBe(auditBefore.count);
	});
	it('denies anonymous and service-role execution with the exact SQLSTATE', async () => {
		for (const key of [anonKey, serviceRoleKey]) {
			const { data, error } = await createClient(supabaseUrl, key, options).rpc('campaign_search', {
				p_campaign_id: campaign,
				p_query: `Stella ${run}`
			});
			expect(data).toBeNull();
			expect(error?.code).toBe('42501');
		}
	});
	it('reports an unknown campaign as P0002, which the route answers with 404 (SAN-185)', async () => {
		const result = await searchCampaign(admin, crypto.randomUUID(), `Stella ${run}`);
		expect(result.data).toBeNull();
		expect(result.error && 'code' in result.error ? result.error.code : null).toBe('P0002');
	});
	it('returns no data for an invalid-length query and validates in SQL', async () => {
		const { data, error } = await admin.rpc('campaign_search', {
			p_campaign_id: campaign,
			p_query: 'a'.repeat(101)
		});
		expect(data).toBeNull();
		expect(error?.code).toBe('22023');
	});
});
