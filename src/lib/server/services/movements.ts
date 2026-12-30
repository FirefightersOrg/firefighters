import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';
import { MONEY_INPUT_FORMAT_MESSAGE, parseMoneyInput } from '$lib/domain/money';
import { hasPermissionIn } from '$lib/server/auth/permissions';
import type { PermissionCode } from '$lib/server/auth/permission-codes';
import type {
	DrawAlerts,
	FailedIngestionEvent,
	InboxCounts,
	InboxFilter,
	InboxRow,
	InboxSearch,
	MovementDetail,
	SaleLookup
} from '$lib/domain/movements';
import { releaseReasonText, reviewReasonText } from '$lib/domain/movements';
import { SettlementServiceError } from './settlements';

/**
 * Administración screens for received movements (SAN-213): readers and actions over the movement
 * RPCs. Every function checks the permission before calling (the RPC checks again), validates its
 * input with zod and maps SQLSTATEs to Spanish messages.
 */
export { SettlementServiceError as MovementServiceError };
export { INBOX_PAGE_SIZE } from '$lib/movements-page';
import { INBOX_PAGE_SIZE } from '$lib/movements-page';

export interface MovementRequestContext {
	requestId: string;
	permissions: readonly string[] | null | undefined;
}

/** Known RPC messages, in the interface's words. Anything else falls back to the code. */
const MESSAGES: [RegExp, string][] = [
	[
		/movement cannot be confirmed/,
		'El movimiento no se puede confirmar: le falta una asignación o está en revisión.'
	],
	[
		/installment balance is insufficient|exceeds open balance|exceed installment amount/,
		'El importe supera lo que queda por pagar de la cuota.'
	],
	[/movement cannot be allocated/, 'El movimiento ya no admite asignaciones.'],
	// SAN-254
	[/movement cannot be changed/, 'El movimiento ya no admite cambios.'],
	[/allocation exceeds movement/, 'Las asignaciones superan el importe del movimiento.'],
	[/allocation cannot be released/, 'Esa asignación ya no se puede liberar.'],
	[/movement cannot be disposed/, 'El movimiento ya no admite una devolución ni «no corresponde».'],
	[
		/declared cash rejection must dispose the whole amount/,
		'El efectivo declarado se rechaza por el importe completo.'
	],
	[
		/confirmed cash requires an audited correction/,
		'El efectivo ya confirmado se corrige desde el pago.'
	],
	[/cash declaration has already been processed/, 'Ese efectivo ya fue procesado.'],
	[/movement does not require review/, 'El movimiento ya no está en revisión.'],
	[/sale must be active/, 'La venta tiene que estar activa.'],
	[/allocation campaign mismatch/, 'El movimiento ya está asignado a otra campaña.'],
	[/invalid sale/, 'La venta no está activa ni pendiente: no admite asignaciones.'],
	// SAN-221
	[
		/invalid operation number/,
		'El número de operación tiene que tener letras o números, hasta 60 caracteres.'
	],
	[
		/source reference reused with different content/,
		'Esta carga ya se hizo con otros datos. Volver a cargar la página y revisar la bandeja.'
	],
	[
		/disposition exceeds the remainder/,
		'El importe supera lo que queda sin asignar del movimiento.'
	],
	[
		/movement campaign is in use/,
		'El movimiento tiene una asignación o un pago vivo: no se puede quitar de la campaña.'
	],
	[
		/movement has open claims/,
		'El movimiento tiene reclamos de cobradores sin resolver. Primero hay que resolverlos o retirarlos.'
	],
	[/movement has no campaign/, 'El movimiento ya no está asignado a ninguna campaña.'],
	[
		/a returned movement requires a refund reference/,
		'La devolución necesita la referencia de la transferencia.'
	],
	// SAN-229
	[
		/only a failed ingestion event can be dismissed/,
		'Ese ingreso ya no figura como fallido. Volver a cargar la página.'
	]
];

const NOT_FOUND: [RegExp, string][] = [
	[/allocation not found/, 'No se encontró la asignación.'],
	[/sale .*not found/, 'No se encontró la venta.'],
	[/claim not found/, 'No se encontró el aviso del cobrador.'],
	[/payment not found/, 'No se encontró el pago.'],
	[/campaign not found/, 'No se encontró la campaña.'],
	[/ingestion event not found/, 'No se encontró el ingreso.'],
	[/collector not found/, 'Ese cobrador no existe.']
];

