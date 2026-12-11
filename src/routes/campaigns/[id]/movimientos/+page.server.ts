import { error } from '@sveltejs/kit';
import type { PageServerLoad } from './$types';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { requirePermissionIn } from '$lib/server/auth/permissions';
import { pageParam, requireUuid } from '$lib/server/portal/route';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { MovementServiceError, readInbox } from '$lib/server/services/movements';
import { parseInboxFilter } from '$lib/domain/movements';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

/** Inbox of received movements (SAN-213): what still needs a person, oldest first. */
export const load: PageServerLoad = async ({ locals, params, url }) => {
	requireCampaignViewer(locals, url);
	requirePermissionIn(locals.permissions, 'movement.view');
	const id = requireUuid(params.id, 'Campaña no encontrada.');
	const campaign = await getCampaignById(locals.supabase, id);
	if (campaign.error) error(500, { message: GENERIC_ERROR_MESSAGE });
	if (!campaign.data) error(404, { message: 'Campaña no encontrada.' });
	const filter = parseInboxFilter(url.searchParams.get('estado'));
	const page = pageParam(url);
	try {
		const inbox = await readInbox(locals.supabase, id, filter, page, {
			permissions: locals.permissions,
			requestId: locals.requestId ?? crypto.randomUUID()
		});
		return {
			campaign: campaign.data,
			filter,
			page,
			...inbox,
			canCreate: locals.permissions?.includes('movement.create') ?? false
		};
	} catch (cause) {
		const e = cause instanceof MovementServiceError ? cause : null;
		error(e?.status ?? 500, { message: e?.message ?? GENERIC_ERROR_MESSAGE });
	}
};
