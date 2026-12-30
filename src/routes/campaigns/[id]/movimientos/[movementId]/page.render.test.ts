import { describe, expect, it, vi } from 'vitest';
import { render } from 'svelte/server';
vi.mock('$app/state', () => ({ page: { url: new URL('http://localhost/x') } }));
import Page from './+page.svelte';

const allocation = (over: Record<string, unknown> = {}) => ({
	id: 'a1',
	kind: 'installment',
	status: 'proposed',
	amount: 10000,
	method: 'manual',
	reason: null,
	refund_reference: null,
	sale_id: 's1',
	installment_number: 5,
	due_date: '2027-01-10',
	bond_numbers: [1],
	buyer_name: 'Miguel Gómez',
	collector_name: 'Jorge',
	payment_id: null,
	identified_at: '2026-12-11T20:00:00Z',
	released_at: null,
	release_reason: null,
	...over
});
const movement = (over: Record<string, unknown> = {}) => ({
	id: 'm1',
	campaign_id: null,
	status: 'unidentified',
	needs_review: false,
	review_reason: null,
	review_discrepancy: false,
	source: 'manual',
	method: 'transfer',
	gross_amount: 15000,
	provider_fee: null,
	net_amount: null,
	remainder: 15000,
	paid_at: '2026-11-29T03:00:00Z',
	paid_at_precision: 'date_only',
	registered_at: '2026-12-11T20:00:00Z',
	operation_number: null,
	receiving_account: null,
	concept: 'De Gómez',
	verification: 'unverified',
	custody: null,
	collector_note: null,
	collector_name: null,
	reported_collector_id: null,
	reported_collector_name: null,
	reversed_at: null,
	reversal_reason: null,
	...over
});
const can = { identify: true, confirm: true, reject: true };
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
const props = (detail: any, extra: Record<string, unknown> = {}, form: unknown = null): any => ({
	data: {
		campaign: { id: 'a0000000-0000-4000-8000-000000000001', name: 'Campaña' },
		detail: { allocations: [], claims: [], payer_visible: false, payer: null, ...detail },
		lookup: null,
		can,
		...extra
	},
	form,
	params: {}
});