export function mapMovementError(error: { code?: string; message?: string }) {
	const message = error.message ?? '';
	const known = MESSAGES.find(([pattern]) => pattern.test(message));
	switch (error.code) {
		case '42501':
			return new SettlementServiceError('permission', 'No hay permiso para esta acción.');
		case 'P0002':
			// Say what is missing: the movement, the sale, the allocation or the notice.
			return new SettlementServiceError(
				'not_found',
				NOT_FOUND.find(([pattern]) => pattern.test(message))?.[1] ?? 'No se encontró el movimiento.'
			);
		case '22023':
		case '23514':
			return new SettlementServiceError(
				'validation',
				known?.[1] ?? 'Algún dato no es válido. Revisar el formulario y volver a intentar.'
			);
		case '55000':
		case '23001':
		case '23505':
		case '40001':
		case '40P01':
			return new SettlementServiceError(
				'conflict',
				known?.[1] ?? 'El movimiento cambió mientras tanto. Volver a cargar la página.'
			);
		default:
			return new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE, { cause: error });
	}
}

function authorize(ctx: MovementRequestContext, permission: PermissionCode) {
	if (ctx.permissions == null) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (!hasPermissionIn(ctx.permissions, permission))
		throw new SettlementServiceError('permission', 'No hay permiso para esta acción.');
}
function authorizeWrite(ctx: MovementRequestContext, permission: PermissionCode) {
	authorize(ctx, permission);
	if (!ctx.requestId?.trim())
		throw new SettlementServiceError('validation', 'Falta identificar la solicitud.');
}
async function call<T>(client: SupabaseClient, name: string, args: Record<string, unknown>) {
	try {
		const { data, error } = await client.rpc(name, args);
		if (error) throw mapMovementError(error);
		return data as T;
	} catch (cause) {
		if (cause instanceof SettlementServiceError) throw cause;
		throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE, { cause });
	}
}
function parse<T extends z.ZodType>(schema: T, input: unknown, message: string): z.output<T> {
	const parsed = schema.safeParse(input);
	if (!parsed.success)
		throw new SettlementServiceError('validation', message, { cause: parsed.error });
	return parsed.data;
}

const uuid = z.guid();
const dismissReason = z
	.string()
	.trim()
	.min(1, 'Escribir el motivo.')
	.refine((value) => [...value].length <= 500, 'El motivo supera los 500 caracteres.');
const reason = z
	.string()
	.trim()
	.min(1, 'Escribir el motivo.')
	.refine((value) => [...value].length <= 1000, 'El motivo supera los 1000 caracteres.');
/** Largest `numeric(12,2)` amount, in cents. */
const MAX_CENTS = 999_999_999_999;
/** An amount typed in Argentine format (`60.000,50`, see `parseMoneyInput`), parsed in integer cents. */
const money = z
	.string({ message: 'Escribir un importe.' })
	.trim()
	.min(1, 'Escribir un importe.')
	.transform((value, ctx) => {
		const cents = parseMoneyInput(value);
		if (cents === null) ctx.addIssue({ code: 'custom', message: MONEY_INPUT_FORMAT_MESSAGE });
		else if (cents <= 0)
			ctx.addIssue({ code: 'custom', message: 'El importe tiene que ser mayor que cero.' });
		else if (cents > MAX_CENTS)
			ctx.addIssue({ code: 'custom', message: 'El importe es demasiado grande.' });
		else return cents / 100;
		return z.NEVER;
	});

// --- Readers -------------------------------------------------------------------------------

/** SAN-254: the inbox filters as the RPCs take them. A search that reads as an amount also matches that amount. */
const inboxSearchSchema = z.object({
	collectorId: uuid.nullable().default(null),
	bondNumber: z.number().int().min(0).max(999_999_999).nullable().default(null),
	q: z
		.string()
		.trim()
		.refine((value) => [...value].length <= 200, 'La búsqueda admite hasta 200 caracteres.')
		.default('')
});
function inboxSearchArgs(search: InboxSearch) {
	const value = parse(inboxSearchSchema, search, 'Revisar los filtros de la bandeja.');
	const cents = value.q ? parseMoneyInput(value.q) : null;
	return {
		p_collector_id: value.collectorId,
		p_bond_number: value.bondNumber,
		p_search: value.q || null,
		p_search_amount: cents !== null && cents > 0 && cents <= MAX_CENTS ? cents / 100 : null
	};
}

