import { error } from '@sveltejs/kit';
import type { PageServerLoad } from './$types';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { requirePermissionIn } from '$lib/server/auth/permissions';
import { pageParam, requireUuid } from '$lib/server/portal/route';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { eligibilityDateChanges } from '$lib/server/services/cash-movements';
import { SettlementServiceError } from '$lib/server/services/settlements';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

/**
 * «Cambios de fecha de elegibilidad» (S1-14, Decision 6 item 6): every override of the day collector cash
 * counts for draws, newest first, with who did it and why.
 */
export const load: PageServerLoad = async ({ locals, params, url }) => {
	requireCampaignViewer(locals, url);
	requirePermissionIn(locals.permissions, 'movement.view');
	const id = requireUuid(params.id, 'Campaña no encontrada.');
	const campaign = await getCampaignById(locals.supabase, id);
	if (campaign.error) error(500, { message: GENERIC_ERROR_MESSAGE });
	if (!campaign.data) error(404, { message: 'Campaña no encontrada.' });
	try {
		const changes = await eligibilityDateChanges(locals.supabase, id, pageParam(url), {
			permissions: locals.permissions,
			requestId: locals.requestId ?? crypto.randomUUID()
		});
		return { campaign: campaign.data, changes };
	} catch (cause) {
		const e = cause instanceof SettlementServiceError ? cause : null;
		error(e?.status ?? 500, { message: e?.message ?? GENERIC_ERROR_MESSAGE });
	}
};
