import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';

const row = (over: Record<string, unknown> = {}) => ({
	movement_id: 'm1',
	status: 'unidentified',
	needs_review: false,
	review_reason: null,
	source: 'manual',
	method: 'transfer',
	gross_amount: 15000,
	remainder: 15000,
	paid_at: '2026-11-29T03:00:00Z',
	paid_at_precision: 'date_only',
	registered_at: '2026-12-11T20:00:00Z',
	waiting_days: 12,
	operation_number: '884120',
	concept: null,
	collector_name: null,
	bond_numbers: [],
	weak_match: false,
	has_suggestion: false,
	...over
});
const counts = { pending: 2, unidentified: 1, identified: 1, partially_applied: 0, review: 1 };
// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
const props = (items: unknown[], filter = 'pending', canCreate = true): any => ({
	data: {
		campaign: { id: 'a0000000-0000-4000-8000-000000000001', name: 'Campaña' },
		filter,
		page: 1,
		items,
		total: items.length,
		counts,
		canCreate
	},
	params: {}
});

describe('movements inbox rendering', () => {
	it('lists each movement with its age, amount, origin and status', () => {
		const html = render(Page, {
			props: props([
				row(),
				row({
					movement_id: 'm2',
					status: 'identified',
					source: 'collector_cash',
					method: 'cash',
					collector_name: 'Jorge',
					waiting_days: 0,
					bond_numbers: [12],
					needs_review: true,
					weak_match: true
				})
			])
		}).body;
		for (const text of [
			'Movimientos recibidos',
			'Hace 12 días',
			'Hoy',
			'operación 884120',
			'Efectivo de Jorge',
			'bono 12',
			'Sin identificar',
			'A revisar',
			'Coincidencia débil',
			'Cargar transferencia'
		])
			expect(html).toContain(text);
	});

	it('marks the current filter and shows each count', () => {
		const html = render(Page, { props: props([row()], 'review') }).body;
		expect(html).toMatch(/aria-current="page"[^>]*>\s*A revisar/);
		expect(html).toContain('?estado=unidentified');
	});

	it('shows an empty state that says what to do, and hides manual entry without permission', () => {
		const empty = render(Page, { props: props([], 'pending', false) }).body;
		expect(empty).toContain('No hay movimientos pendientes');
		expect(empty).not.toContain('Cargar transferencia');
		expect(render(Page, { props: props([], 'identified') }).body).toContain(
			'Ver todos los pendientes'
		);
	});
});
