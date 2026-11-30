import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';
const sale = {
	id: 'sale',
	sold_at: '2026-11-30T15:00:00Z',
	payment_mode: 'full_payment',
	total_amount: 200,
	buyers: { first_name: 'Ana', phone: '1234', created_by_collector: 'collector' },
	collectors: { display_name: 'Cobrador' },
	bonds: { bond_numbers: [{ number_kind: 'base', number_value: 123 }] }
};
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
const props = (sales: unknown[] = [], form: unknown = null): any => ({
	data: {
		campaign: { id: 'a0000000-0000-0000-0000-000000000001', name: 'Campaña' },
		sales,
		total: sales.length,
		page: 1
	},
	form,
	params: {}
});
describe('staff pending sales rendering', () => {
	it('shows pending data, collector-created buyer and both audited actions', () => {
		const html = render(Page, { props: props([sale]) }).body;
		for (const text of [
			'Ventas por confirmar',
			'Ana',
			'Cobrador',
			'Comprador creado por un cobrador',
			'Confirmar venta',
			'Motivo del rechazo',
			'Rechazar venta'
		])
			expect(html).toContain(text);
		expect(html).toContain('?/confirm');
		expect(html).toContain('?/reject');
	});
	it('shows empty state and confirmation/rejection result', () => {
		expect(render(Page, { props: props() }).body).toContain('No hay ventas por confirmar');
		expect(
			render(Page, { props: props([], { success: true, message: 'Venta confirmada.' }) }).body
		).toContain('Venta confirmada.');
		expect(render(Page, { props: props([], { message: 'Motivo requerido.' }) }).body).toContain(
			'Motivo requerido.'
		);
	});
});
