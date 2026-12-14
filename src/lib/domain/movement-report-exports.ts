/**
 * Exports of the received-money reports (SAN-216, S1-15 part 3): columns, labels and the flattening of the
 * reconciliation report (pure, client-safe). Same rules as `report-exports.ts`: amounts are canonical strings
 * (exact in CSV, numbers in Excel), free text is neutralized against formula injection, dates are Buenos Aires.
 *
 * PAYER PRIVACY (hard rule): these exports carry bonds, collectors, amounts, counts and days only. Never a payer
 * account, the concept, a raw payload or the collector's note: the SQL readers do not return them, and
 * `movement-report-exports.test.ts` fails if a header ever names one.
 */
import type { ExportColumn, ReportExportDefinition } from './report-exports';
import { MOVEMENT_METHOD_LABELS } from './movements';
import type { MovementMethod, MovementStatus } from './movements';
import {
	AGING_BUCKET_LABELS,
	type CashInCustodyRow,
	type ConfirmedUnsettledRow,
	type InboxAgingRow,
	type ReconciliationAmounts,
	type ReconciliationReport,
	type SettlementDelayRow
} from './received-money-reports';
import { BUENOS_AIRES_TIME_ZONE } from './reports';

/** The most differing movements the SQL reader returns (its `p_limit` maximum). */
export const RECONCILIATION_EXPORT_LIMIT = 1000;

/** Spanish status labels of a movement (the ones the screens show). */
const MOVEMENT_STATUS_LABELS: Record<MovementStatus, string> = {
	unidentified: 'Sin identificar',
	identified: 'Identificado',
	partially_applied: 'Aplicado en parte',
	confirmed: 'Confirmado',
	not_applicable: 'No corresponde',
	returned: 'Devuelto',
	reverted: 'Revertido'
};

/** `2027-03-01T13:05:00+00:00` -> `2027-03-01 10:05` (Buenos Aires). Unparseable values pass through. */
export function buenosAiresDateTime(timestamp: string): string {
	const ms = Date.parse(timestamp);
	if (Number.isNaN(ms)) return timestamp;
	const parts = Object.fromEntries(
		new Intl.DateTimeFormat('en-CA', {
			timeZone: BUENOS_AIRES_TIME_ZONE,
			year: 'numeric',
			month: '2-digit',
			day: '2-digit',
			hour: '2-digit',
			minute: '2-digit',
			hourCycle: 'h23'
		})
			.formatToParts(ms)
			.map((p) => [p.type, p.value])
	);
	return `${parts.year}-${parts.month}-${parts.day} ${parts.hour}:${parts.minute}`;
}

const inboxAging: ReportExportDefinition<InboxAgingRow> = {
	title: 'Antigüedad de la bandeja',
	permission: 'report.view_financial',
	alsoRequires: ['movement.view'],
	columns: [
		{ header: 'Antigüedad', value: (r) => AGING_BUCKET_LABELS[r.ageBucket] ?? r.ageBucket },
		{ header: 'Estado', value: (r) => MOVEMENT_STATUS_LABELS[r.status] ?? r.status },
		{ header: 'Movimientos', numeric: true, value: (r) => r.movementCount },
		{ header: 'Saldo sin asignar', numeric: true, value: (r) => r.remainderTotal },
		{ header: 'Sin campaña todavía', numeric: true, value: (r) => r.withoutCampaignCount }
	]
};

const cashInCustody: ReportExportDefinition<CashInCustodyRow> = {
	title: 'Efectivo en poder de cobradores',
	permission: 'report.view_financial',
	alsoRequires: ['movement.view'],
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Movimientos', numeric: true, value: (r) => r.movementCount },
		{ header: 'Efectivo en poder', numeric: true, value: (r) => r.totalAmount },
		{ header: 'Días del más antiguo', numeric: true, value: (r) => r.oldestDaysHeld },
		{ header: 'Vencidos', numeric: true, value: (r) => r.overdueCount }
	]
};

const settlementDelay: ReportExportDefinition<SettlementDelayRow> = {
	title: 'Demora de rendición',
	permission: 'report.view_financial',
	alsoRequires: ['movement.view'],
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Pagos rendidos', numeric: true, value: (r) => r.paymentCount },
		{ header: 'Demora promedio (días)', numeric: true, value: (r) => r.averageDays },
		{ header: 'Demora máxima (días)', numeric: true, value: (r) => r.maxDays },
		{ header: 'Total', numeric: true, value: (r) => r.totalAmount }
	]
};

