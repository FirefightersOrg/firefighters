/**
 * Reports of received money (SAN-216, design 8.4): types, bucket labels and totals (pure, client-safe).
 *
 * The SQL readers `report_movement_inbox_aging`, `report_cash_in_custody`, `report_settlement_delay`,
 * `report_confirmed_unsettled` and `report_movement_reconciliation` aggregate; this module types the rows and
 * builds the totals. Amounts are canonical decimal strings, summed in cents, never as floats. Days are Buenos
 * Aires calendar days. No row carries payer data: bonds and collectors only.
 */
import { sumAmounts } from './reports';
import type { MovementMethod, MovementStatus } from './movements';

export const AGING_BUCKETS = ['0_1', '2_7', '8_15', '16_30', 'over_30'] as const;
export type AgingBucket = (typeof AGING_BUCKETS)[number];
export const AGING_BUCKET_LABELS: Record<AgingBucket, string> = {
	'0_1': '0 a 1 día',
	'2_7': '2 a 7 días',
	'8_15': '8 a 15 días',
	'16_30': '16 a 30 días',
	over_30: 'Más de 30 días'
};

/** Movements waiting in the inbox, in the order the report shows them. */
export const AGING_STATUSES = ['unidentified', 'identified', 'partially_applied'] as const;
export type AgingStatus = (typeof AGING_STATUSES)[number];
export const AGING_STATUS_LABELS: Record<AgingStatus, string> = {
	unidentified: 'Sin identificar',
	identified: 'Identificados',
	partially_applied: 'Aplicados en parte'
};

export interface InboxAgingRow {
	ageBucket: AgingBucket;
	status: AgingStatus;
	movementCount: number;
	remainderTotal: string;
	/** Movements of the group not tied to a campaign yet. */
	withoutCampaignCount: number;
}
export interface CashInCustodyRow {
	collectorId: string;
	collectorName: string;
	movementCount: number;
	totalAmount: string;
	oldestDaysHeld: number;
	overdueCount: number;
}
export interface SettlementDelayRow {
	collectorId: string;
	collectorName: string;
	paymentCount: number;
	totalAmount: string;
	/** One decimal, as the database rounds it. */
	averageDays: string;
	maxDays: number;
}
export interface ConfirmedUnsettledRow {
	collectorId: string;
	collectorName: string;
	paymentCount: number;
	totalAmount: string;
	oldestAgeDays: number;
	/** An estimate: current rules at the payment date; they can change before the settlement. */
	estimatedCommission: string;
}
export interface ReconciliationAmounts {
	grossAmount: string;
	appliedInstallments: string;
	proposedInstallments: string;
	returnedAmount: string;
	notApplicableAmount: string;
	remainder: string;
	livePayments: string;
	/** Unexplained money in allocations: over-allocation, remainder of a closed movement, live allocations of a reverted one. */
	allocationDifference: string;
	/** Live payments minus applied installment allocations. */
	paymentDifference: string;
}
export interface ReconciliationRow extends ReconciliationAmounts {
	movementId: string;
	status: MovementStatus;
	method: MovementMethod;
	paidAt: string;
	collectorName: string | null;
	bondNumbers: number[];
}
export interface ReconciliationTotals extends ReconciliationAmounts {
	/** Every movement of the campaign, not only the ones with a difference. */
	movementCount: number;
}
export interface ReconciliationReport {
	rows: ReconciliationRow[];
	totals: ReconciliationTotals;
}

export interface AgingMatrixRow {
	bucket: AgingBucket;
	label: string;
	cells: Record<AgingStatus, { count: number; remainder: string }>;
	count: number;
	remainder: string;
}
export interface AgingMatrix {
	rows: AgingMatrixRow[];
	totals: { count: number; remainder: string; withoutCampaignCount: number };
}

/** Every bucket appears, also when empty, so a quiet inbox reads as zeros and not as a missing report. */
export function buildAgingMatrix(rows: readonly InboxAgingRow[]): AgingMatrix {
	const matrixRows = AGING_BUCKETS.map((bucket): AgingMatrixRow => {
		const cells = Object.fromEntries(
			AGING_STATUSES.map((status) => {
				const found = rows.filter((r) => r.ageBucket === bucket && r.status === status);
				return [
					status,
					{
						count: found.reduce((n, r) => n + r.movementCount, 0),
						remainder: sumAmounts(found.map((r) => r.remainderTotal))
					}
				];
			})
		) as AgingMatrixRow['cells'];
		const all = AGING_STATUSES.map((s) => cells[s]);
		return {
			bucket,
			label: AGING_BUCKET_LABELS[bucket],
			cells,
			count: all.reduce((n, c) => n + c.count, 0),
			remainder: sumAmounts(all.map((c) => c.remainder))
		};
	});
	return {
		rows: matrixRows,
		totals: {
			count: matrixRows.reduce((n, r) => n + r.count, 0),
			remainder: sumAmounts(matrixRows.map((r) => r.remainder)),
			withoutCampaignCount: rows.reduce((n, r) => n + r.withoutCampaignCount, 0)
		}
	};
}

export function totalCashInCustody(rows: readonly CashInCustodyRow[]) {
	return {
		movementCount: rows.reduce((n, r) => n + r.movementCount, 0),
		totalAmount: sumAmounts(rows.map((r) => r.totalAmount)),
		oldestDaysHeld: rows.reduce((max, r) => Math.max(max, r.oldestDaysHeld), 0),
		overdueCount: rows.reduce((n, r) => n + r.overdueCount, 0)
	};
}

export function totalSettlementDelay(rows: readonly SettlementDelayRow[]) {
	const paymentCount = rows.reduce((n, r) => n + r.paymentCount, 0);
	// Weighted by payments, so the overall average is the one of every payment, not of the collectors.
	const weighted = rows.reduce((sum, r) => sum + Number(r.averageDays) * r.paymentCount, 0);
	return {
		paymentCount,
		totalAmount: sumAmounts(rows.map((r) => r.totalAmount)),
		averageDays: paymentCount ? (weighted / paymentCount).toFixed(1) : '0.0',
		maxDays: rows.reduce((max, r) => Math.max(max, r.maxDays), 0)
	};
}

export function totalConfirmedUnsettled(rows: readonly ConfirmedUnsettledRow[]) {
	return {
		paymentCount: rows.reduce((n, r) => n + r.paymentCount, 0),
		totalAmount: sumAmounts(rows.map((r) => r.totalAmount)),
		oldestAgeDays: rows.reduce((max, r) => Math.max(max, r.oldestAgeDays), 0),
		estimatedCommission: sumAmounts(rows.map((r) => r.estimatedCommission))
	};
}

/** Days of the delay shown with the Spanish plural: «1 día», «5 días», «1,5 días». */
export function formatDays(value: number | string): string {
	const n = Number(value);
	const text = Number.isInteger(n) ? String(n) : n.toFixed(1).replace('.', ',');
	return `${text} ${n === 1 ? 'día' : 'días'}`;
}
