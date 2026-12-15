import { randomUUID } from 'node:crypto';
import { beforeAll, describe, expect, inject, it } from 'vitest';
import { createClient, type SupabaseClient, type User } from '@supabase/supabase-js';
import { isRedirect } from '@sveltejs/kit';
import { actions as newBuyerActions } from '../../src/routes/campaigns/[id]/buyers/new/+page.server';
import { load as buyersLoad } from '../../src/routes/campaigns/[id]/buyers/+page.server';
import {
	actions as buyerActions,
	load as buyerLoad
} from '../../src/routes/campaigns/[id]/buyers/[buyerId]/+page.server';
import {
	countBondsByBuyer,
	getBuyer,
	listBuyerBonds
} from '../../src/lib/server/repositories/parties';
import { loadPermissions } from './permissions';
import { resolveSeedConfig } from '../../scripts/seed-admin';
import type { UserProfile } from '../../src/app';

const { supabaseUrl, anonKey, serviceRoleKey, seedEnv } = inject('integrationEnv');
const seedConfig = resolveSeedConfig(seedEnv);
const options = { auth: { autoRefreshToken: false, persistSession: false } };
const RUN = `${Date.now()}-${randomUUID().slice(0, 8)}`;
// Digits-only seed for document numbers: duplicate detection compares digits, so the numbers of
// different tests in this file must differ in their digits, not just their letters.
const NUM = String(Date.now()).slice(-8);
let service: SupabaseClient;
let campaignId: string;
let seq = 0;
interface Caller {
	user: User;
	client: SupabaseClient;
	profile: UserProfile;
	permissions: string[];
}
let admin: Caller;
let operator: Caller;
let readOnly: Caller;

const fixture = (role: string) => {
	const value = seedConfig.fixtures.find((item) => item.roleNames.includes(role));
	if (!value) throw new Error(`No ${role} seed fixture`);
	return value;
};
async function signIn(email: string, password: string): Promise<Caller> {
	const auth = createClient(supabaseUrl, anonKey, options);
	const { data, error } = await auth.auth.signInWithPassword({ email, password });
	if (error || !data.session) throw new Error(`Could not sign in ${email}: ${error?.message}`);
	const client = createClient(supabaseUrl, anonKey, {
		...options,
		global: { headers: { Authorization: `Bearer ${data.session.access_token}` } }
	});
	const { data: profile, error: profileError } = await service
		.from('profiles')
		.select('*')
		.eq('auth_user_id', data.user.id)
		.single();
	if (profileError || !profile) throw new Error(`No profile for ${email}`);
	return {
		user: data.user,
		client,
		profile: profile as UserProfile,
		permissions: await loadPermissions(client)
	};
}
function event(caller: Caller, suffix: string, fields?: Record<string, string>, buyerId?: string) {
	const url = new URL(
		`http://localhost/campaigns/${campaignId}${suffix}${fields ? '?/default' : ''}`
	);
	const body = new FormData();
	for (const [key, value] of Object.entries(fields ?? {})) body.set(key, value);
	return {
		locals: {
			supabase: caller.client,
			safeGetSession: async () => ({ session: null, user: caller.user }),
			session: null,
			user: caller.user,
			profile: caller.profile,
			permissions: caller.permissions,
			requestId: `it-buyers-${RUN}-${++seq}`
		},
		params: { id: campaignId, ...(buyerId ? { buyerId } : {}) },
		url,
		request: new Request(url, fields ? { method: 'POST', body } : undefined)
	} as never;
}
const individual = (overrides: Record<string, string> = {}) => ({
	type: 'individual',
	firstName: `Ada-${RUN}`,
	lastName: `Buyer-${RUN}`,
	businessName: 'discarded',
	documentNumber: `DNI-${RUN}`,
	taxId: 'discarded',
	phone: '',
	address: '',
	usualCollectorId: '',
	notes: '',
	...overrides
});
const business = (overrides: Record<string, string> = {}) => ({
	type: 'business',
	firstName: 'discarded',
	lastName: 'discarded',
	businessName: `Acme-${RUN}`,
	documentNumber: 'discarded',
	taxId: `CUIT-${RUN}`,
	phone: '',
	address: '',
	usualCollectorId: '',
	notes: '',
	...overrides
});
async function create(caller: Caller, values: Record<string, string>) {
	try {
		await newBuyerActions.default(event(caller, '/buyers/new', values));
		throw new Error('Expected buyer create redirect');
	} catch (err) {
		if (!isRedirect(err)) throw err;
		return err.location.split('/').at(-1)!;
	}
}