const confirmedUnsettled: ReportExportDefinition<ConfirmedUnsettledRow> = {
	title: 'Confirmados sin rendir',
	permission: 'report.view_financial',
	alsoRequires: ['movement.view'],
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Pagos', numeric: true, value: (r) => r.paymentCount },
		{ header: 'Monto', numeric: true, value: (r) => r.totalAmount },
		{ header: 'Días del más antiguo', numeric: true, value: (r) => r.oldestAgeDays },
		{
			header: 'Comisión estimada (estimación, puede cambiar al rendir)',
			numeric: true,
			value: (r) => r.estimatedCommission
		}
	]
};

/** One row of the reconciliation export: a differing movement, or the campaign total (last row). */
export interface ReconciliationExportRow extends ReconciliationAmounts {
	label: string;
	status: string;
	method: string;
	paidAt: string;
	collectorName: string;
}

/** The differing movements, then the total row of every movement of the campaign. */
export function reconciliationExportRows(report: ReconciliationReport): ReconciliationExportRow[] {
	const rows = report.rows.map((r): ReconciliationExportRow => ({
		label: r.bondNumbers.length ? r.bondNumbers.map((n) => `N.º ${n}`).join(', ') : 'Sin bonos',
		status: MOVEMENT_STATUS_LABELS[r.status as MovementStatus] ?? r.status,
		method: MOVEMENT_METHOD_LABELS[r.method as MovementMethod] ?? r.method,
		paidAt: buenosAiresDateTime(r.paidAt),
		collectorName: r.collectorName ?? 'Sin cobrador',
		grossAmount: r.grossAmount,
		appliedInstallments: r.appliedInstallments,
		proposedInstallments: r.proposedInstallments,
		returnedAmount: r.returnedAmount,
		notApplicableAmount: r.notApplicableAmount,
		remainder: r.remainder,
		livePayments: r.livePayments,
		allocationDifference: r.allocationDifference,
		paymentDifference: r.paymentDifference
	}));
	const t = report.totals;
	const capped =
		report.rows.length >= RECONCILIATION_EXPORT_LIMIT
			? `; solo se listan los ${RECONCILIATION_EXPORT_LIMIT} con mayor diferencia`
			: '';
	return [
		...rows,
		{
			label: `Total de la campaña (${t.movementCount} movimientos${capped})`,
			status: '',
			method: '',
			paidAt: '',
			collectorName: '',
			grossAmount: t.grossAmount,
			appliedInstallments: t.appliedInstallments,
			proposedInstallments: t.proposedInstallments,
			returnedAmount: t.returnedAmount,
			notApplicableAmount: t.notApplicableAmount,
			remainder: t.remainder,
			livePayments: t.livePayments,
			allocationDifference: t.allocationDifference,
			paymentDifference: t.paymentDifference
		}
	];
}

const money = (
	header: string,
	value: (r: ReconciliationExportRow) => string
): ExportColumn<ReconciliationExportRow> => ({ header, numeric: true, value });

const reconciliation: ReportExportDefinition<ReconciliationExportRow> = {
	title: 'Conciliación de movimientos',
	permission: 'report.view_financial',
	alsoRequires: ['movement.view'],
	columns: [
		{ header: 'Bonos', text: true, value: (r) => r.label },
		{ header: 'Estado', value: (r) => r.status },
		{ header: 'Medio', value: (r) => r.method },
		{ header: 'Fecha de pago (Buenos Aires)', value: (r) => r.paidAt },
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		money('Diferencia de asignaciones', (r) => r.allocationDifference),
		money('Diferencia de pagos', (r) => r.paymentDifference),
		money('Monto recibido', (r) => r.grossAmount),
		money('Cuotas aplicadas', (r) => r.appliedInstallments),
		money('Cuotas propuestas', (r) => r.proposedInstallments),
		money('Devuelto', (r) => r.returnedAmount),
		money('No corresponde', (r) => r.notApplicableAmount),
		money('Sin asignar', (r) => r.remainder),
		money('Pagos vigentes', (r) => r.livePayments)
	]
};

export const MOVEMENT_REPORT_EXPORTS = {
	'movement-inbox-aging': inboxAging,
	'movement-cash-in-custody': cashInCustody,
	'movement-settlement-delay': settlementDelay,
	'movement-confirmed-unsettled': confirmedUnsettled,
	'movement-reconciliation': reconciliation
} as const;

export type MovementReportExportKey = keyof typeof MOVEMENT_REPORT_EXPORTS;

/** Export key of each tab of `/reports/movimientos` (the ids of `MOVEMENT_REPORT_VIEWS`). */
export const MOVEMENT_VIEW_EXPORT_KEYS: Record<string, MovementReportExportKey> = {
	aging: 'movement-inbox-aging',
	cash: 'movement-cash-in-custody',
	delay: 'movement-settlement-delay',
	unsettled: 'movement-confirmed-unsettled',
	reconciliation: 'movement-reconciliation'
};
