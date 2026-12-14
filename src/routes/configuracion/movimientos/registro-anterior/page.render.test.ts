import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';

const campaign = (over: Record<string, unknown> = {}) => ({
	campaignId: 'c1',
	campaignName: 'Campaña 2026',
	confirmedPayments: 12,
	confirmedAmount: 1200,
	appliedAmount: 1200,
	withoutMovement: 0,
	mismatched: 0,
	pendingInSettlement: 0,
	collectorDrafts: 0,
	ok: true,
	...over
});
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
const props = (state: Record<string, unknown>, form: unknown = null): any => ({
	data: {
		state: { enabled: true, cutoverAt: null, campaigns: [campaign()], ready: true, ...state },
		requestKey: 'k'
	},
	form,
	params: {}
});

describe('legacy register page (SAN-218)', () => {
	it('ready: offers the cutover with a reason and a confirmation', () => {
		const html = render(Page, { props: props({}) }).body;
		expect(html).toContain('El camino anterior está habilitado');
		expect(html).toContain('Cuadra');
		expect(html).toContain('action="?/cutover"');
		expect(html).toContain('Confirmo que el ciclo de rendición con los dos caminos terminó.');
		expect(html).not.toContain('data-legacy-todo');
	});
	it('blocked: says what is left and offers no cutover', () => {
		const html = render(Page, {
			props: props({
				ready: false,
				campaigns: [campaign({ ok: false, collectorDrafts: 2, pendingInSettlement: 1 })]
			})
		}).body;
		expect(html).toContain('Falta resolver');
		expect(html).toContain('Cobros enviados por cobradores sin procesar');
		expect(html).toContain('Pagos pendientes en una rendición abierta');
		expect(html).not.toContain('action="?/cutover"');
		expect(html).toContain('data-cutover-blocked');
		expect(html).toContain('action="?/backfill"');
	});
	it('after the cutover: offers to restore it', () => {
		const html = render(Page, {
			props: props({ enabled: false, cutoverAt: '2026-12-20T13:00:00Z' })
		}).body;
		expect(html).toContain('El camino anterior está cerrado');
		expect(html).toContain('action="?/restore"');
		expect(html).not.toContain('action="?/cutover"');
	});
});
