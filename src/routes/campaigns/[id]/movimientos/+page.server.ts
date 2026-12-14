import { error, fail, redirect } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { requirePermissionIn } from '$lib/server/auth/permissions';
import { pageParam, requireUuid } from '$lib/server/portal/route';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	INBOX_PAGE_SIZE,
	MovementServiceError,
	canReprocessIngestion,
	readDrawAlerts,
	readFailedIngestionEvents,
	readInbox,
	reprocessIngestionEvent
} from '$lib/server/services/movements';
import {
	NO_DRAW_ALERTS,
	ingestionErrorText,
	parseInboxFilter,
	type DrawAlerts,
	type FailedIngestionEvent
} from '$lib/domain/movements';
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
	const ctx = {
		permissions: locals.permissions,
		requestId: locals.requestId ?? crypto.randomUUID()
	};
	// S1-14: the draw alerts are advisory. A failure leaves them out instead of taking the inbox down.
	const alerts = readDrawAlerts(locals.supabase, id, ctx).catch((cause): DrawAlerts => {
		console.error('[movements] draw alerts failed', {
			requestId: locals.requestId,
			campaignId: id,
			error: cause
		});
		return NO_DRAW_ALERTS;
	});
	// SAN-228: failed automated events, only for who can reprocess them. They carry no campaign (the intake has none),
	// so every campaign inbox lists them all. Advisory: a failure leaves the section out.
	const failedEvents = canReprocessIngestion(locals.permissions)
		? await readFailedIngestionEvents(locals.supabase, ctx).catch(
				(cause): FailedIngestionEvent[] => {
					console.error('[movements] failed ingestion events failed', {
						requestId: locals.requestId,
						error: cause
					});
					return [];
				}
			)
		: [];
	let inbox: Awaited<ReturnType<typeof readInbox>>;
	try {
		inbox = await readInbox(locals.supabase, id, filter, page, ctx);
	} catch (cause) {
		const e = cause instanceof MovementServiceError ? cause : null;
		error(e?.status ?? 500, { message: e?.message ?? GENERIC_ERROR_MESSAGE });
	}
	// A page past the last one (an old link, or movements confirmed meanwhile) goes to the last page
	// instead of saying there is nothing pending. `redirect` throws: outside the try block.
	const pending = inbox.counts[filter] ?? 0;
	if (!inbox.items.length && page > 1 && pending > 0) {
		const last = new URL(url);
		last.searchParams.set('page', String(Math.ceil(pending / INBOX_PAGE_SIZE)));
		redirect(303, `${last.pathname}${last.search}`);
	}
	return {
		campaign: campaign.data,
		filter,
		page,
		...inbox,
		alerts: await alerts,
		failedEvents,
		canConfirmSales: locals.permissions?.includes('sale.create') ?? false,
		canCreate: locals.permissions?.includes('movement.create') ?? false
	};
};

/** SAN-228: «Volver a procesar» a failed automated event. */
export const actions: Actions = {
	reprocess: async ({ locals, params, url, request }) => {
		requireCampaignViewer(locals, url);
		requirePermissionIn(locals.permissions, 'movement.view');
		requireUuid(params.id, 'Campaña no encontrada.');
		const form = await request.formData();
		const eventId = String(form.get('eventId') ?? '');
		try {
			const result = await reprocessIngestionEvent(locals.supabase, eventId, {
				permissions: locals.permissions,
				requestId: crypto.randomUUID()
			});
			return result.failed
				? {
						success: false,
						action: 'reprocess',
						message: `El ingreso volvió a fallar: ${ingestionErrorText(result.error)}`
					}
				: {
						success: true,
						action: 'reprocess',
						message: `Se volvió a procesar el ingreso.${result.movementId ? ' Se creó el movimiento.' : ''}`
					};
		} catch (cause) {
			const e = cause instanceof MovementServiceError ? cause : null;
			return fail(e?.status ?? 500, {
				success: false,
				action: 'reprocess',
				message: e?.message ?? GENERIC_ERROR_MESSAGE
			});
		}
	}
};
