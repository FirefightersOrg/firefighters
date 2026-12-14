import { STATUS_MAP, type StatusMeta } from '$lib/components/ui/status';
import { formatDate, formatMoney, formatNumber } from '$lib/format';
import {
	AGING_STATUSES,
	AGING_STATUS_LABELS,
	formatDays,
	type AgingMatrix,
	type CashInCustodyRow,
	type ConfirmedUnsettledRow,
	type ReconciliationReport,
	type SettlementDelayRow
} from '$lib/domain/received-money-reports';
import { MOVEMENT_METHOD_LABELS } from '$lib/domain/movements';
import type { ReportField, ReportRow } from '$lib/report-views';
import type {
	totalCashInCustody,
	totalConfirmedUnsettled,
	totalSettlementDelay
} from '$lib/domain/received-money-reports';

/** What the page loads (see `+page.server.ts`). */
export interface MovementReportsData {
	aging: AgingMatrix;
	cash: { rows: CashInCustodyRow[]; totals: ReturnType<typeof totalCashInCustody> };
	delay: { rows: SettlementDelayRow[]; totals: ReturnType<typeof totalSettlementDelay> };
	unsettled: {
		rows: ConfirmedUnsettledRow[];
		totals: ReturnType<typeof totalConfirmedUnsettled>;
	};
	reconciliation: ReconciliationReport;
}

interface Model {
	title: string;
	fields: ReportField[];
	rows: ReportRow[];
	totals: { label: string; value: string }[];
	empty: string;
	note?: string;
}

// Exact cents here: a reconciliation difference of a few centavos must not round away.
const money = (value: string) => formatMoney(value);
const field = (key: string, label: string, numeric = false): ReportField => ({
	key,
	label,
	numeric
});
const days = (n: number | string) => formatDays(n);

