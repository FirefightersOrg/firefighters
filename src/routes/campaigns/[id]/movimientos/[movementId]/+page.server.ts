import { error, fail } from '@sveltejs/kit';
import type { Actions, PageServerLoad, RequestEvent } from './$types';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { requirePermissionIn } from '$lib/server/auth/permissions';
import { requireUuid } from '$lib/server/portal/route';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { listActiveCollectorOptions } from '$lib/server/repositories/parties';
import {
	allocateMovement,
	canSetReportedCollector,
	clearCampaign,
	clearReview,
	confirmMovement,
	disposeMovement,
	lookupSale,
	MovementServiceError,
	readMovement,
	releaseAllocation,
	resolveClaims,
	setReportedCollector,
	type MovementRequestContext
} from '$lib/server/services/movements';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';
import { parseMoneyInput } from '$lib/domain/money';
import { buenosAiresDateTimeLocal } from '$lib/domain/draws-datetime';
import { getCashEligibility } from '$lib/server/repositories/cash-movements';
import { overridePaymentEligibilityDate } from '$lib/server/services/cash-movements';

const ctx = (locals: App.Locals): MovementRequestContext => ({
	permissions: locals.permissions,
	requestId: locals.requestId ?? crypto.randomUUID()
});
const NOT_FOUND = 'Movimiento no encontrado.';

/** The movement, scoped to the campaign: its own or one with no campaign yet (unidentified). */
async function scopedMovement(event: Pick<RequestEvent, 'locals' | 'params' | 'url'>) {
	const { locals, params, url } = event;
	requireCampaignViewer(locals, url);
	requirePermissionIn(locals.permissions, 'movement.view');
	const campaignId = requireUuid(params.id, 'Campaña no encontrada.');
	const movementId = requireUuid(params.movementId, NOT_FOUND);
	try {
		const detail = await readMovement(locals.supabase, movementId, ctx(locals));
		if (detail.movement.campaign_id !== null && detail.movement.campaign_id !== campaignId)
			error(404, { message: NOT_FOUND });
		return { campaignId, movementId, detail };
	} catch (cause) {
		if (cause instanceof MovementServiceError)
			error(cause.status, { message: cause.kind === 'not_found' ? NOT_FOUND : cause.message });
		throw cause;
	}
}

export const load: PageServerLoad = async (event) => {
	const { locals, url } = event;
	const { campaignId, detail } = await scopedMovement(event);
	const campaign = await getCampaignById(locals.supabase, campaignId);
	if (campaign.error) error(500, { message: GENERIC_ERROR_MESSAGE });
	if (!campaign.data) error(404, { message: 'Campaña no encontrada.' });
	const can = (code: string) => locals.permissions?.includes(code) ?? false;
	// Identify, step 1: the bond number comes in the query string (GET form), so the result survives a reload.
	const bond = url.searchParams.get('bono')?.trim() ?? '';
	let lookup: {
		bond: string;
		sale: Awaited<ReturnType<typeof lookupSale>>;
		error: string | null;
	} | null = null;
	if (bond && can('movement.identify')) {
		try {
			lookup = {
				bond,
				sale: await lookupSale(locals.supabase, campaignId, bond, ctx(locals)),
				error: null
			};
		} catch (cause) {
			if (!(cause instanceof MovementServiceError)) throw cause;
			lookup = { bond, sale: null, error: cause.message };
		}
	}
	// S1-14 (Decision 6): the day confirmed collector cash counts for draws, and the bounds of its override.
	let eligibility: {
		payments: Awaited<ReturnType<typeof getCashEligibility>>['data'];
		registeredDay: string;
	} | null = null;
	if (detail.movement.source === 'collector_cash' && detail.movement.status === 'confirmed') {
		const read = await getCashEligibility(locals.supabase, detail.movement.id);
		if (read.error)
			console.error('[movements] cash eligibility failed', {
				requestId: locals.requestId,
				movementId: detail.movement.id,
				error: read.error
			});
		else if (read.data?.length)
			eligibility = {
				payments: read.data,
				registeredDay: buenosAiresDateTimeLocal(detail.movement.registered_at).slice(0, 10)
			};
	}
	// SAN-254: who enters or identifies movements can record the collector who reported this one.
	const reportCollector =
		canSetReportedCollector(locals.permissions) && detail.movement.reversed_at === null;
	let collectors: { id: string; displayName: string }[] = [];
	if (reportCollector) {
		const read = await listActiveCollectorOptions(locals.supabase);
		if (read.error)
			console.error('[movements] collector options failed', {
				requestId: locals.requestId,
				error: read.error
			});
		collectors = read.data ?? [];
	}
	return {
		campaign: campaign.data,
		detail,
		lookup,
		eligibility,
		collectors,
		can: {
			reportCollector,
			identify: can('movement.identify'),
			confirm: can('movement.confirm'),
			reject: can('movement.reject'),
			overrideEligibility: can('movement.override_eligibility_date'),
			overrideClosed: can('movement.override_eligibility_date_closed')
		}
	};
};

/** Runs one write: scope check first, then the service; errors come back to the form. */
async function act(
	event: RequestEvent,
	run: (form: FormData, scope: Awaited<ReturnType<typeof scopedMovement>>) => Promise<string>
) {
	const scope = await scopedMovement(event);
	const form = await event.request.formData();
	try {
		const message = await run(form, scope);
		return { success: true, message };
	} catch (cause) {
		const e = cause instanceof MovementServiceError ? cause : null;
		return fail(e?.status ?? 500, {
			success: false,
			action: String(form.get('_action') ?? ''),
			message: e?.message ?? GENERIC_ERROR_MESSAGE
		});
	}
}
const text = (form: FormData, name: string) => String(form.get(name) ?? '');

