import type { SupabaseClient } from '@supabase/supabase-js';
import type { RepositoryResult } from './campaigns';
import type { PendingSaleExpiry } from '$lib/domain/sales';

export interface SaleBuyerChoice {
	buyer_id: string;
	display_name: string;
	phone: string | null;
	total_count: number;
}
export async function saleBuyerChoices(
	client: SupabaseClient,
	search: string,
	page: number
): Promise<RepositoryResult<SaleBuyerChoice[]>> {
	const { data, error } = await client.rpc('portal_sale_buyer_choices', {
		p_search: search,
		p_offset: (page - 1) * 100
	});
	return error ? { data: null, error } : { data: (data ?? []) as SaleBuyerChoice[], error: null };
}
export async function pendingSaleCount(
	client: SupabaseClient,
	campaignId: string
): Promise<RepositoryResult<number>> {
	const { data, error } = await client.rpc('campaign_pending_sale_count', {
		p_campaign_id: campaignId
	});
	return error ? { data: null, error } : { data: Number(data ?? 0), error: null };
}
export interface PendingSale {
	id: string;
	campaign_id: string;
	bond_id: string;
	total_amount: number;
	payment_mode: 'full_payment' | 'installments';
	sold_at: string;
	/** When the collector sent it: the pending deadline counts from here (SAN-179). */
	created_at: string;
	buyers: {
		first_name: string | null;
		last_name: string | null;
		business_name: string | null;
		phone: string | null;
		created_by_collector: string | null;
	} | null;
	collectors: { display_name: string } | null;
	bonds: { bond_numbers: { number_value: number; number_kind: string }[] } | null;
}
export async function pendingSales(
	client: SupabaseClient,
	campaignId: string,
	page: number
): Promise<RepositoryResult<{ items: PendingSale[]; total: number }>> {
	const { data, error, count } = await client
		.from('sales')
		.select(
			'id,campaign_id,bond_id,total_amount,payment_mode,sold_at,created_at,buyers(first_name,last_name,business_name,phone,created_by_collector),collectors(display_name),bonds(bond_numbers(number_value,number_kind))',
			{ count: 'exact' }
		)
		.eq('campaign_id', campaignId)
		.eq('status', 'pending')
		.order('created_at')
		.order('id')
		.range((page - 1) * 25, page * 25 - 1);
	return error
		? { data: null, error }
		: { data: { items: (data ?? []) as unknown as PendingSale[], total: count ?? 0 }, error: null };
}

/** SAN-179: the campaign's pending sale deadline (days to expire and days of warning before). */
export async function pendingSaleExpiry(
	client: SupabaseClient,
	campaignId: string
): Promise<RepositoryResult<PendingSaleExpiry>> {
	const { data, error } = await client
		.from('campaigns')
		.select('pending_sale_expiry_days,pending_sale_warning_days')
		.eq('id', campaignId)
		.single();
	if (error) return { data: null, error };
	return {
		data: {
			expiryDays: data.pending_sale_expiry_days,
			warningDays: data.pending_sale_warning_days
		},
		error: null
	};
}
/** Pending sales of the campaign sent on or before `sentBefore`: past their deadline. */
export async function overduePendingSaleCount(
	client: SupabaseClient,
	campaignId: string,
	sentBefore: string
): Promise<RepositoryResult<number>> {
	const { count, error } = await client
		.from('sales')
		.select('id', { count: 'exact', head: true })
		.eq('campaign_id', campaignId)
		.eq('status', 'pending')
		.lte('created_at', sentBefore);
	return error ? { data: null, error } : { data: count ?? 0, error: null };
}
