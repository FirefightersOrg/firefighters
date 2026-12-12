/* eslint-disable @typescript-eslint/no-explicit-any */
import { describe, expect, it, vi } from 'vitest';
import { render } from 'svelte/server';
import { load as loadRaw } from './+page.server';
import Page from './+page.svelte';

const load = loadRaw as unknown as (event: never) => Promise<any>;
const CAMP = '33333333-3333-4333-8333-333333333333';

/** A Supabase stand-in whose rpc builder records the filters it got and answers per function. */
function setup(
	opts: { permissions?: string[]; collector?: unknown[]; rows?: Record<string, any> } = {}
) {
	const calls: {
		name: string;
		args: unknown;
		eq: [string, unknown][];
		filters: string[];
		range?: [number, number];
	}[] = [];
	const rpc = vi.fn((name: string, args?: unknown) => {
		if (name === 'portal_my_collector')
			return Promise.resolve({
				data: opts.collector ?? [{ id: 'c1', display_name: 'Ana', status: 'active' }],
				error: null
			});
		const call = {
			name,
			args,
			eq: [] as [string, unknown][],
			filters: [] as string[],
			range: undefined as any
		};
		calls.push(call);
		const answer = (filters: string[]) => {
			const key = filters.some((f) => f.includes(' not ')) ? `${name}:history` : name;
			const value = opts.rows?.[key] ?? (key === name ? undefined : []);
			return value && 'error' in value
				? { data: null, error: value.error }
				: { data: value ?? [], error: null };
		};
		const builder: any = {
			eq: (column: string, value: unknown) => (call.eq.push([column, value]), builder),
			in: (column: string, values: string[]) => (
				call.filters.push(`${column} in ${values.join(',')}`),
				builder
			),
			not: (column: string, op: string, value: string) => (
				call.filters.push(`${column} not ${op} ${value}`),
				builder
			),
			order: () => builder,
			range: (from: number, to: number) => (
				(call.range = [from, to]),
				Promise.resolve(answer(call.filters))
			)
		};
		return builder;
	});
	const locals = {
		user: { id: 'u' },
		profile: { id: 'p' },
		permissions: opts.permissions ?? ['sale.view_own', 'movement.view_own'],
		requestId: 'req',
		supabase: { rpc }
	} as unknown as App.Locals;
	const event = {
		locals,
		params: { campaignId: CAMP },
		url: new URL(`http://localhost/portal/${CAMP}/a-rendir`)
	} as never;
	return { calls, event };
}

const cashRow = (over: Record<string, unknown> = {}) => ({
	movement_id: 'm1',
	campaign_id: CAMP,
	amount: 15000,
	declared_date: '2026-12-01',
	registered_at: '2026-12-01T15:00:00Z',
	days_held: 11,
	status: 'Enviado',
	bond_numbers: [68],
	number_digits: 4,
	overdue: false,
	...over
});
const claimRow = (over: Record<string, unknown> = {}) => ({
	claim_id: 'cl1',
	status: 'open',
	operation_number: '1234A',
	amount: 5000,
	paid_at: '2026-12-10T03:00:00Z',
	sale_id: 's1',
	bond_number: 68,
	number_digits: 4,
	installment_numbers: [2],
	created_at: '2026-12-10T12:00:00Z',
	...over
});

describe('«A rendir» load (S1-13)', () => {
	it('reads the own cash of this campaign and the notices of this campaign', async () => {
		const { calls, event } = setup({
			rows: {
				portal_my_cash_in_custody: [cashRow(), cashRow({ movement_id: 'm2', amount: 2500.5 })],
				portal_my_transfer_claims: [claimRow()]
			}
		});
		const data = await load(event);
		const cash = calls.find((c) => c.name === 'portal_my_cash_in_custody')!;
		expect(cash.eq).toEqual([['campaign_id', CAMP]]);
		const claimReads = calls.filter((c) => c.name === 'portal_my_transfer_claims');
		expect(claimReads.map((c) => c.args)).toEqual([
			{ p_campaign_id: CAMP },
			{ p_campaign_id: CAMP }
		]);
		// Every notice still waiting is read; of the closed ones only the most recent.
		expect(claimReads.map((c) => [c.filters, c.range])).toEqual([
			[['status in open,matched,in_review'], [0, 999]],
			[['status not in (open,matched,in_review)'], [0, 49]]
		]);
		expect(data.cash.map((row: any) => row.amount)).toEqual(['15000.00', '2500.50']);
		expect(data.claims[0]).toMatchObject({
			id: 'cl1',
			status: 'open',
			operationNumber: '1234A',
			amount: '5000.00',
			bondNumber: 68,
			installmentNumbers: [2]
		});
	});

	it('lists waiting and closed notices together, newest first', async () => {
		const { event } = setup({
			rows: {
				portal_my_transfer_claims: [
					claimRow({ claim_id: 'old-open', created_at: '2026-10-01T00:00:00Z' })
				],
				'portal_my_transfer_claims:history': [
					claimRow({ claim_id: 'done', status: 'confirmed', created_at: '2026-12-11T00:00:00Z' })
				]
			}
		});
		const data = await load(event);
		expect(data.claims.map((c: any) => c.id)).toEqual(['done', 'old-open']);
	});

	it('needs movement.view_own', async () => {
		const { event } = setup({ permissions: ['sale.view_own'] });
		await expect(load(event)).rejects.toMatchObject({ status: 403 });
	});

	it('shows the empty state, without reading, when the user is not a collector', async () => {
		const { calls, event } = setup({ collector: [] });
		expect(await load(event)).toEqual({ collector: null, cash: [], claims: [] });
		expect(calls).toHaveLength(0);
	});

	it('fails loudly when a reader fails', async () => {
		const { event } = setup({ rows: { portal_my_transfer_claims: { error: { code: 'XX000' } } } });
		await expect(load(event)).rejects.toMatchObject({ status: 500 });
	});
});