export async function readInbox(
	client: SupabaseClient,
	campaignId: string,
	filter: InboxFilter,
	page: number,
	ctx: MovementRequestContext,
	search: InboxSearch = {}
): Promise<{ items: InboxRow[]; total: number; counts: InboxCounts }> {
	authorize(ctx, 'movement.view');
	parse(uuid, campaignId, 'Campaña inválida.');
	if (!Number.isSafeInteger(page) || page < 1)
		throw new SettlementServiceError('validation', 'Página inválida.');
	const filters = inboxSearchArgs(search);
	const [rows, counts] = await Promise.all([
		call<(InboxRow & { total_count: number })[]>(client, 'movement_inbox', {
			p_campaign_id: campaignId,
			p_filter: filter,
			p_limit: INBOX_PAGE_SIZE,
			p_offset: (page - 1) * INBOX_PAGE_SIZE,
			...filters
		}),
		call<InboxCounts>(client, 'movement_inbox_counts', { p_campaign_id: campaignId, ...filters })
	]);
	const canViewPayer = hasPermissionIn(ctx.permissions, 'payer.view');
	const items = (rows ?? []).map((row) => ({
		...row,
		// Never the raw database text: it is English and one reason reveals a payer link.
		review_reason: row.needs_review ? reviewReasonText(row.review_reason, canViewPayer) : null,
		total_count: undefined,
		gross_amount: Number(row.gross_amount),
		remainder: Number(row.remainder)
	}));
	return { items, total: Number(rows?.[0]?.total_count ?? 0), counts };
}

/** SAN-229: how many failed events the inbox lists; the section says when there are more. */
export const FAILED_EVENTS_LIMIT = 50;
type FailedEventRow = {
	event_id: string;
	source: FailedIngestionEvent['source'];
	received_at: string;
	error: string | null;
	gross_amount: number | string | null;
	operation_number: string | null;
	total_count: number | string;
};
/** SAN-228: the failed automated events, for who can see them (`ingestion.view` and `movement.identify`). */
export function canViewFailedIngestion(permissions: readonly string[] | null | undefined) {
	return (
		hasPermissionIn(permissions, 'ingestion.view') &&
		hasPermissionIn(permissions, 'movement.identify')
	);
}
export async function readFailedIngestionEvents(
	client: SupabaseClient,
	ctx: Pick<MovementRequestContext, 'permissions'>,
	limit = FAILED_EVENTS_LIMIT
): Promise<{ events: FailedIngestionEvent[]; total: number }> {
	if (ctx.permissions == null) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (!canViewFailedIngestion(ctx.permissions))
		throw new SettlementServiceError('permission', 'No hay permiso para esta acción.');
	const rows = await call<FailedEventRow[] | null>(client, 'ingestion_events_failed', {
		p_limit: limit
	});
	const events = (rows ?? []).map((r) => ({
		eventId: r.event_id,
		source: r.source,
		receivedAt: r.received_at,
		error: r.error,
		grossAmount: r.gross_amount == null ? null : Number(r.gross_amount),
		operationNumber: r.operation_number
	}));
	return { events, total: rows?.length ? Number(rows[0].total_count) : 0 };
}
export const dismissIngestionSchema = z.object({ eventId: uuid, reason: dismissReason });
/** SAN-229: the admin discards a failed event that will never be fixed. The reason is mandatory and audited. */
export async function dismissFailedIngestionEvent(
	client: SupabaseClient,
	input: z.input<typeof dismissIngestionSchema>,
	ctx: MovementRequestContext
) {
	if (ctx.permissions == null) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (!canViewFailedIngestion(ctx.permissions))
		throw new SettlementServiceError('permission', 'No hay permiso para esta acción.');
	if (!ctx.requestId?.trim())
		throw new SettlementServiceError('validation', 'Falta identificar la solicitud.');
	const value = parse(dismissIngestionSchema, input, 'Escribir el motivo.');
	await call(client, 'ingestion_event_dismiss', {
		p_event_id: value.eventId,
		p_reason: value.reason,
		p_request_id: ctx.requestId
	});
}
type DrawAlertsRow = {
	before_cutoff: {
		draw_id: string;
		name: string;
		draw_date: string;
		payment_cutoff_at: string;
		movements: number;
		amount: number | string;
		cash_movements?: number;
		cash_amount?: number | string;
	}[];
	pending_sale: {
		movements: number;
		sales: number;
		amount: number | string;
		oldest_registered_at: string | null;
	} | null;
};
/**
 * S1-14: the draw alerts of a campaign, for the inbox (`movement.view`) and the dashboard
 * (`report.view_operational`). Counts and amounts only, no payer data.
 */
