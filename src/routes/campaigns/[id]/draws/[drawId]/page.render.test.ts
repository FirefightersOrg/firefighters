/* eslint-disable @typescript-eslint/no-explicit-any */
import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';
const data = (status: string, type = 'monthly', legacy = false) => ({
	campaign: { id: 'c', name: 'Campaign', installmentCount: 10 },
	draw: {
		id: 'd',
		name: 'Draw',
		drawType: type,
		drawDate: '2026-12-01',
		paymentCutoffAt: '2026-11-30T00:00:00-03:00',
		requiredInstallmentNumber: 2,
		eligibilityRule: {},
		status
	},
	roster:
		status === 'scheduled' ? null : { status: status === 'roster_frozen' ? 'frozen' : 'generated' },
	hasLegacyExtras: legacy,
	reasonMax: 1000,
	can: {
		edit: status === 'scheduled',
		annul:
			status === 'scheduled' ||
			(status === 'roster_generated' && type === 'extraordinary_full_payment'),
		generate: status === 'scheduled',
		regenerate: status === 'roster_generated',
		freeze: status === 'roster_generated',
		complete: status === 'roster_frozen'
	}
});
describe('draw detail render', () => {
	it.each(['scheduled', 'roster_frozen'])(
		'hides lifecycle controls without permission on %s',
		(status) => {
			const value = data(status);
			value.can.annul = false;
			value.can.complete = false;
			const body = render(Page, { props: { data: value, form: null } as any }).body;
			expect(body).not.toContain('action="?/annul"');
			expect(body).not.toContain('action="?/complete"');
			if (status === 'scheduled') expect(body).toContain('Editar sorteo programado');
		}
	);
	it('offers generated extraordinary annulment but not ordinary or frozen annulment', () => {
		for (const [status, type, allowed] of [
			['roster_generated', 'extraordinary_full_payment', true],
			['roster_generated', 'monthly', false],
			['roster_frozen', 'extraordinary_full_payment', false]
		] as const) {
			const body = render(Page, { props: { data: data(status, type), form: null } as any }).body;
			expect(body.includes('Anular sorteo')).toBe(allowed);
			// New rosters use the bonds' own numbers (SAN-152): no extras copy.
			expect(/libera los\s+números extra/.test(body)).toBe(false);
		}
	});
	it('shows the extras release copy only for legacy rosters with extras', () => {
		const body = render(Page, {
			props: {
				data: data('roster_generated', 'extraordinary_full_payment', true),
				form: null
			} as any
		}).body;
		expect(body).toMatch(/libera los\s+números/);
		expect(body).toContain('anterior al cambio');
	});
	it.each(['final', 'extraordinary_full_payment'])(
		'shows the full payment rule on a %s draw (SAN-246)',
		(type) => {
			const final = render(Page, {
				props: { data: data('scheduled', type), form: null } as any
			}).body;
			expect(final).toContain('Solo participan los bonos pagados en su totalidad.');
			expect(final).not.toContain('Cuota requerida</dt>');
			expect(final).not.toContain('name="requiredInstallmentNumber"');
			expect(final).toContain('name="consolationRequiredInstallmentNumber"');
			const monthly = render(Page, { props: { data: data('scheduled'), form: null } as any }).body;
			expect(monthly).not.toContain('Solo participan los bonos pagados en su totalidad.');
			expect(monthly).toContain('name="requiredInstallmentNumber"');
		}
	);
	it('renders scheduled actions', () => {
		const body = render(Page, { props: { data: data('scheduled'), form: null } as any }).body;
		expect(body).toContain('Editar sorteo programado');
		expect(body).toContain('Generar padrón');
		expect(body).toContain('Anular sorteo');
	});
	it('converts a UTC cutoff instant near midnight to the Buenos Aires wall clock', () => {
		const value = data('scheduled');
		value.draw.paymentCutoffAt = '2026-11-20T02:30:00+00:00';
		const body = render(Page, { props: { data: value, form: null } as any }).body;
		expect(body).toContain('19/11/2026, 23:30 (hora de Buenos Aires)');
		expect(body).toContain('value="2026-11-19T23:30"');
	});
	it('renders generated actions and consolation warning', () => {
		expect(
			render(Page, { props: { data: data('roster_generated'), form: null } as any }).body
		).toContain('Congelar padrón');
		expect(
			render(Page, { props: { data: data('scheduled', 'consolation'), form: null } as any }).body
		).toMatch(/premios de los sorteos\s+anteriores/);
	});
	it('offers completion only on a frozen draw (SAN-123)', () => {
		const frozen = render(Page, { props: { data: data('roster_frozen'), form: null } as any }).body;
		expect(frozen).toContain('action="?/complete"');
		expect(frozen).toContain('Cuando todos los premios estén resueltos');
		expect(
			render(Page, { props: { data: data('roster_generated'), form: null } as any }).body
		).not.toContain('action="?/complete"');
		expect(
			render(Page, { props: { data: data('completed'), form: null } as any }).body
		).not.toContain('action="?/complete"');
	});
	describe('the next step (UX plan PR 16)', () => {
		const body = (status: string, extra: Record<string, unknown> = {}, can = {}) => {
			const value: any = { ...data(status), ...extra };
			value.can = { ...value.can, loadWinner: true, ...can };
			return render(Page, { props: { data: value, form: null } as any }).body;
		};
		/** The step marked as current, and the text of the primary buttons and links of the page. */
		const current = (html: string) => html.match(/aria-current="step" data-step="(\w+)"/)?.[1];
		const primaries = (html: string) =>
			[...html.matchAll(/<(?:a|button)[^>]*bg-primary [^>]*>([\s\S]*?)<\/(?:a|button)>/g)].map(
				(match) => match[1].replace(/<[^>]+>/g, '').trim()
			);
		const counts = (extra: Record<string, number>) => ({
			total: 0,
			unresolved: 0,
			resolved: 0,
			pendingDelivery: 0,
			...extra
		});

		it('scheduled: generating the roster is the one primary button', () => {
			const html = body('scheduled');
			expect(current(html)).toBe('generate');
			expect(primaries(html)).toEqual(['Generar padrón']);
			expect(html).toContain('Sorteo mensual del 01/12/2026');
		});
		it('generated: freezing is the primary button, and it says it is definitive', () => {
			const html = body('roster_generated');
			expect(current(html)).toBe('freeze');
			expect(primaries(html)).toEqual(['Congelar padrón']);
			expect(html).toContain('Congelar es definitivo');
			expect(html).toContain('Regenerar padrón');
			expect(html).toContain('Ver padrón');
		});
		it('frozen with prizes waiting: the winners are the primary button, and completion is not offered', () => {
			const html = body('roster_frozen', {
				prizes: counts({ total: 2, unresolved: 1, resolved: 1 })
			});
			expect(current(html)).toBe('winners');
			expect(primaries(html)).toEqual(['Cargar ganadores']);
			expect(html).toContain('Falta resolver 1 de 2 premios.');
			expect(html).not.toContain('action="?/complete"');
			expect(html).toMatch(/href="\/campaigns\/c\/draws\/d\/winners"/);
		});
		it('frozen, read without the permission to load winners: the button says «Ver»', () => {
			const html = body('roster_frozen', { prizes: counts({}) }, { loadWinner: false });
			expect(primaries(html)).toEqual(['Ver ganadores y premios']);
		});
		it('frozen with every prize resolved: completing the draw is the primary button', () => {
			const html = body('roster_frozen', { prizes: counts({ total: 2, resolved: 2 }) });
			expect(current(html)).toBe('complete');
			expect(primaries(html)).toEqual(['Completar sorteo']);
			expect(html).toContain('Ver ganadores y premios');
		});
		it('completed: no step is current; a prize to hand over is the primary button', () => {
			const pending = body('completed', {
				prizes: counts({ total: 2, resolved: 2, pendingDelivery: 1 })
			});
			expect(current(pending)).toBeUndefined();
			expect(primaries(pending)).toEqual(['Registrar la entrega del premio']);
			const done = body('completed', { prizes: counts({ total: 2, resolved: 2 }) });
			expect(primaries(done)).toEqual([]);
			expect(done).toContain('Sorteo realizado.');
		});
		it('annulled: no steps, the reason instead', () => {
			const value: any = data('annulled');
			value.draw.annulReason = 'Se suspendió la cena';
			value.draw.annulledAt = '2026-11-20T15:00:00Z';
			const html = render(Page, { props: { data: value, form: null } as any }).body;
			expect(html).not.toContain('data-draw-steps');
			expect(html).toContain('Sorteo anulado');
			expect(html).toContain('Motivo: Se suspendió la cena');
		});
	});
	it('hides actions in a terminal state', () =>
		expect(render(Page, { props: { data: data('closed'), form: null } as any }).body).not.toContain(
			'Generar padrón'
		));
	describe('stale roster (SAN-182)', () => {
		const stale = {
			rosterId: 'r',
			generatedAt: '2026-11-30T23:58:46-03:00',
			changedBonds: 1,
			nowEligible: 1,
			noLongerEligible: 0
		};
		it('warns on the record and, more visibly, in the freeze confirmation', () => {
			const value: any = data('roster_generated');
			value.staleRoster = stale;
			const body = render(Page, { props: { data: value, form: null } as any }).body;
			expect(body).toContain('El padrón está desactualizado');
			expect(body).toContain('1 bono quedaría habilitado');
			expect(body).toContain('Regenerar el padrón antes de congelarlo.');
			expect(body).toContain('Este padrón no refleja los últimos cambios');
			expect(body).toContain('Conviene regenerarlo primero.');
			// advisory only: freezing stays available
			expect(body).toContain('action="?/freeze"');
		});
		it('says nothing when the roster matches', () => {
			const body = render(Page, {
				props: { data: data('roster_generated'), form: null } as any
			}).body;
			expect(body).not.toContain('desactualizado');
			expect(body).not.toContain('data-stale-freeze');
		});
	});
	describe('SAN-178', () => {
		const late = (payments: number) => ({
			payments,
			unconfirmed: 0,
			detail: true,
			amount: 500 * payments,
			items: [
				{
					paymentId: 'p1',
					movementId: 'm1',
					paymentDate: '2026-11-29',
					countsFromDate: '2026-12-02',
					amount: 500,
					collector: 'Ana',
					bond: '0068',
					confirmed: true,
					salePending: false
				}
			]
		});
		it('lists cash reported after the cutoff, with a link when movements can be opened', () => {
			const value: any = data('roster_generated');
			value.lateReported = late(1);
			value.canOpenMovements = true;
			const body = render(Page, { props: { data: value, form: null } as any }).body;
			expect(body).toContain('Cobros informados después del corte');
			expect(body).toMatch(
				/1 cobro en efectivo, por \$\s500, tiene fecha de pago anterior al corte pero se informó después\./
			);
			expect(body).toMatch(/pagado el 29\/11\/2026,\s+informado el\s+02\/12\/2026/);
			expect(body).toContain('href="/campaigns/c/movimientos/m1"');
			expect(body).not.toContain('Se muestran los primeros');
		});
		it('names the bond, and marks what the office has not confirmed yet', () => {
			const value: any = data('roster_generated');
			value.lateReported = {
				...late(2),
				unconfirmed: 2,
				items: [
					{ ...late(1).items[0], paymentId: null, movementId: 'm2', confirmed: false },
					{
						...late(1).items[0],
						paymentId: null,
						movementId: 'm3',
						bond: '0070 / 0071',
						confirmed: false,
						salePending: true
					}
				]
			};
			value.canOpenMovements = true;
			const body = render(Page, { props: { data: value, form: null } as any }).body;
			expect(body).toMatch(/Bono 0068,\s+Ana:/);
			expect(body).toContain('Bono 0070 / 0071');
			expect(body).toMatch(/Sin confirmar\./);
			expect(body).toContain('Sin confirmar: primero hay que confirmar la venta.');
			expect(body).toContain('data-late-item="unconfirmed"');
			expect(body).toContain('Con el padrón congelado ya no se pueden habilitar.');
		});
		it('a reader without financial or movement access sees only the counts', () => {
			const value: any = data('roster_generated');
			value.lateReported = { payments: 3, unconfirmed: 1, detail: false, amount: null, items: [] };
			const body = render(Page, { props: { data: value, form: null } as any }).body;
			expect(body).toContain(
				'3 cobros en efectivo tienen fecha de pago anterior al corte pero se informaron después.'
			);
			expect(body).toContain('1 todavía no está confirmado.');
			expect(body).toContain(
				'El detalle de cada cobro lo ven quienes pueden consultar movimientos'
			);
			expect(body).not.toContain('Ver movimiento');
			expect(body).not.toMatch(/\$\s?\d/);
		});
		it('says when the list is cut and hides the link without movement.view', () => {
			const value: any = data('roster_generated');
			value.lateReported = late(60);
			value.canOpenMovements = false;
			const body = render(Page, { props: { data: value, form: null } as any }).body;
			expect(body).toMatch(/60 cobros en efectivo, por \$\s30\.000, tienen fecha/);
			expect(body).toContain('Se muestran los primeros 1.');
			expect(body).not.toContain('Ver movimiento');
		});
		it('asks for a reason in the freeze form only when the page says it is needed', () => {
			const after: any = data('roster_generated');
			after.freezeNeedsReason = true;
			const body = render(Page, {
				props: {
					data: after,
					form: { form: 'freeze', values: { reason: 'Atraso' }, errors: { reason: ['Falta'] } }
				} as any
			}).body;
			expect(body).toContain('Motivo para congelar');
			expect(body).toContain('Hace falta desde el día del sorteo');
			expect(body).toContain('Atraso');
			expect(body).toContain('Falta');
			const before = render(Page, {
				props: { data: data('roster_generated'), form: null } as any
			}).body;
			expect(before).not.toContain('Motivo para congelar');
		});
	});
});