describe('«A rendir» page', () => {
	const collector = { id: 'c1', displayName: 'Ana', status: 'active' };
	const cash = (over: Record<string, unknown> = {}) => ({
		id: 'm1',
		amount: '15000.00',
		declaredDate: '2026-12-01',
		registeredAt: '2026-12-01T15:00:00Z',
		daysHeld: 11,
		status: 'Enviado',
		bondNumbers: [68],
		numberDigits: 4,
		overdue: false,
		...over
	});
	const claim = (over: Record<string, unknown> = {}) => ({
		id: 'cl1',
		status: 'open',
		operationNumber: '1234A',
		amount: '5000.00',
		paidAt: '2026-12-10T03:00:00Z',
		saleId: 's1',
		bondNumber: 68,
		numberDigits: 4,
		installmentNumbers: [2],
		createdAt: '2026-12-10T12:00:00Z',
		...over
	});
	const page = (data: Record<string, unknown>) =>
		render(Page, {
			props: { data: { campaign: { id: 'k', name: 'Campaña 2027' }, collector, ...data } } as never
		})
			.body.replace(/<!--.*?-->/g, '')
			.replaceAll(' ', ' ');
	const text = (html: string) => html.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ');

	it('leads with the total held and how old the oldest cash is', () => {
		const html = page({
			cash: [cash(), cash({ id: 'm2', amount: '2500.50', daysHeld: 1, status: 'Confirmado' })],
			claims: []
		});
		expect(text(html)).toContain('$ 17.500,50');
		expect(text(html)).toContain('2 cobros. El más viejo está en mi poder hace 11 días.');
		expect(text(html)).toContain('Sin confirmar');
		expect(text(html)).toContain('Confirmado');
		expect(text(html)).toContain('en mi poder desde ayer');
		expect(html).not.toContain('el plazo para rendir');
	});

	it('warns about cash past the limit, with words and not only color', () => {
		const html = page({ cash: [cash({ overdue: true, daysHeld: 40 })], claims: [] });
		expect(text(html)).toContain('1 cobro pasó el plazo para rendir');
		expect(text(html)).toContain('Pasó el plazo');
	});

	it('lists the notices with their state and links each to its sale', () => {
		const html = page({
			cash: [],
			claims: [
				claim(),
				claim({
					id: 'cl2',
					status: 'in_review',
					operationNumber: null,
					paidAt: '2026-12-09T17:30:00Z',
					installmentNumbers: [1, 2]
				})
			]
		});
		const plain = text(html);
		expect(plain).toContain('Operación 1234A');
		expect(plain).toContain('Esperando la transferencia');
		expect(plain).toContain('cuota 2, del 10/12/2026');
		// Without an operation number the title says when the transfer was made.
		expect(plain).toContain('Transferencia del 09/12/2026 a las 14:30');
		expect(plain).toContain('En revisión');
		expect(plain).toContain('cuotas 1, 2');
		expect(html).toContain('href="/portal/k/ventas/s1"');
		expect(plain).toContain('2 sin confirmar');
		expect(plain).toContain('Qué quiere decir cada estado');
	});

	it('says what to do when there is nothing', () => {
		const plain = text(page({ cash: [], claims: [] }));
		expect(plain).toContain('$ 0,00');
		expect(plain).toContain('No hay efectivo para rendir');
		expect(plain).toContain('No hay transferencias avisadas en esta campaña');
	});

	it('tells an unlinked user to ask for the link', () => {
		expect(text(page({ collector: null, cash: [], claims: [] }))).toContain(
			'Sin cobrador vinculado'
		);
	});
});