export async function readDrawAlerts(
	client: SupabaseClient,
	campaignId: string,
	ctx: Pick<MovementRequestContext, 'permissions'>
): Promise<DrawAlerts> {
	if (ctx.permissions == null) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (
		!hasPermissionIn(ctx.permissions, 'movement.view') &&
		!hasPermissionIn(ctx.permissions, 'report.view_operational')
	)
		throw new SettlementServiceError('permission', 'No hay permiso para esta acción.');
	parse(uuid, campaignId, 'Campaña inválida.');
	const row = await call<DrawAlertsRow | null>(client, 'movement_draw_alerts', {
		p_campaign_id: campaignId
	});
	const pending = row?.pending_sale;
	return {
		beforeCutoff: (row?.before_cutoff ?? []).map((d) => ({
			drawId: d.draw_id,
			name: d.name,
			drawDate: d.draw_date,
			paymentCutoffAt: d.payment_cutoff_at,
			movements: Number(d.movements),
			amount: Number(d.amount),
			cashMovements: Number(d.cash_movements ?? 0),
			cashAmount: Number(d.cash_amount ?? 0)
		})),
		pendingSale: {
			movements: Number(pending?.movements ?? 0),
			sales: Number(pending?.sales ?? 0),
			amount: Number(pending?.amount ?? 0),
			oldestRegisteredAt: pending?.oldest_registered_at ?? null
		}
	};
}

export async function readMovement(
	client: SupabaseClient,
	movementId: string,
	ctx: MovementRequestContext
): Promise<MovementDetail> {
	authorize(ctx, 'movement.view');
	parse(uuid, movementId, 'Movimiento inválido.');
	const detail = await call<MovementDetail>(client, 'movement_detail', {
		p_movement_id: movementId
	});
	detail.movement.gross_amount = Number(detail.movement.gross_amount);
	detail.movement.remainder = Number(detail.movement.remainder);
	// Never the raw database text: it is English and some reasons reveal a payer link (#239).
	const canViewPayer = hasPermissionIn(ctx.permissions, 'payer.view');
	detail.movement.review_reason = detail.movement.needs_review
		? reviewReasonText(detail.movement.review_reason, canViewPayer)
		: null;
	for (const allocation of detail.allocations) {
		allocation.amount = Number(allocation.amount);
		allocation.release_reason = releaseReasonText(allocation.release_reason, canViewPayer);
	}
	return detail;
}

export async function lookupSale(
	client: SupabaseClient,
	campaignId: string,
	bondNumber: string,
	ctx: MovementRequestContext
): Promise<SaleLookup | null> {
	authorize(ctx, 'movement.identify');
	parse(uuid, campaignId, 'Campaña inválida.');
	const number = parse(
		z.coerce.number().int().min(0).max(2_147_483_647),
		bondNumber.trim(),
		'Escribir un número de bono.'
	);
	const sale = await call<SaleLookup | null>(client, 'movement_sale_lookup', {
		p_campaign_id: campaignId,
		p_bond_number: number
	});
	if (!sale) return null;
	return {
		...sale,
		installments: sale.installments.map((i) => ({
			...i,
			amount: Number(i.amount),
			open: Number(i.open)
		}))
	};
}

// --- Actions -------------------------------------------------------------------------------