export function movementModel(
	data: MovementReportsData,
	view: string,
	bondLabel: (numbers: number[]) => string = (n) => n.map((x) => `N.º ${x}`).join(', ')
): Model {
	if (view === 'cash') {
		const fields = [
			field('collectorName', 'Cobrador'),
			field('movementCount', 'Movimientos', true),
			field('totalAmount', 'Efectivo en poder', true),
			field('oldestDaysHeld', 'Más antiguo', true),
			field('overdueCount', 'Vencidos', true)
		];
		const t = data.cash.totals;
		return {
			title: 'Efectivo en poder de cobradores',
			fields,
			rows: data.cash.rows.map((r) => ({
				id: r.collectorId,
				values: {
					collectorName: r.collectorName,
					movementCount: formatNumber(r.movementCount),
					totalAmount: money(r.totalAmount),
					oldestDaysHeld: days(r.oldestDaysHeld),
					overdueCount: formatNumber(r.overdueCount)
				}
			})),
			totals: [
				{ label: 'Efectivo en poder', value: money(t.totalAmount) },
				{ label: 'Movimientos', value: formatNumber(t.movementCount) },
				{ label: 'Vencidos', value: formatNumber(t.overdueCount) },
				{ label: 'Más antiguo', value: days(t.oldestDaysHeld) }
			],
			empty: 'Ningún cobrador tiene efectivo declarado sin rendir.',
			note: 'Vence cuando el efectivo supera los días sin rendir de la configuración de movimientos. Los días se cuentan desde que se registró el movimiento.'
		};
	}
	if (view === 'delay') {
		const fields = [
			field('collectorName', 'Cobrador'),
			field('paymentCount', 'Pagos rendidos', true),
			field('averageDays', 'Demora promedio', true),
			field('maxDays', 'Demora máxima', true),
			field('totalAmount', 'Total', true)
		];
		const t = data.delay.totals;
		return {
			title: 'Demora de rendición por cobrador',
			fields,
			rows: data.delay.rows.map((r) => ({
				id: r.collectorId,
				values: {
					collectorName: r.collectorName,
					paymentCount: formatNumber(r.paymentCount),
					averageDays: days(r.averageDays),
					maxDays: days(r.maxDays),
					totalAmount: money(r.totalAmount)
				}
			})),
			totals: [
				{ label: 'Pagos rendidos', value: formatNumber(t.paymentCount) },
				{ label: 'Demora promedio', value: days(t.averageDays) },
				{ label: 'Demora máxima', value: days(t.maxDays) },
				{ label: 'Total', value: money(t.totalAmount) }
			],
			empty: 'Todavía no se rindió ningún pago de movimientos.',
			note: 'Días entre la fecha de pago y la fecha de la rendición, en fechas de Buenos Aires. Solo pagos confirmados de movimientos ya rendidos.'
		};
	}
	if (view === 'unsettled') {
		const fields = [
			field('collectorName', 'Cobrador'),
			field('paymentCount', 'Pagos', true),
			field('totalAmount', 'Monto', true),
			field('oldestAgeDays', 'Más antiguo', true),
			field('estimatedCommission', 'Comisión estimada', true)
		];
		const t = data.unsettled.totals;
		return {
			title: 'Pagos confirmados sin rendir',
			fields,
			rows: data.unsettled.rows.map((r) => ({
				id: r.collectorId,
				values: {
					collectorName: r.collectorName,
					paymentCount: formatNumber(r.paymentCount),
					totalAmount: money(r.totalAmount),
					oldestAgeDays: days(r.oldestAgeDays),
					estimatedCommission: money(r.estimatedCommission)
				}
			})),
			totals: [
				{ label: 'Monto', value: money(t.totalAmount) },
				{ label: 'Pagos', value: formatNumber(t.paymentCount) },
				{ label: 'Comisión estimada', value: money(t.estimatedCommission) },
				{ label: 'Más antiguo', value: days(t.oldestAgeDays) }
			],
			empty: 'No hay pagos confirmados esperando una rendición.',
			note: 'Efectivo y transferencias. La antigüedad cuenta desde la confirmación. La comisión es estimada: usa las reglas vigentes a la fecha de pago y puede cambiar antes de rendir.'
		};
	}
	if (view === 'reconciliation') {
		const fields = [
			field('bonds', 'Bonos'),
			field('status', 'Estado'),
			field('allocationDifference', 'Diferencia de asignaciones', true),
			field('paymentDifference', 'Diferencia de pagos', true),
			field('grossAmount', 'Monto recibido', true),
			field('appliedInstallments', 'Cuotas aplicadas', true),
			field('proposedInstallments', 'Cuotas propuestas', true),
			field('returnedAmount', 'Devuelto', true),
			field('notApplicableAmount', 'No corresponde', true),
			field('remainder', 'Sin asignar', true),
			field('livePayments', 'Pagos vigentes', true),
			field('paidAt', 'Fecha de pago'),
			field('method', 'Medio'),
			field('collectorName', 'Cobrador')
		];
		const t = data.reconciliation.totals;
		return {
			title: 'Conciliación de movimientos y pagos',
			fields,
			rows: data.reconciliation.rows.map((r) => ({
				id: r.movementId,
				marks: { status: (STATUS_MAP.movement as Record<string, StatusMeta>)[r.status] },
				values: {
					bonds: r.bondNumbers.length ? bondLabel(r.bondNumbers) : 'Sin bonos',
					status: r.status,
					allocationDifference: money(r.allocationDifference),
					paymentDifference: money(r.paymentDifference),
					grossAmount: money(r.grossAmount),
					appliedInstallments: money(r.appliedInstallments),
					proposedInstallments: money(r.proposedInstallments),
					returnedAmount: money(r.returnedAmount),
					notApplicableAmount: money(r.notApplicableAmount),
					remainder: money(r.remainder),
					livePayments: money(r.livePayments),
					paidAt: formatDate(r.paidAt),
					method: MOVEMENT_METHOD_LABELS[r.method] ?? r.method,
					collectorName: r.collectorName ?? 'Sin cobrador'
				}
			})),
			totals: [
				{ label: 'Diferencia de asignaciones', value: money(t.allocationDifference) },
				{ label: 'Diferencia de pagos', value: money(t.paymentDifference) },
				{ label: 'Movimientos', value: formatNumber(t.movementCount) },
				{ label: 'Monto recibido', value: money(t.grossAmount) },
				{ label: 'Cuotas aplicadas', value: money(t.appliedInstallments) },
				{ label: 'Cuotas propuestas', value: money(t.proposedInstallments) },
				{ label: 'Devuelto', value: money(t.returnedAmount) },
				{ label: 'No corresponde', value: money(t.notApplicableAmount) },
				{ label: 'Sin asignar', value: money(t.remainder) },
				{ label: 'Pagos vigentes', value: money(t.livePayments) }
			],
			empty: 'Los movimientos y los pagos coinciden: no hay diferencias.',
			note: 'Solo se listan los movimientos con diferencia. Monto recibido = cuotas aplicadas + propuestas + devuelto + no corresponde + sin asignar. La diferencia de asignaciones es dinero sin explicar (asignado de más, saldo en un movimiento cerrado o asignaciones vigentes en uno revertido). La diferencia de pagos es la de los pagos vigentes menos las cuotas aplicadas.'
		};
	}
	// aging
	const fields = [
		field('bucket', 'Antigüedad'),
		...AGING_STATUSES.map((s) => field(s, AGING_STATUS_LABELS[s], true)),
		field('total', 'Total', true)
	];
	const cell = (count: number, remainder: string) =>
		count ? `${formatNumber(count)} (${money(remainder)})` : '0';
	const t = data.aging.totals;
	return {
		title: 'Antigüedad de los movimientos pendientes',
		fields,
		rows: (t.count ? data.aging.rows : []).map((r) => ({
			id: r.bucket,
			values: {
				bucket: r.label,
				...Object.fromEntries(
					AGING_STATUSES.map((s) => [s, cell(r.cells[s].count, r.cells[s].remainder)])
				),
				total: cell(r.count, r.remainder)
			}
		})),
		totals: [
			{ label: 'Saldo pendiente', value: money(t.remainder) },
			{ label: 'Movimientos pendientes', value: formatNumber(t.count) },
			{ label: 'Sin campaña todavía', value: formatNumber(t.withoutCampaignCount) }
		],
		empty: 'No hay movimientos pendientes.',
		note: 'Cada celda: movimientos (saldo sin asignar). La antigüedad cuenta desde la fecha de pago, en días de Buenos Aires. Incluye los movimientos que todavía no tienen campaña, como la bandeja.'
	};
}
