/**
 * Report exports (pure, client-safe). SAN-87.
 *
 * One definition per exportable report: the permission that views it, its file name and its
 * columns. CSV and Excel share the columns. Free-text columns are neutralized against formula
 * injection in both formats; amount, count and date columns are not text. Amounts stay canonical
 * strings in CSV (exact to the cent) and become numbers in Excel.
 */
import { BOND_COMMERCIAL_STATUS_LABELS, BOND_FINANCIAL_STATUS_LABELS } from './bonds';
import type { BondCommercialStatus, BondFinancialStatus } from './bonds';
import type { CsvColumn } from './csv-export';
import { DRAW_STATUS_LABELS, DRAW_TYPE_LABELS, type DrawStatus, type DrawType } from './draws';
import {
	PAYMENT_METHOD_LABELS,
	SETTLEMENT_STATUS_LABELS,
	type CollectorAccountRow,
	type CollectorLedgerRow,
	type DrawRosterEntryRow,
	type PaymentMethod,
	type PaymentsByDateRow,
	type PrizeReportRow,
	type SettlementsByCollectorRow,
	type SettlementStatus
} from './financial-reports';
import { LEDGER_DIRECTION_LABELS, LEDGER_ENTRY_TYPE_LABELS, LEDGER_STATUS_LABELS } from './ledger';
import type { LedgerDirection, LedgerEntryType, LedgerStatus } from './ledger';
import { MOVEMENT_REPORT_EXPORTS } from './movement-report-exports';
import { PRIZE_STATUS_LABELS, WINNING_NUMBER_STATUS_LABELS } from './prizes';
import type { PrizeStatus, WinningNumberStatus } from './prizes';
import {
	INSTALLMENT_BUCKET_LABELS,
	type BondsByCollectorRow,
	type BondsByStatusRow,
	type CollectorMonthlyRow,
	type InstallmentBucketRow,
	type OverdueSaleRow
} from './reports';

export interface ExportColumn<Row> extends CsvColumn<Row> {
	/** Amount or count: written as a number in Excel (never neutralized). */
	numeric?: boolean;
}

export const REPORT_EXPORT_KEYS = [
	'bonds-by-status',
	'bonds-by-collector',
	'installments',
	'overdue-sales',
	'collector-monthly',
	'payments-by-date',
	'settlements-by-collector',
	'collector-accounts',
	'collector-ledger',
	'draw-roster',
	'prizes',
	'movement-inbox-aging',
	'movement-cash-in-custody',
	'movement-settlement-delay',
	'movement-confirmed-unsettled',
	'movement-reconciliation'
] as const;
export type ReportExportKey = (typeof REPORT_EXPORT_KEYS)[number];

export const isReportExportKey = (value: string): value is ReportExportKey =>
	(REPORT_EXPORT_KEYS as readonly string[]).includes(value);

export const EXPORT_FORMATS = ['csv', 'xlsx'] as const;
export type ExportFormat = (typeof EXPORT_FORMATS)[number];
export const isExportFormat = (value: string): value is ExportFormat =>
	(EXPORT_FORMATS as readonly string[]).includes(value);

export type ReportExportPermission = 'report.view_operational' | 'report.view_financial';

/** Permissions a report needs besides `report.export`, `campaign.view` and its view permission. */
export type ReportExportExtraPermission = 'movement.view';

export interface ReportExportDefinition<Row> {
	title: string;
	/** The view permission of the report. */
	permission: ReportExportPermission;
	/** More permissions the caller must hold (ALL of them, with `permission`): the movement reports. */
	alsoRequires?: readonly ReportExportExtraPermission[];
	columns: readonly ExportColumn<Row>[];
}

const label = <K extends string>(labels: Record<K, string>, value: string | null) =>
	value === null ? '' : (labels[value as K] ?? value);

const bondsByStatus: ReportExportDefinition<BondsByStatusRow> = {
	title: 'Bonos por estado',
	permission: 'report.view_operational',
	columns: [
		{
			header: 'Estado comercial',
			value: (r) => label<BondCommercialStatus>(BOND_COMMERCIAL_STATUS_LABELS, r.commercialStatus)
		},
		{
			header: 'Estado financiero',
			value: (r) => label<BondFinancialStatus>(BOND_FINANCIAL_STATUS_LABELS, r.financialStatus)
		},
		{ header: 'Bonos', numeric: true, value: (r) => r.bondCount },
		{ header: 'Valor total', numeric: true, value: (r) => r.totalValue }
	]
};

