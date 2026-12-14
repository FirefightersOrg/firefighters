import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';
import { mapCampaignRow } from '$lib/server/repositories/campaigns';
import {
	buildAgingMatrix,
	totalCashInCustody,
	totalConfirmedUnsettled,
	totalSettlementDelay
} from '$lib/domain/received-money-reports';
import { campaignRow, CAMPAIGN_ID } from '../../../test-helpers';

const ZERO = {
	grossAmount: '0.00',
	appliedInstallments: '0.00',
	proposedInstallments: '0.00',
	returnedAmount: '0.00',
	notApplicableAmount: '0.00',
	remainder: '0.00',
	livePayments: '0.00',
	allocationDifference: '0.00',
	paymentDifference: '0.00'
};

function page(view: string, populated = true, canExport = false) {
	const aging = populated
		? [
				{
					ageBucket: '8_15' as const,
					status: 'unidentified' as const,
					movementCount: 2,
					remainderTotal: '1234.50',
					withoutCampaignCount: 1
				}
			]
		: [];
	const cash = populated
		? [
				{
					collectorId: 'c1',
					collectorName: 'Ana <script>',
					movementCount: 2,
					totalAmount: '70.00',
					oldestDaysHeld: 45,
					overdueCount: 1
				}
			]
		: [];
	const delay = populated
		? [
				{
					collectorId: 'c1',
					collectorName: 'Ana',
					paymentCount: 1,
					totalAmount: '50.00',
					averageDays: '5.0',
					maxDays: 5
				}
			]
		: [];
	const unsettled = populated
		? [
				{
					collectorId: 'c1',
					collectorName: 'Ana',
					paymentCount: 1,
					totalAmount: '50.00',
					oldestAgeDays: 1,
					estimatedCommission: '10.00'
				}
			]
		: [];
	return render(Page, {
		props: {
			data: {
				campaign: mapCampaignRow(campaignRow()),
				view,
				canExport,
				page: 1,
				aging: buildAgingMatrix(aging),
				cash: { rows: cash, totals: totalCashInCustody(cash) },
				delay: { rows: delay, totals: totalSettlementDelay(delay) },
				unsettled: { rows: unsettled, totals: totalConfirmedUnsettled(unsettled) },
				reconciliation: {
					rows: populated
						? [
								{
									movementId: 'm1',
									status: 'confirmed' as const,
									method: 'transfer' as const,
									paidAt: '2027-03-01T13:00:00Z',
									collectorName: 'Ana',
									bondNumbers: [77, 88],
									...ZERO,
									remainder: '10.00',
									allocationDifference: '10.00',
									paymentDifference: '0.25'
								}
							]
						: [],
					totals: { movementCount: 3, ...ZERO }
				}
			},
			params: { id: CAMPAIGN_ID }
		} as never
	}).body;
}

describe('received money report views', () => {
	it.each(['aging', 'cash', 'delay', 'unsettled', 'reconciliation'])(
		'renders just view %s',
		(view) => {
			const body = page(view);
			expect(body.match(/id="report-title"/g)).toHaveLength(1);
			expect(body).toContain('Vistas del reporte');
			expect(body).toContain(`view=${view}`);
			expect(body).not.toContain('<script>');
			expect(body).not.toMatch(/payer|pagador|titular|CBU/i);
		}
	);

	it('formats days, ARS and counts for es-AR', () => {
		expect(page('aging')).toContain('1.234,50');
		expect(page('aging')).toContain('8 a 15 días');
		expect(page('cash')).toContain('45 días');
		expect(page('delay')).toContain('5 días');
		expect(page('unsettled')).toContain('Comisión estimada');
	});

	it('keeps cents in the reconciliation and lists bonds, not payers', () => {
		const body = page('reconciliation');
		expect(body).toContain('0,25');
		expect(body).toContain('N.º 77, N.º 88');
	});

	it('shows an explicit empty state in each report', () => {
		expect(page('aging', false)).toContain('No hay movimientos pendientes.');
		expect(page('cash', false)).toContain('Ningún cobrador tiene efectivo declarado sin rendir.');
		expect(page('delay', false)).toContain('Todavía no se rindió ningún pago de movimientos.');
		expect(page('unsettled', false)).toContain('No hay pagos confirmados esperando una rendición.');
		expect(page('reconciliation', false)).toContain('no hay diferencias');
	});

	it.each([
		['aging', 'movement-inbox-aging'],
		['cash', 'movement-cash-in-custody'],
		['delay', 'movement-settlement-delay'],
		['unsettled', 'movement-confirmed-unsettled'],
		['reconciliation', 'movement-reconciliation']
	])('shows the CSV and Excel links of view %s only with permission to export', (view, key) => {
		const body = page(view, true, true);
		expect(body).toContain(`/reports/export/${key}?format=csv`);
		expect(body).toContain(`/reports/export/${key}?format=xlsx`);
		expect(body).toContain('Exportar CSV');
		expect(page(view, true, false)).not.toContain('/reports/export/');
	});
});
