import type { PageServerLoad } from './$types';
import { requireOwnCollector } from '$lib/server/auth/own-collector';
import { listMyCashInCustody, listMyTransferClaims } from '$lib/server/repositories/portal';
import { loadFailed, requireUuid } from '$lib/server/portal/route';

/**
 * «A rendir» (S1-13): the cash the collector holds in this campaign, oldest first with how long it has
 * been held, and the transfers the collector notified with their state. Everything comes from the
 * own-scope portal readers (`movement.view_own`): never the inbox, the payer or another collector.
 */
export const load: PageServerLoad = async ({ locals, params, url }) => {
	const collector = await requireOwnCollector(
		locals,
		url.pathname + url.search,
		'movement.view_own'
	);
	const campaignId = requireUuid(params.campaignId, 'Campaña no encontrada.');
	if (!collector) return { collector, cash: [], claims: [] };
	const [cash, claims] = await Promise.all([
		listMyCashInCustody(locals.supabase, campaignId),
		listMyTransferClaims(locals.supabase, campaignId)
	]);
	if (cash.error) loadFailed(locals, 'el efectivo a rendir', cash.error);
	if (claims.error) loadFailed(locals, 'las transferencias avisadas', claims.error);
	return { collector, cash: cash.data, claims: claims.data };
};