const bondsByCollector: ReportExportDefinition<BondsByCollectorRow> = {
	title: 'Bonos por cobrador',
	permission: 'report.view_operational',
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName ?? 'Sin asignar' },
		{ header: 'Bonos', numeric: true, value: (r) => r.bondCount },
		{ header: 'Entregados', numeric: true, value: (r) => r.deliveredCount },
		{ header: 'Vendidos', numeric: true, value: (r) => r.soldCount },
		{ header: 'Devueltos', numeric: true, value: (r) => r.returnedCount },
		{ header: 'Valor total', numeric: true, value: (r) => r.totalValue },
		{ header: 'Valor vendido', numeric: true, value: (r) => r.soldValue }
	]
};

const installments: ReportExportDefinition<InstallmentBucketRow> = {
	title: 'Cuotas',
	permission: 'report.view_operational',
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Tramo', value: (r) => INSTALLMENT_BUCKET_LABELS[r.bucket] ?? r.bucket },
		{ header: 'Cuotas', numeric: true, value: (r) => r.installmentCount },
		{ header: 'Importe', numeric: true, value: (r) => r.amount }
	]
};

/** SAN-149: the overdue warning list of SAN-142, same columns as the screen. Informative only. */
const overdueSales: ReportExportDefinition<OverdueSaleRow> = {
	title: 'Ventas con mora',
	permission: 'report.view_operational',
	columns: [
		{ header: 'Bono', text: true, value: (r) => r.bondLabel },
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Cuotas vencidas', numeric: true, value: (r) => r.overdueCount },
		{ header: 'Importe vencido', numeric: true, value: (r) => r.overdueAmount },
		{ header: 'Mora desde', value: (r) => r.oldestDueDate }
	]
};

const collectorMonthly: ReportExportDefinition<CollectorMonthlyRow> = {
	title: 'Resumen mensual por cobrador',
	permission: 'report.view_operational',
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Bonos asignados', numeric: true, value: (r) => r.assignedBonds },
		{ header: 'Bonos vendidos', numeric: true, value: (r) => r.soldBonds },
		{ header: 'Valor vendido', numeric: true, value: (r) => r.soldValue },
		{ header: 'Cuotas pendientes', numeric: true, value: (r) => r.pendingInstallments },
		{ header: 'Importe pendiente', numeric: true, value: (r) => r.pendingAmount },
		{ header: 'Cuotas vencidas', numeric: true, value: (r) => r.overdueInstallments },
		{ header: 'Importe vencido', numeric: true, value: (r) => r.overdueAmount },
		{ header: 'Pagos', numeric: true, value: (r) => r.paymentsCount },
		{ header: 'Total de pagos', numeric: true, value: (r) => r.paymentsTotal },
		{ header: 'Efectivo', numeric: true, value: (r) => r.paymentsCash },
		{ header: 'Transferencia', numeric: true, value: (r) => r.paymentsTransfer }
	]
};

const paymentsByDate: ReportExportDefinition<PaymentsByDateRow> = {
	title: 'Pagos por fecha',
	permission: 'report.view_financial',
	columns: [
		{ header: 'Fecha de pago', value: (r) => r.paymentDate },
		{
			header: 'Medio de pago',
			value: (r) => label<PaymentMethod>(PAYMENT_METHOD_LABELS, r.paymentMethod)
		},
		{ header: 'Pagos', numeric: true, value: (r) => r.paymentCount },
		{ header: 'Total', numeric: true, value: (r) => r.total }
	]
};

const settlementsByCollector: ReportExportDefinition<SettlementsByCollectorRow> = {
	title: 'Rendiciones por cobrador',
	permission: 'report.view_financial',
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{
			header: 'Estado',
			value: (r) => label<SettlementStatus>(SETTLEMENT_STATUS_LABELS, r.status)
		},
		{ header: 'Rendiciones', numeric: true, value: (r) => r.settlementCount },
		{ header: 'Efectivo', numeric: true, value: (r) => r.totalCash },
		{ header: 'Transferencia', numeric: true, value: (r) => r.totalTransfer },
		{ header: 'Total', numeric: true, value: (r) => r.totalAmount },
		{ header: 'Comisión', numeric: true, value: (r) => r.commissionAmount },
		{ header: 'Comisión pagada', numeric: true, value: (r) => r.commissionPaidAmount },
		{ header: 'Neto para Bomberos', numeric: true, value: (r) => r.netToFirefighters }
	]
};

const collectorAccounts: ReportExportDefinition<CollectorAccountRow> = {
	title: 'Cuentas de cobradores',
	permission: 'report.view_financial',
	columns: [
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Asientos', numeric: true, value: (r) => r.entryCount },
		{ header: 'Créditos', numeric: true, value: (r) => r.creditTotal },
		{ header: 'Débitos', numeric: true, value: (r) => r.debitTotal },
		{ header: 'Saldo', numeric: true, value: (r) => r.balance },
		{ header: 'Último movimiento', value: (r) => r.lastEntryOn }
	]
};

