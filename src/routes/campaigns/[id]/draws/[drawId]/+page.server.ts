import { pendingSaleCount } from '$lib/server/repositories/portal-sales';
import { error, fail } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import {
	hasPermissionIn,
	permissionsUnavailable,
	requirePermissionIn
} from '$lib/server/auth/permissions';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	getCurrentDrawRoster,
	getDrawRosterStaleness,
	getDrawLateReportedPayments,
	getDraw,
	rosterHasLegacyExtras
} from '$lib/server/repositories/draws';
import { listDrawPrizes } from '$lib/server/repositories/prizes';
import { annulDraw, completeDraw, DrawServiceError, updateDraw } from '$lib/server/services/draws';
import {
	DrawRosterServiceError,
	freezeDrawRoster,
	generateDrawRoster
} from '$lib/server/services/draw-rosters';
import { canTransitionDraw, DRAW_REASON_MAX } from '$lib/domain/draws';
import { countDrawPrizes } from '$lib/domain/draw-steps';
import { field, readDrawFields, uuid, validateDrawFields } from '$lib/server/draws/route-helpers';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';
import { buenosAiresToday } from '$lib/portal/labels';
/** SAN-178: from 00:00 of the draw day in Buenos Aires the winning number may be public. */
const onOrAfterDrawDay = (drawDate: string) => buenosAiresToday() >= drawDate;

const canRead = (permissions: readonly string[] | null | undefined) =>
	[
		'draw.view',
		'draw.create',
		'draw.update',
		'draw.generate_roster',
		'draw.freeze_roster',
		'draw.load_winner'
	].some((permission) => hasPermissionIn(permissions, permission as never));
