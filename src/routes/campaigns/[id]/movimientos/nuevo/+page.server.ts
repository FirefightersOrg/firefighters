import { error, fail, redirect } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import { resolve } from '$app/paths';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { requirePermissionIn } from '$lib/server/auth/permissions';
import { requireUuid } from '$lib/server/portal/route';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { listActiveCollectorOptions } from '$lib/server/repositories/parties';
import {
	createManualMovement,
	manualMovementSchema,
	MovementServiceError
} from '$lib/server/services/movements';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** The submission key the page put in the form, when it is well formed. */
function requestKey(form: FormData): string | null {
	const key = String(form.get('requestKey') ?? '');
	return UUID.test(key) ? key : null;
}

/** Manual entry of a transfer (SAN-213). The movement lands in the inbox, unidentified or identified by a rule. */
export const load: PageServerLoad = async ({ locals, params, url, setHeaders }) => {
	requireCampaignViewer(locals, url);
	requirePermissionIn(locals.permissions, 'movement.create');
	const id = requireUuid(params.id, 'Campaña no encontrada.');
	const campaign = await getCampaignById(locals.supabase, id);
	if (campaign.error) error(500, { message: GENERIC_ERROR_MESSAGE });
	if (!campaign.data) error(404, { message: 'Campaña no encontrada.' });
	const today = new Intl.DateTimeFormat('en-CA', {
		timeZone: 'America/Argentina/Buenos_Aires'
	}).format(new Date());
	// Never from the back/forward cache: going back and sending other data must get a fresh key, or
	// the replay would answer with the movement of the first submission (Santi, review of #239).
	setHeaders({ 'cache-control': 'no-store' });
	// One key per page load: a double click sends the same key, so the database answers with the
	// movement it already created (without an operation number nothing else would deduplicate).
	// SAN-254: the collectors to say who reported the transfer. Optional: without the list the field is left out.
	const collectors = await listActiveCollectorOptions(locals.supabase);
	if (collectors.error)
		console.error('[movements] collector options failed', {
			requestId: locals.requestId,
			error: collectors.error
		});
	return {
		campaign: campaign.data,
		today,
		requestKey: crypto.randomUUID(),
		collectors: collectors.data ?? []
	};
};

export const actions: Actions = {
	default: async ({ locals, params, url, request }) => {
		requireCampaignViewer(locals, url);
		requirePermissionIn(locals.permissions, 'movement.create');
		const campaignId = requireUuid(params.id, 'Campaña no encontrada.');
		const form = await request.formData();
		const values = Object.fromEntries(
			[
				'amount',
				'paidDate',
				'paidTime',
				'operationNumber',
				'receivingAccount',
				'concept',
				'reportedCollectorId'
			].map((name) => [name, String(form.get(name) ?? '')])
		);
		const parsed = manualMovementSchema.safeParse(values);
		if (!parsed.success)
			return fail(400, {
				success: false,
				values,
				errors: parsed.error.flatten().fieldErrors as Record<string, string[] | undefined>,
				message: 'Revisar los datos marcados.'
			});
		let movementId: string;
		let created: boolean;
		try {
			({ movementId, created } = await createManualMovement(
				locals.supabase,
				// The service parses the typed strings again (amounts in Argentine format).
				values as Parameters<typeof createManualMovement>[1],
				{
					permissions: locals.permissions,
					requestId: requestKey(form) ?? locals.requestId ?? crypto.randomUUID()
				}
			));
		} catch (cause) {
			const e = cause instanceof MovementServiceError ? cause : null;
			return fail(e?.status ?? 500, {
				success: false,
				values,
				errors: {},
				message: e?.message ?? GENERIC_ERROR_MESSAGE
			});
		}
		redirect(
			303,
			`${resolve('/campaigns/[id]/movimientos/[movementId]', { id: campaignId, movementId })}?${created ? 'cargado' : 'existente'}=1`
		);
	}
};