const collectorLedger: ReportExportDefinition<CollectorLedgerRow> = {
	title: 'Detalle de la cuenta',
	permission: 'report.view_financial',
	columns: [
		{ header: 'Fecha', value: (r) => r.occurredOn },
		{ header: 'Hora', value: (r) => r.occurredTime },
		{
			header: 'Tipo',
			value: (r) => label<LedgerEntryType>(LEDGER_ENTRY_TYPE_LABELS, r.entryType)
		},
		{
			header: 'Sentido',
			value: (r) => label<LedgerDirection>(LEDGER_DIRECTION_LABELS, r.direction)
		},
		{ header: 'Importe', numeric: true, value: (r) => r.amount },
		{ header: 'Estado', value: (r) => label<LedgerStatus>(LEDGER_STATUS_LABELS, r.status) },
		{ header: 'Rendición', numeric: true, value: (r) => r.settlementNumber },
		{ header: 'Motivo', text: true, value: (r) => r.reason },
		{ header: 'Saldo acumulado', numeric: true, value: (r) => r.runningBalance },
		{ header: 'Afecta el saldo', value: (r) => (r.affectsBalance ? 'Sí' : 'No') }
	]
};

const drawRoster: ReportExportDefinition<DrawRosterEntryRow> = {
	title: 'Padrón del sorteo',
	permission: 'report.view_financial',
	columns: [
		{ header: 'Número', numeric: true, value: (r) => r.numberValue },
		{ header: 'Elegible', value: (r) => (r.eligible ? 'Sí' : 'No') },
		{ header: 'Motivo de no elegibilidad', text: true, value: (r) => r.ineligibilityReason },
		{ header: 'Comprador', text: true, value: (r) => r.buyerName },
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName }
	]
};

const prizes: ReportExportDefinition<PrizeReportRow> = {
	title: 'Ganadores y premios',
	permission: 'report.view_financial',
	columns: [
		{ header: 'Sorteo', text: true, value: (r) => r.drawName },
		{ header: 'Fecha del sorteo', value: (r) => r.drawDate },
		{ header: 'Posición', numeric: true, value: (r) => r.position },
		{ header: 'Premio', text: true, value: (r) => r.prizeName },
		{
			header: 'Estado del premio',
			value: (r) => label<PrizeStatus>(PRIZE_STATUS_LABELS, r.prizeStatus)
		},
		{ header: 'Número ganador', numeric: true, value: (r) => r.winningNumber },
		{
			header: 'Resultado',
			value: (r) => label<WinningNumberStatus>(WINNING_NUMBER_STATUS_LABELS, r.resultStatus)
		},
		{ header: 'Comprador', text: true, value: (r) => r.buyerName },
		{ header: 'Cobrador', text: true, value: (r) => r.collectorName },
		{ header: 'Adjudicado', value: (r) => r.awardedOn },
		{ header: 'Entregado', value: (r) => r.deliveredOn }
	]
};

/** Draw type and status labels, for the report views. */
export const drawTypeLabel = (value: string) => label<DrawType>(DRAW_TYPE_LABELS, value);
export const drawStatusLabel = (value: string) => label<DrawStatus>(DRAW_STATUS_LABELS, value);

export const REPORT_EXPORTS = {
	'bonds-by-status': bondsByStatus,
	'bonds-by-collector': bondsByCollector,
	installments,
	'overdue-sales': overdueSales,
	'collector-monthly': collectorMonthly,
	'payments-by-date': paymentsByDate,
	'settlements-by-collector': settlementsByCollector,
	'collector-accounts': collectorAccounts,
	'collector-ledger': collectorLedger,
	'draw-roster': drawRoster,
	prizes,
	...MOVEMENT_REPORT_EXPORTS
} as const satisfies Record<ReportExportKey, ReportExportDefinition<never>>;

/** `reports-<key>-<campaign id prefix>-<YYYY-MM-DD>.<ext>` (date = Buenos Aires today). */
export function reportExportFileName(
	key: ReportExportKey,
	campaignId: string,
	today: string,
	format: ExportFormat
): string {
	return `report-${key}-${campaignId.slice(0, 8)}-${today}.${format}`;
}

const FORMULA_START = /^[=+\-@\t\r]/;

/** Excel cell value of a column: amounts and counts as numbers, free text neutralized. */
export function excelCellValue<Row>(
	column: ExportColumn<Row>,
	row: Row
): string | number | boolean | null {
	const value = column.value(row);
	if (value === null || value === undefined) return null;
	if (column.numeric) {
		const n = Number(value);
		return Number.isFinite(n) ? n : String(value);
	}
	if (typeof value === 'string' && column.text && FORMULA_START.test(value)) return `'${value}`;
	return value;
}
