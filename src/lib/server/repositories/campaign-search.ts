import type { SupabaseClient } from '@supabase/supabase-js';
import type { CampaignSearchResult } from '$lib/domain/campaign-search';
import type { RepositoryResult } from './campaigns';

export async function searchCampaign(
	supabase: SupabaseClient,
	campaignId: string,
	query: string
): Promise<RepositoryResult<CampaignSearchResult[]>> {
	const { data, error } = await supabase.rpc('campaign_search', {
		p_campaign_id: campaignId,
		p_query: query
	});
	return error ? { data: null, error } : { data: data ?? [], error: null };
}
