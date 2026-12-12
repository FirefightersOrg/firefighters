import type { SupabaseClient } from '@supabase/supabase-js';
import type { RepositoryResult } from './campaigns';

export const CASH_PAGE_SIZE = 100;
export interface CashCustodyRow {
	movement_id: string;
	campaign_id: string;
	collector_id?: string;
	collector_name?: string;
	amount: number;
	declared_date: string;
	registered_at: string;
	days_held: number;
	status: 'Enviado' | 'Confirmado';
	bond_numbers: number[];
	number_digits: number;
	overdue: boolean;
}
export interface EligibilityDateChange {
	change_id: string;
	payment_id: string;
	campaign_id: string;
	bond_numbers: number[];
	number_digits: number;
	collector_id: string;
	collector_name: string;
	old_date: string;
	new_date: string;
	reason: string;
	actor_id: string;
	actor_name: string | null;
	changed_at: string;
}
export interface CashPage<T> {
	items: T[];
	total: number;
	page: number;
	pageSize: number;
}
async function readPage<T>(
	client: SupabaseClient,
	name: string,
	args: Record<string, unknown>,
	page: number,
	order: [string, boolean, string]
): Promise<RepositoryResult<CashPage<T>>> {
	const offset = (page - 1) * CASH_PAGE_SIZE;
	const { data, count, error } = await client
		.rpc(name, args, { count: 'exact' })
		.order(order[0], { ascending: order[1] })
		.order(order[2])
		.range(offset, offset + CASH_PAGE_SIZE - 1);
	return error
		? { data: null, error }
		: {
				data: { items: (data ?? []) as T[], total: count ?? 0, page, pageSize: CASH_PAGE_SIZE },
				error: null
			};
}
export const readMyCashInCustody = (client: SupabaseClient, page: number) =>
	readPage<CashCustodyRow>(client, 'portal_my_cash_in_custody', {}, page, [
		'registered_at',
		true,
		'movement_id'
	]);
export const readCashInCustody = (
	client: SupabaseClient,
	campaignId: string | null,
	collectorId: string | null,
	page: number
) =>
	readPage<CashCustodyRow>(
		client,
		'movement_cash_in_custody',
		{ p_campaign_id: campaignId, p_collector_id: collectorId },
		page,
		['registered_at', true, 'movement_id']
	);
export const readEligibilityDateChanges = (
	client: SupabaseClient,
	campaignId: string | null,
	page: number
) =>
	readPage<EligibilityDateChange>(
		client,
		'payment_eligibility_date_changes',
		{ p_campaign_id: campaignId },
		page,
		['changed_at', false, 'change_id']
	);
