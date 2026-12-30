import { error, fail, redirect } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { requirePermissionIn } from '$lib/server/auth/permissions';
import { pageParam, requireUuid } from '$lib/server/portal/route';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { listActiveCollectorOptions } from '$lib/server/repositories/parties';
import {
	INBOX_PAGE_SIZE,
	MovementServiceError,
	canViewFailedIngestion,
	dismissFailedIngestionEvent,
	readDrawAlerts,
	readFailedIngestionEvents,
	readInbox
} from '$lib/server/services/movements';
import {
	NO_DRAW_ALERTS,
	parseInboxFilter,
	type DrawAlerts,
	type FailedIngestionEvent
} from '$lib/domain/movements';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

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
	// SAN-254: the filters beside the tab, in the query string like it. A malformed value is left out.
	const cobrador = url.searchParams.get('cobrador') ?? '';
	const bono = url.searchParams.get('bono')?.trim() ?? '';
	const q = (url.searchParams.get('q') ?? '').trim().slice(0, 200);
	const filters = {
		cobrador: UUID.test(cobrador) ? cobrador : '',
		bono: /^\d{1,9}$/.test(bono) ? bono : '',
		q
	};
	const collectors = listActiveCollectorOptions(locals.supabase).then((result) => {
		if (result.error)
			console.error('[movements] collector options failed', {
				requestId: locals.requestId,
				error: result.error
			});
		return result.data ?? [];
	});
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
	// SAN-228: failed automated events, only for who sees them and works the movements (ingestion.view and movement.identify).
	// They carry no campaign (the intake has none), so every campaign inbox lists them all. Advisory: a failure leaves the
	// section out. SAN-229: each row carries the request id of its dismissal, so a double submit is one dismissal.
	const failed = canViewFailedIngestion(locals.permissions)
		? await readFailedIngestionEvents(locals.supabase, ctx).catch(
				(cause): { events: FailedIngestionEvent[]; total: number } => {
					console.error('[movements] failed ingestion events failed', {
						requestId: locals.requestId,
						error: cause
					});
					return { events: [], total: 0 };
				}
			)
		: { events: [], total: 0 };
	const failedEvents = failed.events.map((e) => ({ ...e, dismissRequestId: crypto.randomUUID() }));
	let inbox: Awaited<ReturnType<typeof readInbox>>;
	try {
		inbox = await readInbox(locals.supabase, id, filter, page, ctx, {
			collectorId: filters.cobrador || null,
			bondNumber: filters.bono ? Number(filters.bono) : null,
			q: filters.q
		});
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
		filters,
		collectors: await collectors,
		...inbox,
		alerts: await alerts,
		failedEvents,
		failedTotal: failed.total,
		canConfirmSales: locals.permissions?.includes('sale.create') ?? false,
		canCreate: locals.permissions?.includes('movement.create') ?? false
	};
};

/** SAN-229: the admin discards a failed automated event, with a reason. The service checks the permission again. */
export const actions: Actions = {
	dismiss: async ({ locals, request, params, url }) => {
		requireCampaignViewer(locals, url);
		requirePermissionIn(locals.permissions, 'movement.view');
		requireUuid(params.id, 'Campaña no encontrada.');
		const form = await request.formData();
		const eventId = String(form.get('eventId') ?? '');
		const requestId = String(form.get('requestId') ?? '');
		try {
			await dismissFailedIngestionEvent(
				locals.supabase,
				{ eventId, reason: String(form.get('reason') ?? '') },
				{ permissions: locals.permissions, requestId }
			);
			return { success: true, message: 'Se descartó el ingreso.' };
		} catch (cause) {
			const e = cause instanceof MovementServiceError ? cause : null;
			return fail(e?.status ?? 500, {
				success: false,
				eventId,
				message: e?.message ?? GENERIC_ERROR_MESSAGE
			});
		}
	}
};