export const manualMovementSchema = z.object({
	amount: money,
	paidDate: z.string().date('Elegir la fecha del pago.'),
	paidTime: z
		.string()
		.regex(/^([01]\d|2[0-3]):[0-5]\d$/, 'Escribir la hora como 14:30.')
		.optional()
		.or(z.literal('').transform(() => undefined)),
	operationNumber: z
		.string()
		.trim()
		.transform((value) => value.toUpperCase().replace(/[^A-Z0-9]/g, ''))
		.optional(),
	receivingAccount: z.string().trim().max(200).optional(),
	// The column allows 1..200 characters (20270147); counted as code points, like the database.
	concept: z
		.string()
		.trim()
		.refine((value) => [...value].length <= 200, 'El concepto admite hasta 200 caracteres.')
		.optional(),
	// SAN-254: the collector who reported the transfer, when one did.
	reportedCollectorId: uuid.optional().or(z.literal('').transform(() => undefined))
});

/** Buenos Aires wall time to an ISO instant (Argentina has no daylight saving: UTC-3). */
export function buenosAiresInstant(date: string, time?: string) {
	return `${date}T${time ?? '00:00'}:00-03:00`;
}

export async function createManualMovement(
	client: SupabaseClient,
	input: z.input<typeof manualMovementSchema>,
	ctx: MovementRequestContext
): Promise<{ movementId: string; created: boolean }> {
	authorizeWrite(ctx, 'movement.create');
	const value = parse(manualMovementSchema, input, 'Revisar los datos de la transferencia.');
	if (new Date(buenosAiresInstant(value.paidDate, value.paidTime)).getTime() > Date.now())
		throw new SettlementServiceError('validation', 'La fecha del pago no puede ser futura.');
	const result = await call<{ movement_id: string | null; created: boolean; replay: boolean }>(
		client,
		'movement_create_manual',
		{
			p_gross_amount: value.amount,
			p_paid_at: buenosAiresInstant(value.paidDate, value.paidTime),
			p_paid_at_precision: value.paidTime ? 'instant' : 'date_only',
			p_method: 'transfer',
			p_operation_number: value.operationNumber || null,
			p_receiving_account: value.receivingAccount || null,
			p_concept: value.concept || null,
			p_request_id: ctx.requestId
		}
	);
	if (!result.movement_id) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	// A retry with the same key gets the same movement back, so a failure here is fixed by sending again.
	// An operation number that already existed is another person's movement: its report is not overwritten.
	if (value.reportedCollectorId && (result.created || result.replay))
		await call<boolean>(client, 'movement_set_reported_collector', {
			p_movement_id: result.movement_id,
			p_collector_id: value.reportedCollectorId,
			p_request_id: ctx.requestId
		});
	// Not created and not a replay of this same request: a movement with that operation number already existed.
	return { movementId: result.movement_id, created: result.created || result.replay };
}

/** SAN-254: who enters or identifies movements records which collector reported one (null clears it). */
export function canSetReportedCollector(permissions: readonly string[] | null | undefined) {
	return (
		hasPermissionIn(permissions, 'movement.create') ||
		hasPermissionIn(permissions, 'movement.identify')
	);
}
export const reportedCollectorSchema = z.object({
	movementId: uuid,
	collectorId: uuid.nullable()
});
export async function setReportedCollector(
	client: SupabaseClient,
	input: z.input<typeof reportedCollectorSchema>,
	ctx: MovementRequestContext
): Promise<boolean> {
	if (ctx.permissions == null) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (!canSetReportedCollector(ctx.permissions))
		throw new SettlementServiceError('permission', 'No hay permiso para esta acción.');
	if (!ctx.requestId?.trim())
		throw new SettlementServiceError('validation', 'Falta identificar la solicitud.');
	const value = parse(reportedCollectorSchema, input, 'Elegir un cobrador de la lista.');
	return call<boolean>(client, 'movement_set_reported_collector', {
		p_movement_id: value.movementId,
		p_collector_id: value.collectorId,
		p_request_id: ctx.requestId
	});
}

export const allocateSchema = z.object({
	movementId: uuid,
	saleId: uuid,
	items: z
		.array(z.object({ installmentId: uuid, amount: money }))
		.min(1, 'Elegir al menos una cuota.')
		.refine(
			(items) => new Set(items.map((item) => item.installmentId)).size === items.length,
			'Cuota repetida.'
		)
});
export async function allocateMovement(
	client: SupabaseClient,
	input: z.input<typeof allocateSchema>,
	ctx: MovementRequestContext
) {
	authorizeWrite(ctx, 'movement.identify');
	const value = parse(allocateSchema, input, 'Revisar las cuotas y los importes.');
	await call(client, 'movement_allocate', {
		p_movement_id: value.movementId,
		p_sale_id: value.saleId,
		p_items: value.items.map((item) => ({
			installment_id: item.installmentId,
			amount: item.amount
		})),
		p_request_id: ctx.requestId
	});
}