export const actions: Actions = {
	reported: (event) =>
		act(event, async (form, { movementId }) => {
			const collectorId = text(form, 'collectorId') || null;
			const changed = await setReportedCollector(
				event.locals.supabase,
				{ movementId, collectorId },
				ctx(event.locals)
			);
			if (!changed) return 'No hubo cambios.';
			return collectorId ? 'Se guardó el cobrador que avisó.' : 'Se quitó el cobrador que avisó.';
		}),
	allocate: (event) =>
		act(event, async (form, { movementId, campaignId }) => {
			const saleId = text(form, 'saleId');
			// The sale must belong to this campaign before the write RPC runs.
			const sale = await event.locals.supabase
				.from('sales')
				.select('id')
				.eq('id', saleId)
				.eq('campaign_id', campaignId)
				.maybeSingle();
			if (sale.error) throw new MovementServiceError('internal', GENERIC_ERROR_MESSAGE);
			if (!sale.data) throw new MovementServiceError('not_found', 'Venta no encontrada.');
			const items = form
				.getAll('installmentId')
				.map(String)
				.map((installmentId) => ({ installmentId, amount: text(form, `amount-${installmentId}`) }))
				// An empty or zero box is an installment left out; anything malformed reaches the validation.
				.filter((item) => item.amount.trim() !== '' && parseMoneyInput(item.amount) !== 0);
			await allocateMovement(
				event.locals.supabase,
				{ movementId, saleId, items },
				ctx(event.locals)
			);
			return 'Asignación guardada. Revisarla y confirmar el movimiento.';
		}),
	confirm: (event) =>
		act(event, async (_form, { movementId }) => {
			const result = await confirmMovement(event.locals.supabase, movementId, ctx(event.locals));
			const n = result.paymentIds.length;
			return n === 1
				? 'Movimiento confirmado. Se creó el pago y la cuota ya cuenta.'
				: `Movimiento confirmado. Se crearon ${n} pagos y las cuotas ya cuentan.`;
		}),
	release: (event) =>
		act(event, async (form, { detail }) => {
			const allocationId = text(form, 'allocationId');
			// Only a live proposal of this movement: a form id from another movement is refused before the RPC.
			if (!detail.allocations.some((a) => a.id === allocationId && a.status === 'proposed'))
				throw new MovementServiceError('not_found', 'Esa asignación no es de este movimiento.');
			await releaseAllocation(
				event.locals.supabase,
				{ allocationId, reason: text(form, 'reason') },
				ctx(event.locals)
			);
			return 'Asignación liberada. Ese importe vuelve a estar sin asignar.';
		}),
	dispose: (event) =>
		act(event, async (form, { movementId }) => {
			const kind = text(form, 'kind') === 'return' ? 'return' : 'not_applicable';
			await disposeMovement(
				event.locals.supabase,
				{
					movementId,
					kind,
					// No amount: the whole remainder (a cash declaration is always rejected whole).
					amount: text(form, 'amount').trim() || undefined,
					reason: text(form, 'reason'),
					refundReference: text(form, 'refundReference') || undefined
				},
				ctx(event.locals)
			);
			return kind === 'return' ? 'Devolución registrada.' : 'Marcado como «no corresponde».';
		}),
	review: (event) =>
		act(event, async (form, { movementId }) => {
			await clearReview(
				event.locals.supabase,
				{ movementId, reason: text(form, 'reason') },
				ctx(event.locals)
			);
			return 'Revisión quitada. El movimiento ya se puede confirmar.';
		}),
	eligibility: (event) =>
		act(event, async (form, { detail }) => {
			const paymentId = text(form, 'paymentId');
			// Only a confirmed cash payment of this movement: an id from another movement is refused before the RPC.
			if (
				detail.movement.source !== 'collector_cash' ||
				!detail.allocations.some((a) => a.payment_id === paymentId && a.status === 'applied')
			)
				throw new MovementServiceError('not_found', 'Ese pago no es de este movimiento.');
			const result = await overridePaymentEligibilityDate(
				event.locals.supabase,
				{ paymentId, newDate: text(form, 'newDate'), reason: text(form, 'reason') },
				ctx(event.locals)
			);
			return result.stale_draw_ids.length
				? 'Fecha cambiada. Hay un padrón generado que quedó desactualizado: regenerarlo antes de congelarlo.'
				: 'Fecha cambiada. Queda en el informe de cambios de fecha.';
		}),
	campaign: (event) =>
		act(event, async (form, { movementId }) => {
			await clearCampaign(
				event.locals.supabase,
				{ movementId, reason: text(form, 'reason') },
				ctx(event.locals)
			);
			return 'El movimiento volvió a la bandeja sin campaña. Se puede asignar en cualquier campaña.';
		}),
	resolve: (event) =>
		act(event, async (form, { movementId }) => {
			const claimId = text(form, 'claimId');
			await resolveClaims(
				event.locals.supabase,
				{ movementId, claimId: claimId === 'none' ? null : claimId, reason: text(form, 'reason') },
				ctx(event.locals)
			);
			return claimId === 'none'
				? 'Avisos retirados. Asignar el movimiento a mano.'
				: 'Conflicto resuelto. El aviso elegido quedó con su asignación.';
		})
};
