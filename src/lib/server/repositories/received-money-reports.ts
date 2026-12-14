/**
 * Reports of received money (SAN-216): calls the read-only `report_*` SQL functions. Each function checks
 * `movement.view` and `report.view_financial` and `campaign.view`, and aggregates in SQL. No function returns
 * payer data. An unknown campaign is P0002.
 */
import type { SupabaseClient } from '@supabase/supabase-js';
import type {
	AgingBucket,
	AgingStatus,
	CashInCustodyRow,
	ConfirmedUnsettledRow,
	InboxAgingRow,
	ReconciliationReport,
	ReconciliationRow,
	ReconciliationTotals,
	SettlementDelayRow
} from '$lib/domain/received-money-reports';
import type { MovementMethod, MovementStatus } from '$lib/domain/movements';
import type { RepositoryResult } from './campaigns';

type Raw = Record<string, unknown>;
const num = (v: unknown) => Number(v ?? 0);
const money = (v: unknown) => String(v ?? '0.00');

async function call(
	supabase: SupabaseClient,
	fn: string,
	args: Record<string, unknown>
): Promise<RepositoryResult<Raw[]>> {
	const { data, error } = await supabase.rpc(fn, args);
	if (error) return { data: null, error };
	return { data: (data ?? []) as Raw[], error: null };
}

function mapRows<T>(result: RepositoryResult<Raw[]>, map: (row: Raw) => T): RepositoryResult<T[]> {
	return result.error
		? { data: null, error: result.error }
		: { data: result.data.map(map), error: null };
}

export async function getInboxAging(
	supabase: SupabaseClient,
	campaignId: string
): Promise<RepositoryResult<InboxAgingRow[]>> {
	return mapRows(
		await call(supabase, 'report_movement_inbox_aging', { p_campaign_id: campaignId }),
		(r) => ({
			ageBucket: String(r.age_bucket) as AgingBucket,
			status: String(r.status) as AgingStatus,
			movementCount: num(r.movement_count),
			remainderTotal: money(r.remainder_total),
			withoutCampaignCount: num(r.without_campaign_count)
		})
	);
}

export async function getCashInCustody(
	supabase: SupabaseClient,
	campaignId: string
): Promise<RepositoryResult<CashInCustodyRow[]>> {
	return mapRows(
		await call(supabase, 'report_cash_in_custody', { p_campaign_id: campaignId }),
		(r) => ({
			collectorId: String(r.collector_id),
			collectorName: String(r.collector_name),
			movementCount: num(r.movement_count),
			totalAmount: money(r.total_amount),
			oldestDaysHeld: num(r.oldest_days_held),
			overdueCount: num(r.overdue_count)
		})
	);
}

export async function getSettlementDelay(
	supabase: SupabaseClient,
	campaignId: string
): Promise<RepositoryResult<SettlementDelayRow[]>> {
	return mapRows(
		await call(supabase, 'report_settlement_delay', { p_campaign_id: campaignId }),
		(r) => ({
			collectorId: String(r.collector_id),
			collectorName: String(r.collector_name),
			paymentCount: num(r.payment_count),
			totalAmount: money(r.total_amount),
			averageDays: num(r.average_days).toFixed(1),
			maxDays: num(r.max_days)
		})
	);
}

export async function getConfirmedUnsettled(
	supabase: SupabaseClient,
	campaignId: string
): Promise<RepositoryResult<ConfirmedUnsettledRow[]>> {
	return mapRows(
		await call(supabase, 'report_confirmed_unsettled', { p_campaign_id: campaignId }),
		(r) => ({
			collectorId: String(r.collector_id),
			collectorName: String(r.collector_name),
			paymentCount: num(r.payment_count),
			totalAmount: money(r.total_amount),
			oldestAgeDays: num(r.oldest_age_days),
			estimatedCommission: money(r.estimated_commission)
		})
	);
}

export async function getMovementReconciliation(
	supabase: SupabaseClient,
	campaignId: string,
	limit = 200
): Promise<RepositoryResult<ReconciliationReport>> {
	const result = await call(supabase, 'report_movement_reconciliation', {
		p_campaign_id: campaignId,
		p_limit: limit
	});
	if (result.error) return { data: null, error: result.error };
	const amounts = (r: Raw) => ({
		grossAmount: money(r.gross_amount),
		appliedInstallments: money(r.applied_installments),
		proposedInstallments: money(r.proposed_installments),
		returnedAmount: money(r.returned_amount),
		notApplicableAmount: money(r.not_applicable_amount),
		remainder: money(r.remainder),
		livePayments: money(r.live_payments),
		allocationDifference: money(r.allocation_difference),
		paymentDifference: money(r.payment_difference)
	});
	const rows: ReconciliationRow[] = result.data
		.filter((r) => r.row_kind === 'movement')
		.map((r) => ({
			movementId: String(r.movement_id),
			status: String(r.status) as MovementStatus,
			method: String(r.method) as MovementMethod,
			paidAt: String(r.paid_at),
			collectorName: r.collector_name === null ? null : String(r.collector_name),
			bondNumbers: ((r.bond_numbers ?? []) as number[]).map(Number),
			...amounts(r)
		}));
	const total = result.data.find((r) => r.row_kind === 'total');
	const totals: ReconciliationTotals = {
		movementCount: num(total?.movement_count),
		...amounts(total ?? {})
	};
	return { data: { rows, totals }, error: null };
}
