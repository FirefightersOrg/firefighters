import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';
const sale = {
	id: 'sale',
	sold_at: '2026-11-30T15:00:00Z',
	created_at: '2999-01-01T15:00:00Z',
	payment_mode: 'full_payment',
	total_amount: 200,
	buyers: { first_name: 'Ana', phone: '1234', created_by_collector: 'collector' },
	collectors: { display_name: 'Cobrador' },
	bonds: { bond_numbers: [{ number_kind: 'base', number_value: 123 }] }
};
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
const props = (sales: unknown[] = [], form: unknown = null, extra: object = {}): any => ({
	data: {
		campaign: { id: 'a0000000-0000-0000-0000-000000000001', name: 'Campaña' },
		sales,
		total: sales.length,
		page: 1,
		expiry: { expiryDays: 14, warningDays: 3 },
		overdue: 0,
		canEditExpiry: false,
		...extra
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
	it('SAN-179: says when each sale expires, and offers to expire the overdue ones', () => {
		const overdue = { ...sale, id: 'old', created_at: '2000-01-01T15:00:00Z' };
		const soon = {
			...sale,
			id: 'soon',
			created_at: new Date(Date.now() - 12 * 86_400_000).toISOString()
		};
		const html = render(Page, { props: props([sale, overdue, soon], null, { overdue: 1 }) }).body;
		expect(html).toContain('Una venta sin confirmar vence a los 14 días de enviada');
		expect(html).toContain('Se avisa 3 días antes.');
		expect(html).toContain('data-deadline="ok"');
		expect(html).toContain('data-deadline="overdue"');
		expect(html).toContain('data-deadline="soon"');
		expect(html).toContain('Vence en 2 días');
		expect(html).toContain('1 venta pasó el plazo sin confirmarse.');
		expect(html).toContain('?/expire');
		expect(html).toContain('Vencer 1 venta');
		expect(html).not.toContain('?/expiry');
	});
	it('SAN-179: without overdue sales there is no expire button; the settings need campaign.update', () => {
		const html = render(Page, { props: props([sale], null, { canEditExpiry: true }) }).body;
		expect(html).not.toContain('?/expire"');
		expect(html).toContain('?/expiry');
		expect(html).toContain('Plazos de las ventas pendientes');
		expect(html).toMatch(/name="expiryDays"[^>]*value="14"|value="14"[^>]*name="expiryDays"/);
	});
});