const serviceFailure = (cause: unknown, form: string, values: Record<string, string> = {}) => {
	const serviceError =
		cause instanceof DrawServiceError || cause instanceof DrawRosterServiceError ? cause : null;
	return fail(serviceError?.status ?? 500, {
		form,
		values,
		errors: {},
		message: serviceError?.message ?? GENERIC_ERROR_MESSAGE
	});
};
async function scopedDraw(
	locals: App.Locals,
	params: { id: string; drawId: string },
	form: string
) {
	if (!uuid.safeParse(params.id).success || !uuid.safeParse(params.drawId).success)
		return { failure: fail(404, { form, errors: {}, message: 'Sorteo no encontrado.' }) };
	const result = await getDraw(locals.supabase, params.id, params.drawId);
	if (result.error) return { failure: serviceFailure(result.error, form) };
	if (!result.data)
		return { failure: fail(404, { form, errors: {}, message: 'Sorteo no encontrado.' }) };
	return { draw: result.data };
}
function guard(
	locals: App.Locals,
	permission: Parameters<typeof hasPermissionIn>[1],
	form: string
) {
	if (permissionsUnavailable(locals.permissions))
		return fail(500, { form, errors: {}, message: 'No se pudieron cargar los permisos.' });
	if (!hasPermissionIn(locals.permissions, permission))
		return fail(403, {
			form,
			errors: {},
			message: 'No hay permiso para esta acción.'
		});
	return null;
}
export const load: PageServerLoad = async ({ locals, params, url }) => {
	if (permissionsUnavailable(locals.permissions))
		error(500, { message: 'No se pudieron cargar los permisos.' });
	requireCampaignViewer(locals, url);
	if (!canRead(locals.permissions)) requirePermissionIn(locals.permissions, 'draw.view');
	if (!uuid.safeParse(params.drawId).success) error(404, { message: 'Sorteo no encontrado.' });
	const [campaign, draw] = await Promise.all([
		getCampaignById(locals.supabase, params.id),
		getDraw(locals.supabase, params.id, params.drawId)
	]);
	if (campaign.error || draw.error) error(500, { message: 'No se pudo cargar el sorteo.' });
	if (!campaign.data) error(404, { message: 'Campaña no encontrada.' });
	if (!draw.data) error(404, { message: 'Sorteo no encontrado.' });
	const roster = await getCurrentDrawRoster(locals.supabase, draw.data.id);
	if (roster.error) error(500, { message: 'No se pudo cargar el padrón del sorteo.' });
	// SAN-152: new extraordinary rosters use the bonds' own numbers; only legacy rosters hold extras.
	const legacy = roster.data ? await rosterHasLegacyExtras(locals.supabase, roster.data.id) : null;
	if (legacy?.error) error(500, { message: 'No se pudo cargar el padrón del sorteo.' });
	// UX plan PR 16: how many prizes are resolved decides the next step of a frozen draw (load the
	// winners, or complete it). Read with the caller's client; a failure only leaves it unknown.
	const prizes = await listDrawPrizes(locals.supabase, draw.data.id);
	const pending = await pendingSaleCount(locals.supabase, params.id);
	// SAN-182: advisory only. A failure leaves it unknown instead of taking the draw page down.
	const stale =
		roster.data?.status === 'generated'
			? await getDrawRosterStaleness(locals.supabase, draw.data.id)
			: null;
	if (stale?.error)
		console.error('[draws] stale roster check failed', {
			requestId: locals.requestId,
			drawId: draw.data.id,
			error: stale.error
		});
	if (pending.error) error(500, { message: 'No se pudieron cargar las ventas pendientes.' });
	const scheduled = draw.data.status === 'scheduled';
	const generated = draw.data.status === 'roster_generated';
	// SAN-178: cash reported after the cutoff with an earlier declared date. Only useful before freezing (a
	// frozen roster is never recalculated), and advisory: a failure leaves it unknown.
	const late =
		scheduled || generated
			? await getDrawLateReportedPayments(locals.supabase, draw.data.id)
			: null;
	if (late?.error)
		console.error('[draws] late reported payments check failed', {
			requestId: locals.requestId,
			drawId: draw.data.id,
			error: late.error
		});
	return {
		pendingSales: pending.data ?? 0,
		canConfirmSales: hasPermissionIn(locals.permissions, 'sale.create'),
		campaign: campaign.data,
		draw: draw.data,
		roster: roster.data,
		staleRoster: stale?.data && stale.data.changedBonds > 0 ? stale.data : null,
		lateReported: late?.data && late.data.payments > 0 ? late.data : null,
		canOpenMovements: hasPermissionIn(locals.permissions, 'movement.view'),
		/** SAN-178: from the draw day, or with late reported cash unresolved, freezing needs a reason. */
		// A failed late check counts as «maybe»: the database may still ask for the reason (review of #271).
		freezeNeedsReason:
			onOrAfterDrawDay(draw.data.drawDate) || (late?.data?.payments ?? 0) > 0 || !!late?.error,
		hasLegacyExtras: legacy?.data ?? false,
		prizes: prizes.error || !prizes.data ? null : countDrawPrizes(prizes.data),
		reasonMax: DRAW_REASON_MAX,
		can: {
			edit: scheduled && hasPermissionIn(locals.permissions, 'draw.update'),
			annul:
				canTransitionDraw(draw.data.status, 'annulled', draw.data.drawType) &&
				hasPermissionIn(locals.permissions, 'draw.annul'),
			generate: scheduled && hasPermissionIn(locals.permissions, 'draw.generate_roster'),
			regenerate: generated && hasPermissionIn(locals.permissions, 'draw.generate_roster'),
			freeze: generated && hasPermissionIn(locals.permissions, 'draw.freeze_roster'),
			complete:
				draw.data.status === 'roster_frozen' &&
				hasPermissionIn(locals.permissions, 'draw.complete'),
			loadWinner: hasPermissionIn(locals.permissions, 'draw.load_winner')
		}
	};
};
export const actions: Actions = {
	update: async ({ request, locals, params, url }) => {
		const denied = guard(locals, 'draw.update', 'update');
		if (denied) return denied;
		requireCampaignViewer(locals, url);
		const scoped = await scopedDraw(locals, params, 'update');
		if ('failure' in scoped) return scoped.failure;
		const campaign = await getCampaignById(locals.supabase, params.id);
		if (campaign.error) return serviceFailure(campaign.error, 'update');
		if (!campaign.data)
			return fail(404, { form: 'update', errors: {}, message: 'Campaña no encontrada.' });
		const values = readDrawFields(await request.formData());
		const parsed = validateDrawFields(values, scoped.draw.drawType, campaign.data.installmentCount);
		if ('failure' in parsed) return parsed.failure;
		try {
			await updateDraw(
				locals.supabase,
				{ drawId: params.drawId, ...parsed.data },
				{
					requestId: locals.requestId ?? null,
					permissions: locals.permissions ?? null
				}
			);
			return { form: 'update', success: true, errors: {}, message: 'Sorteo actualizado.' };
		} catch (cause) {
			return serviceFailure(cause, 'update', values);
		}
	},
	annul: async ({ request, locals, params, url }) => {
		const denied = guard(locals, 'draw.annul', 'annul');
		if (denied) return denied;
		requireCampaignViewer(locals, url);
		const scoped = await scopedDraw(locals, params, 'annul');
		if ('failure' in scoped) return scoped.failure;
		const reason = field(await request.formData(), 'reason');
		if (!reason || [...reason].length > DRAW_REASON_MAX)
			return fail(400, {
				form: 'annul',
				values: { reason },
				errors: { reason: [`Use between 1 and ${DRAW_REASON_MAX} characters.`] },
				message: 'Revisar los campos marcados.'
			});
		try {
			await annulDraw(
				locals.supabase,
				{ drawId: params.drawId, reason },
				{
					requestId: locals.requestId ?? null,
					permissions: locals.permissions ?? null
				}
			);
			return { form: 'annul', success: true, errors: {}, message: 'Sorteo anulado.' };
		} catch (cause) {
			return serviceFailure(cause, 'annul', { reason });
		}
	},
	complete: async ({ locals, params, url }) => {
		const denied = guard(locals, 'draw.complete', 'complete');
		if (denied) return denied;
		requireCampaignViewer(locals, url);
		const scoped = await scopedDraw(locals, params, 'complete');
		if ('failure' in scoped) return scoped.failure;
		try {
			await completeDraw(
				locals.supabase,
				{ drawId: params.drawId },
				{
					requestId: locals.requestId ?? null,
					permissions: locals.permissions ?? null
				}
			);
			return { form: 'complete', success: true, errors: {}, message: 'Sorteo completado.' };
		} catch (cause) {
			return serviceFailure(cause, 'complete');
		}
	},
	generate: async ({ locals, params, url }) => {
		const denied = guard(locals, 'draw.generate_roster', 'generate');
		if (denied) return denied;
		requireCampaignViewer(locals, url);
		const scoped = await scopedDraw(locals, params, 'generate');
		if ('failure' in scoped) return scoped.failure;
		try {
			await generateDrawRoster(
				locals.supabase,
				{ drawId: params.drawId },
				{
					requestId: locals.requestId ?? null,
					permissions: locals.permissions ?? null
				}
			);
			return { form: 'generate', success: true, errors: {}, message: 'Padrón generado.' };
		} catch (cause) {
			return serviceFailure(cause, 'generate');
		}
	},
	freeze: async ({ request, locals, params, url }) => {
		const denied = guard(locals, 'draw.freeze_roster', 'freeze');
		if (denied) return denied;
		requireCampaignViewer(locals, url);
		const scoped = await scopedDraw(locals, params, 'freeze');
		if ('failure' in scoped) return scoped.failure;
		const formData = await request.formData();
		const reason = field(formData, 'reason');
		if (field(formData, 'confirm') !== 'yes')
			return fail(400, {
				form: 'freeze',
				values: { reason },
				errors: { confirm: ['Confirmar que este padrón debe quedar congelado.'] },
				message: 'Hace falta confirmar.'
			});
		// SAN-178: the database enforces it too (also with late reported cash unresolved); checked here to answer
		// next to the field.
		if (onOrAfterDrawDay(scoped.draw.drawDate) && !reason)
			return fail(400, {
				form: 'freeze',
				values: { reason },
				errors: { reason: ['Escribir por qué se congela desde el día del sorteo.'] },
				message: 'Falta el motivo.'
			});
		if ([...reason].length > DRAW_REASON_MAX)
			return fail(400, {
				form: 'freeze',
				values: { reason },
				errors: { reason: [`Usar hasta ${DRAW_REASON_MAX} caracteres.`] },
				message: 'El motivo es demasiado largo.'
			});
		try {
			await freezeDrawRoster(
				locals.supabase,
				{ drawId: params.drawId, reason: reason || undefined },
				{
					requestId: locals.requestId ?? null,
					permissions: locals.permissions ?? null
				}
			);
			return { form: 'freeze', success: true, errors: {}, message: 'Padrón congelado.' };
		} catch (cause) {
			return serviceFailure(cause, 'freeze', { reason });
		}
	}
};