describe('movement detail rendering', () => {
	it('an unidentified movement offers to identify it and shows what is left', () => {
		const html = render(Page, { props: props({ movement: movement() }) }).body;
		for (const text of [
			'Transferencia de',
			'Resta asignar',
			'Identificar',
			'Número de bono',
			'De Gómez'
		])
			expect(html).toContain(text);
		expect(html).not.toContain('Confirmar movimiento');
		expect(html).not.toContain('Quién pagó');
	});

	it('an identified movement leads with confirmation and lists the proposal', () => {
		const html = render(Page, {
			props: props({
				movement: movement({ status: 'identified', remainder: 0 }),
				allocations: [allocation()]
			})
		}).body;
		for (const text of [
			'Confirmar movimiento',
			'Bono 1, cuota 5',
			'Miguel Gómez',
			'Propuesta',
			'Liberar la asignación'
		])
			expect(html).toContain(text);
		expect(html).not.toContain('Número de bono');
	});

	it('a movement in review cannot be confirmed and says why', () => {
		const html = render(Page, {
			props: props({
				movement: movement({
					status: 'identified',
					remainder: 0,
					needs_review: true,
					review_reason: 'Otro cobrador'
				}),
				allocations: [allocation()]
			})
		}).body;
		expect(html).toContain('Este movimiento está en revisión');
		expect(html).toContain('Otro cobrador');
		expect(html).toContain('Quitar la revisión');
		expect(html).not.toContain('Confirmar movimiento');
	});

	it('shows the payer only when allowed', () => {
		const payer = {
			holder_name: 'PAZ ROSA',
			tax_id: '20123456786',
			cbu: null,
			alias: null,
			status: 'active'
		};
		expect(
			render(Page, { props: props({ movement: movement(), payer_visible: true, payer }) }).body
		).toContain('PAZ ROSA');
	});

	it('shows the found sale with its open installments as amounts to apply', () => {
		const html = render(Page, {
			props: props(
				{ movement: movement() },
				{
					lookup: {
						bond: '77',
						error: null,
						sale: {
							sale_id: 's1',
							status: 'active',
							bond_numbers: [77],
							buyer_name: 'Rosa Paz',
							collector_name: 'Jorge',
							installments: [
								{ id: 'i1', number: 1, due_date: '2026-12-01', amount: 10000, open: 10000 },
								{ id: 'i2', number: 2, due_date: '2027-01-01', amount: 10000, open: 10000 }
							]
						}
					}
				}
			)
		}).body;
		expect(html).toContain('Bono 77');
		expect(html).toContain('Cuota 1');
		expect(html).toContain('Asignar al bono');
		// The remainder (15 000) fills the first installment and then part of the second.
		expect(html).toMatch(/name="amount-i1"[^>]*value="10000"|value="10000"[^>]*name="amount-i1"/);
		expect(html).toMatch(/name="amount-i2"[^>]*value="5000"|value="5000"[^>]*name="amount-i2"/);
	});

	it('without permissions it only shows the facts', () => {
		const html = render(Page, {
			props: props(
				{ movement: movement() },
				{ can: { identify: false, confirm: false, reject: false } }
			)
		}).body;
		expect(html).not.toContain('Número de bono');
		expect(html).not.toContain('no corresponde»');
	});

	describe('cash eligibility date (S1-14)', () => {
		const cashMovement = movement({
			status: 'confirmed',
			source: 'collector_cash',
			method: 'cash',
			registered_at: '2026-12-02T15:00:00Z'
		});
		const eligibility = (over: Record<string, unknown> = {}) => ({
			registeredDay: '2026-12-02',
			payments: [
				{
					paymentId: 'p1',
					paymentDate: '2026-12-01',
					countsFromDate: '2026-12-02',
					overridden: false,
					settlementStatus: 'open',
					...over
				}
			]
		});
		const overrideCan = { ...can, overrideEligibility: true, overrideClosed: false };
		it('says from when the cash counts and offers the override within its bounds', () => {
			const html = render(Page, {
				props: props({ movement: cashMovement }, { eligibility: eligibility(), can: overrideCan })
			}).body;
			expect(html).toContain('Fecha para los sorteos');
			expect(html).toContain('desde el día en que el cobrador lo registró');
			expect(html).toContain('Cambiar la fecha para los sorteos');
			expect(html).toContain('min="2026-12-01"');
			expect(html).toContain('max="2026-12-02"');
			expect(html).toContain('Informe de cambios de fecha');
		});
		it('in a closed settlement only an admin may change it', () => {
			const html = render(Page, {
				props: props(
					{ movement: cashMovement },
					{ eligibility: eligibility({ settlementStatus: 'closed' }), can: overrideCan }
				)
			}).body;
			expect(html).not.toContain('action="?/eligibility"');
			expect(html).toContain('solo un administrador puede cambiar esta fecha');
		});
		it('nothing to change when it already counts from the declared day', () => {
			const html = render(Page, {
				props: props(
					{ movement: cashMovement },
					{
						eligibility: eligibility({ countsFromDate: '2026-12-01', overridden: true }),
						can: overrideCan
					}
				)
			}).body;
			expect(html).toContain('Fecha cambiada');
			expect(html).not.toContain('action="?/eligibility"');
		});
	});

	it('SAN-221: offers to clear the campaign only without live allocations', () => {
		const free = render(Page, {
			props: props({
				movement: movement({ campaign_id: 'c1', status: 'unidentified' }),
				allocations: []
			})
		}).body;
		expect(free).toContain('Quitar de esta campaña');
		const busy = render(Page, {
			props: props({
				movement: movement({ campaign_id: 'c1', status: 'identified' }),
				allocations: [allocation({ status: 'proposed' })]
			})
		}).body;
		expect(busy).not.toContain('data-campaign-clear');
	});
});

describe('SAN-254: the collector who reported the movement', () => {
	const pedro = 'a0000000-0000-4000-8000-000000000009';
	const collectors = [{ id: pedro, displayName: 'Pedro' }];

	it('shows who reported it and offers to change it', () => {
		const html = render(Page, {
			props: props(
				{ movement: movement({ reported_collector_id: pedro, reported_collector_name: 'Pedro' }) },
				{ collectors, can: { ...can, reportCollector: true } }
			)
		}).body;
		expect(html).toContain('Cobrador que avisó');
		expect(html).toContain('Cambiar el cobrador que avisó');
		expect(html).toContain('action="?/reported"');
	});

	it('offers to record it when nobody did, and hides the form without permission', () => {
		const html = render(Page, {
			props: props({ movement: movement() }, { collectors, can: { ...can, reportCollector: true } })
		}).body;
		expect(html).toContain('Anotar qué cobrador avisó');
		const hidden = render(Page, {
			props: props(
				{ movement: movement() },
				{ collectors, can: { ...can, reportCollector: false } }
			)
		}).body;
		expect(hidden).not.toContain('action="?/reported"');
	});

	it('keeps a deactivated collector among the options, so saving does not clear it', () => {
		const html = render(Page, {
			props: props(
				{
					movement: movement({
						reported_collector_id: 'a0000000-0000-4000-8000-000000000008',
						reported_collector_name: 'Juan de baja'
					})
				},
				{ collectors, can: { ...can, reportCollector: true } }
			)
		}).body;
		expect(html).toMatch(
			/<option[^>]*value="a0000000-0000-4000-8000-000000000008"[^>]*>Juan de baja/
		);
	});
});
