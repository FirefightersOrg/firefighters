import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';
import { NO_DRAW_ALERTS, type DrawAlerts } from '$lib/domain/movements';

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
	reported_collector_name: null,
	...over
});
const counts = { pending: 2, unidentified: 1, identified: 1, partially_applied: 0, review: 1 };
const props = (
	items: unknown[],
	filter = 'pending',
	canCreate = true,
	alerts: DrawAlerts = NO_DRAW_ALERTS
	// eslint-disable-next-line @typescript-eslint/no-explicit-any -- SSR fixture
): any => ({
	data: {
		alerts,
		failedEvents: [],
		failedTotal: 0,
		canConfirmSales: true,
		campaign: { id: 'a0000000-0000-4000-8000-000000000001', name: 'Campaña' },
		filter,
		filters: { cobrador: '', bono: '', q: '' },
		collectors: [],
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
	describe('draw alerts (S1-14)', () => {
		const alerts: DrawAlerts = {
			beforeCutoff: [
				{
					drawId: 'd0000000-0000-4000-8000-000000000001',
					name: 'Sorteo de diciembre',
					drawDate: '2026-12-20',
					paymentCutoffAt: '2026-12-18T23:59:59-03:00',
					movements: 3,
					amount: 175000
				}
			],
			pendingSale: {
				movements: 1,
				sales: 1,
				amount: 25000,
				oldestRegisteredAt: '2026-12-10T15:00:00Z'
			}
		};
		it('names each open draw with its cutoff, and the movements waiting on a pending sale', () => {
			const html = render(Page, { props: props([row()], 'pending', true, alerts) }).body;
			expect(html).toContain('Movimientos con fecha anterior al corte de un sorteo');
			expect(html).toContain('Sorteo de diciembre');
			expect(html).toContain('3 movimientos sin confirmar');
			expect(html).toContain('/draws/d0000000-0000-4000-8000-000000000001');
			expect(html).toContain('Confirmarlos antes de congelar el padrón');
			expect(html).toContain('1 movimiento está asignado a 1 venta pendiente de confirmación');
			expect(html).toContain('No se puede confirmar hasta que se confirme la venta');
			expect(html).toContain('Ventas por confirmar');
		});
		it('says nothing when there is nothing to warn about', () => {
			const html = render(Page, { props: props([row()]) }).body;
			expect(html).not.toContain('data-draw-alerts');
		});
	});

	describe('SAN-228: failed automated events', () => {
		const failed = (over: Record<string, unknown> = {}) => ({
			eventId: 'e1',
			source: 'email',
			receivedAt: '2026-12-10T15:00:00Z',
			error: 'unsupported currency',
			grossAmount: 12500.5,
			operationNumber: 'OP77',
			...over
		});
		const withEvents = (failedEvents: unknown[], form?: unknown) => {
			const p = props([]);
			p.data.failedEvents = failedEvents;
			p.data.failedTotal = failedEvents.length;
			if (form) p.form = form;
			return render(Page, { props: p }).body;
		};

		it('renders nothing when there are no failed events', () => {
			const html = withEvents([]);
			expect(html).not.toContain('Ingresos automáticos que fallaron');
			expect(html).not.toContain('Volver a procesar');
		});

		it('lists each event with the error in Spanish, and a dismissal form', () => {
			const html = withEvents([failed()]);
			expect(html).toContain('Ingresos automáticos que fallaron');
			expect(html).toContain('Aviso del banco');
			expect(html).toContain('La moneda no es pesos argentinos.');
			expect(html).toContain('12.500,50');
			expect(html).toContain('OP77');
			expect(html).not.toContain('Volver a procesar');
			expect(html).toContain('se procesa solo');
			expect(html).toContain('action="?/dismiss"');
			expect(html).toContain('Descartar ingreso');
			expect(html).toContain('Motivo');
			expect(html).toContain('name="requestId"');
			expect(html).not.toContain('data-failed-cap');
		});

		it('says how many are shown when there are more', () => {
			const p = props([]);
			p.data.failedEvents = [failed()];
			p.data.failedTotal = 61;
			expect(render(Page, { props: p }).body).toContain(
				'Se muestran 1 de 61 ingresos que fallaron.'
			);
		});

		it('shows the result of a dismissal', () => {
			expect(
				withEvents([failed()], { success: true, message: 'Se descartó el ingreso.' })
			).toContain('Se descartó el ingreso.');
			const html = withEvents([failed()], {
				success: false,
				eventId: 'e1',
				message: 'Escribir el motivo.'
			});
			expect(html).toContain('Escribir el motivo.');
		});

		it('links «Cargar transferencia» only for who can create movements', () => {
			const p = props([], 'pending', true);
			p.data.failedEvents = [failed()];
			expect(render(Page, { props: p }).body).toContain('movimientos/nuevo');
			const q = props([], 'pending', false);
			q.data.failedEvents = [failed()];
			expect(render(Page, { props: q }).body).not.toContain('/nuevo"');
		});
	});
});

describe('SAN-254: search and filters', () => {
	const collector = 'c0000000-0000-4000-8000-000000000002';
	const withFilters = (
		filters: Record<string, string>,
		items: unknown[] = [row()],
		filter = 'pending'
	) => {
		const p = props(items, filter);
		p.data.filters = { cobrador: '', bono: '', q: '', ...filters };
		p.data.collectors = [{ id: collector, displayName: 'Pedro' }];
		return p;
	};

	it('offers the search, the collector and the bond, and keeps the tab in the form', () => {
		const html = render(Page, { props: withFilters({}, [row()], 'identified') }).body;
		expect(html).toContain('Operación, importe o concepto');
		expect(html).toContain('name="cobrador"');
		expect(html).toContain('name="bono"');
		expect(html).toContain('Pedro');
		expect(html).toMatch(
			/name="estado"[^>]*value="identified"|value="identified"[^>]*name="estado"/
		);
	});

	it('shows the applied filters as chips and keeps them in the tab links', () => {
		const html = render(Page, {
			props: withFilters({ cobrador: collector, bono: '12', q: 'op' })
		}).body;
		expect(html).toContain('Cobrador: Pedro');
		expect(html).toContain('Bono 12');
		expect(html).toContain(`estado=unidentified&amp;cobrador=${collector}&amp;bono=12&amp;q=op`);
	});

	it('names the collector who reported a movement', () => {
		const html = render(Page, {
			props: withFilters({}, [row({ reported_collector_name: 'Pedro' })])
		}).body;
		expect(html).toContain('avisó Pedro');
	});

	it('says nothing matched and offers to clear the filters', () => {
		const html = render(Page, { props: withFilters({ bono: '99' }, []) }).body;
		expect(html).toContain('Ningún movimiento coincide con la búsqueda');
		expect(html).toContain('Quitar los filtros');
		expect(html).not.toContain('No hay movimientos pendientes');
	});
});