export async function confirmMovement(
	client: SupabaseClient,
	movementId: string,
	ctx: MovementRequestContext
): Promise<{ status: string; paymentIds: string[] }> {
	authorizeWrite(ctx, 'movement.confirm');
	parse(uuid, movementId, 'Movimiento inválido.');
	const result = await call<{ status: string; payment_ids: string[] }>(client, 'movement_confirm', {
		p_movement_id: movementId,
		p_request_id: ctx.requestId
	});
	return { status: result.status, paymentIds: result.payment_ids ?? [] };
}

export const releaseSchema = z.object({ allocationId: uuid, reason });
export async function releaseAllocation(
	client: SupabaseClient,
	input: z.input<typeof releaseSchema>,
	ctx: MovementRequestContext
) {
	authorizeWrite(ctx, 'movement.identify');
	const value = parse(releaseSchema, input, 'Escribir el motivo.');
	await call(client, 'movement_allocation_release', {
		p_allocation_id: value.allocationId,
		p_reason: value.reason,
		p_request_id: ctx.requestId
	});
}

export const disposeSchema = z
	.object({
		movementId: uuid,
		kind: z.enum(['return', 'not_applicable']),
		// Without an amount the RPC disposes of the whole remainder (a cash declaration: its whole amount).
		amount: money.optional(),
		reason,
		refundReference: z.string().trim().max(1000).optional()
	})
	.refine((value) => value.kind !== 'return' || !!value.refundReference, {
		message: 'Escribir la referencia de la transferencia de devolución.',
		path: ['refundReference']
	});
export async function disposeMovement(
	client: SupabaseClient,
	input: z.input<typeof disposeSchema>,
	ctx: MovementRequestContext
) {
	authorizeWrite(ctx, 'movement.reject');
	const value = parse(disposeSchema, input, 'Revisar el importe y el motivo.');
	await call(client, 'movement_dispose', {
		p_movement_id: value.movementId,
		p_kind: value.kind,
		p_amount: value.amount ?? null,
		p_reason: value.reason,
		p_refund_reference: value.kind === 'return' ? value.refundReference : null,
		p_request_id: ctx.requestId
	});
}

export const reviewClearSchema = z.object({ movementId: uuid, reason });
export async function clearReview(
	client: SupabaseClient,
	input: z.input<typeof reviewClearSchema>,
	ctx: MovementRequestContext
) {
	authorizeWrite(ctx, 'movement.identify');
	const value = parse(reviewClearSchema, input, 'Escribir el motivo.');
	await call(client, 'movement_review_clear', {
		p_movement_id: value.movementId,
		p_reason: value.reason,
		p_request_id: ctx.requestId
	});
}

/** SAN-221: gives a movement whose campaign was fixed by a released allocation back to every campaign's inbox. */
export async function clearCampaign(
	client: SupabaseClient,
	input: z.input<typeof reviewClearSchema>,
	ctx: MovementRequestContext
) {
	authorizeWrite(ctx, 'movement.identify');
	const value = parse(reviewClearSchema, input, 'Escribir el motivo.');
	await call(client, 'movement_campaign_clear', {
		p_movement_id: value.movementId,
		p_reason: value.reason,
		p_request_id: ctx.requestId
	});
}

export const resolveClaimSchema = z.object({
	movementId: uuid,
	claimId: uuid.nullable(),
	reason
});
export async function resolveClaims(
	client: SupabaseClient,
	input: z.input<typeof resolveClaimSchema>,
	ctx: MovementRequestContext
) {
	authorizeWrite(ctx, 'movement.identify');
	const value = parse(resolveClaimSchema, input, 'Elegir un aviso y escribir el motivo.');
	await call(client, 'movement_claim_resolve', {
		p_movement_id: value.movementId,
		p_claim_id: value.claimId,
		p_reason: value.reason,
		p_request_id: ctx.requestId
	});
}