beforeAll(async () => {
	service = createClient(supabaseUrl, serviceRoleKey, options);
	admin = await signIn(seedConfig.admin.email, seedConfig.admin.password);
	operator = await signIn(fixture('operator').email, fixture('operator').password);
	readOnly = await signIn(fixture('read-only').email, fixture('read-only').password);
	const { data, error } = await admin.client.rpc('campaign_create', {
		p_name: `[it-buyers ${RUN}]`,
		p_simple_bond_value: '60000',
		p_installment_count: 10,
		p_number_digits: 4,
		p_max_number: 9999,
		p_associated_number_offset: 4871,
		p_overflow_policy: 'reject',
		p_barcode_mode: 'base_number',
		p_request_id: `it-buyers-${RUN}-campaign`
	});
	if (error || !data) throw new Error(`campaign_create failed: ${error?.message}`);
	campaignId = data as string;
});

describe('buyers (local Supabase)', () => {
	it('operator creates individual and business buyers, searches and audits them', async () => {
		const individualId = await create(operator, individual());
		const businessId = await create(operator, business());
		const { data: rows, error } = await service
			.from('buyers')
			.select('id, first_name, business_name, document_number, tax_id')
			.in('id', [individualId, businessId]);
		expect(error).toBeNull();
		expect(rows).toEqual(
			expect.arrayContaining([
				expect.objectContaining({ id: individualId, business_name: null, tax_id: null }),
				expect.objectContaining({ id: businessId, first_name: null, document_number: null })
			])
		);
		for (const q of [`Buyer-${RUN}`, `DNI-${RUN}`, `CUIT-${RUN}`]) {
			const page = (await buyersLoad(event(operator, `/buyers?q=${encodeURIComponent(q)}`))) as {
				buyers: unknown[];
			};
			expect(page.buyers.length).toBeGreaterThan(0);
		}
		const { data: audit } = await service
			.from('audit_log')
			.select('action, entity_id')
			.in('entity_id', [individualId, businessId])
			.eq('action', 'buyer.create');
		expect(audit).toHaveLength(2);

		const record = (await buyerLoad(
			event(operator, `/buyers/${individualId}`, undefined, individualId)
		)) as { buyer: { updatedAt: string } };
		const update = await buyerActions.update(
			event(
				operator,
				`/buyers/${individualId}`,
				{ ...individual({ lastName: `Edited-${RUN}` }), updatedAt: record.buyer.updatedAt },
				individualId
			)
		);
		expect(update).toMatchObject({ success: true });
		const { data: updates } = await service
			.from('audit_log')
			.select('action')
			.eq('entity_id', individualId)
			.eq('action', 'buyer.update');
		expect(updates).toHaveLength(1);
	});

	it('the list counts bonds per buyer with one grouped query, equal to the per-buyer read', async () => {
		const buyerA = await create(operator, individual({ documentNumber: `${NUM}7` }));
		const buyerB = await create(operator, individual({ documentNumber: `${NUM}8` }));
		const buyerC = await create(operator, individual({ documentNumber: `${NUM}9` }));
		const bondIds: string[] = [];
		for (const n of [101, 102, 103]) {
			const { data, error } = await operator.client.rpc('bond_create', {
				p_campaign_id: campaignId,
				p_base_numbers: [n],
				p_request_id: `it-buyers-${RUN}-bond-${n}`
			});
			if (error) throw new Error(`bond_create failed: ${error.message}`);
			bondIds.push(data as string);
		}
		// A has two bonds, B one, C none (the service role skips the sale flow: only the owner matters).
		for (const [bond, buyer] of [
			[bondIds[0], buyerA],
			[bondIds[1], buyerA],
			[bondIds[2], buyerB]
		]) {
			const { error } = await service
				.from('bonds')
				.update({ current_buyer_id: buyer })
				.eq('id', bond);
			if (error) throw new Error(`bond update failed: ${error.message}`);
		}
		const page = (await buyersLoad(
			event(operator, '/buyers?q=' + encodeURIComponent(`Buyer-${RUN}`))
		)) as {
			buyers: { id: string; bondCount: number | null }[];
		};
		const counts = new Map(page.buyers.map((b) => [b.id, b.bondCount]));
		expect(counts.get(buyerA)).toBe(2);
		expect(counts.get(buyerB)).toBe(1);
		expect(counts.get(buyerC)).toBe(0);
		// Same numbers as the per-buyer read the list used before.
		for (const buyer of page.buyers) {
			const perBuyer = await listBuyerBonds(operator.client, buyer.id, { campaignId });
			expect(perBuyer.error).toBeNull();
			expect(buyer.bondCount).toBe(perBuyer.data?.length);
		}
		// A role that cannot read bonds gets no counts instead of zeros.
		const hidden = await countBondsByBuyer(
			createClient(supabaseUrl, anonKey, options),
			campaignId,
			[buyerA]
		);
		expect(hidden.data?.get(buyerA) ?? 0).toBe(0);
	});

	it('warns about duplicates and read-only can view the list', async () => {
		const first = await create(operator, individual({ documentNumber: `${NUM}1` }));
		const second = await create(
			operator,
			individual({ documentNumber: `${NUM}2`, firstName: `Other-${RUN}` })
		);
		const current = (await buyerLoad(event(operator, `/buyers/${second}`, undefined, second))) as {
			buyer: { updatedAt: string };
		};
		const duplicate = (await buyerActions.update(
			event(
				operator,
				`/buyers/${second}`,
				{
					...individual({ documentNumber: `${NUM}1`, firstName: `Other-${RUN}` }),
					updatedAt: current.buyer.updatedAt
				},
				second
			)
		)) as { status: number };
		expect(duplicate.status).toBe(409);
		expect(first).toBeTruthy();
		await expect(buyersLoad(event(readOnly, '/buyers'))).resolves.toHaveProperty('buyers');
	});

	it('stores one normalised value and returns the DNI and CUIT formatted', async () => {
		const dni = `${NUM}5`.slice(0, 8).padStart(8, '3');
		const dotted = `${dni.slice(0, 2)}.${dni.slice(2, 5)}.${dni.slice(5)}`;
		const cuit = `20${dni}6`;
		const dniId = await create(
			operator,
			individual({ documentNumber: ` ${dotted} `, firstName: `Norm-${RUN}` })
		);
		const cuitId = await create(
			operator,
			business({ taxId: `${cuit.slice(0, 2)}-${cuit.slice(2, 10)}-${cuit.slice(10)}` })
		);
		const passportId = await create(
			operator,
			individual({ documentNumber: `aa-${RUN.replace(/\W/g, '')}`, firstName: `Pass-${RUN}` })
		);
		const { data: rows } = await service
			.from('buyers')
			.select('id, document_number, tax_id')
			.in('id', [dniId, cuitId, passportId]);
		const byId = new Map((rows ?? []).map((r) => [r.id, r]));
		expect(byId.get(dniId)?.document_number).toBe(dni);
		expect(byId.get(cuitId)?.tax_id).toBe(cuit);
		expect(byId.get(passportId)?.document_number).toBe(`AA${RUN.replace(/\W/g, '').toUpperCase()}`);
		const { data: dto } = await getBuyer(operator.client, dniId);
		expect(dto?.documentNumber).toBe(dotted);
		const { data: cuitDto } = await getBuyer(operator.client, cuitId);
		expect(cuitDto?.taxId).toBe(`${cuit.slice(0, 2)}-${cuit.slice(2, 10)}-${cuit.slice(10)}`);
		// The search finds it by the formatted text too.
		const found = (await buyersLoad(
			event(operator, `/buyers?q=${encodeURIComponent(dotted)}`)
		)) as {
			buyers: { id: string }[];
		};
		expect(found.buyers.map((b) => b.id)).toContain(dniId);
	});

	it('finds a passport by its letters, alone or with its digits', async () => {
		// The random part of RUN, not its start: the first characters are the clock's leading digits,
		// which are the same on every run for weeks and made the stored passport a duplicate.
		const letters = `Q${RUN.split('-')[1].toUpperCase().slice(0, 6)}`;
		const stored = `${letters}123456`;
		const id = await create(
			operator,
			individual({ documentNumber: stored.toLowerCase(), firstName: `Letters-${RUN}` })
		);
		for (const q of [letters, `${letters} 123456`, stored]) {
			const found = (await buyersLoad(event(operator, `/buyers?q=${encodeURIComponent(q)}`))) as {
				buyers: { id: string }[];
			};
			expect(
				found.buyers.map((b) => b.id),
				q
			).toContain(id);
		}
	});

	it('warns about a duplicate whose document number is formatted differently', async () => {
		const plain = `${NUM}3`;
		const dotted = `${plain.slice(0, 2)}.${plain.slice(2, 5)}.${plain.slice(5)}`;
		const existing = await create(
			operator,
			individual({ documentNumber: plain, firstName: `Fmt-${RUN}` })
		);
		expect(existing).toBeTruthy();
		const warned = (await newBuyerActions.default(
			event(
				operator,
				'/buyers/new',
				individual({ documentNumber: ` ${dotted} `, firstName: `Fmt2-${RUN}` })
			)
		)) as { status: number; data: { duplicates?: { id: string }[] } };
		expect(warned.status).toBe(409);
		expect(warned.data.duplicates?.map((b) => b.id)).toContain(existing);
	});
});
