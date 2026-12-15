import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { PAYMENT_ANNULMENT_REASON_MAX } from '$lib/domain/payments';
import { hasPermissionIn } from '$lib/server/auth/permissions';
import type { PermissionCode } from '$lib/server/auth/permission-codes';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';
import { SettlementServiceError } from './settlements';
import { buenosAiresInstant } from './movements';

/**
 * Collector-submitted payments (SAN-147). `submitCollectorPayment` registers cash only and creates a received
 * movement; a transfer is notified with `submitTransferClaim` (S1-13), never as a payment (SAN-223).
 * Cash counts after manual confirmation, independently of settlement close. The collector is NEVER an input: the RPC resolves it
 * from the session. Errors are translated to neutral Spanish here (the database messages are English).
 */

export const COLLECTOR_NOTE_MAX = 500;

const uuid = z.guid();
/** numeric(12,2): positive, at most 2 decimals, below 10^10. */
const money = z.coerce.number().positive().max(9_999_999_999.99).multipleOf(0.01);

export const submitCollectorPaymentSchema = z.object({
	saleId: uuid,
	installmentId: uuid,
	amount: money,
	paymentMethod: z.literal('cash'),
	paymentDate: z.string().date().optional(),
	note: z
		.string()
		.trim()
		.refine((s) => [...s].length <= COLLECTOR_NOTE_MAX)
		.optional()
});
export const attachCollectorPaymentSchema = z.object({ settlementId: uuid, paymentId: uuid });
export const rejectCollectorPaymentSchema = z.object({
	paymentId: uuid,
	reason: z
		.string()
		.trim()
		.min(1)
		.refine((reason) => [...reason].length <= PAYMENT_ANNULMENT_REASON_MAX)
});
export type SubmitCollectorPaymentInput = z.input<typeof submitCollectorPaymentSchema>;

export interface CollectorPaymentContext {
	requestId?: string | null;
	permissions: readonly string[] | null;
}
type RpcError = { code?: string; message?: string };

const MESSAGES: [RegExp, string][] = [
	[
		/transfer payments must be notified/,
		'Las transferencias se avisan con «Avisar transferencia», no como cobro en efectivo.'
	],
	[/date cannot be in the future/, 'La fecha del cobro no puede ser futura.'],
	[
		/payment date cannot be before the sale date/,
		'La fecha del cobro no puede ser anterior a la fecha de la venta.'
	],
	[
		/exceed installment amount/,
		'El importe supera el saldo de la cuota, contando los cobros pendientes.'
	],
	[/must equal the payment amount/, 'El importe no coincide con el monto aplicado a la cuota.'],
	[/installment is not collectable/, 'Esta cuota ya no admite cobros.'],
	[/sale must be active|campaign must be active/, 'La venta o la campaña ya no están activas.'],
	[/only a draft submitted/, 'Este cobro ya fue procesado.'],
	[/open settlement|settlement must be open/, 'La rendición ya no está abierta.'],
	[/collector and campaign/, 'El cobro pertenece a otro cobrador o campaña.'],
	[
		/operation number or time of the transfer is required/,
		'Escribir el número de operación o la hora de la transferencia.'
	],
	[/transfer time cannot be in the future/, 'La hora de la transferencia no puede ser futura.'],
	[/invalid operation number/, 'El número de operación tiene que tener letras o números.'],
	[/invalid installment/, 'Esa cuota ya no admite avisos: está paga o el importe supera su saldo.'],
	[/invalid claim/, 'Revisar el importe, la fecha y la hora de la transferencia.'],
	[
		/active claim for this operation number already exists/,
		'Ya hay un aviso activo con ese número de operación.'
	]
];

export function mapCollectorPaymentError(error: RpcError): SettlementServiceError {
	const text = error.message ?? '';
	const known = MESSAGES.find(([pattern]) => pattern.test(text))?.[1];
	if (error.code === '42501')
		return new SettlementServiceError('permission', 'No hay permiso para esta acción.');
	if (error.code === 'P0002')
		return new SettlementServiceError('not_found', 'No se encontró la venta o el cobro.');
	if (['22023', '23514'].includes(error.code ?? ''))
		return new SettlementServiceError('validation', known ?? 'Datos del cobro inválidos.');
	if (['55000', '23505', '23001', 'P0001'].includes(error.code ?? ''))
		return new SettlementServiceError('conflict', known ?? 'El cobro ya no se puede modificar.');
	return new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE, { cause: error });
}

function requireAll(permissions: readonly string[] | null, ...needed: PermissionCode[]) {
	if (permissions == null) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (!needed.every((p) => hasPermissionIn(permissions, p)))
		throw new SettlementServiceError('permission', 'No hay permiso para esta acción.');
}

async function rpc<T>(client: SupabaseClient, name: string, args: Record<string, unknown>) {
	let result: { data: T | null; error: RpcError | null };
	try {
		result = await client.rpc(name, args);
	} catch (cause) {
		throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE, { cause });
	}
	if (result.error) throw mapCollectorPaymentError(result.error);
	return result.data as T;
}

/** Collector: register a cash collection of one installment. Returns the cash movement id. Transfers go through `submitTransferClaim`. */
export async function submitCollectorPayment(
	client: SupabaseClient,
	input: SubmitCollectorPaymentInput,
	ctx: CollectorPaymentContext
) {
	requireAll(ctx.permissions, 'payment.create_own');
	const p = submitCollectorPaymentSchema.safeParse(input);
	if (!p.success)
		throw new SettlementServiceError('validation', 'Datos del cobro inválidos.', {
			cause: p.error
		});
	return rpc<string>(client, 'portal_payment_submit', {
		p_sale_id: p.data.saleId,
		p_amount: p.data.amount,
		p_payment_method: p.data.paymentMethod,
		p_applications: [{ installment_id: p.data.installmentId, amount_applied: p.data.amount }],
		p_payment_date: p.data.paymentDate ?? null,
		p_request_id: ctx.requestId ?? null,
		p_note: p.data.note || null
	});
}

export const OPERATION_NUMBER_MAX = 60;
export const submitTransferClaimSchema = z
	.object({
		saleId: uuid,
		installmentId: uuid,
		amount: money,
		/**
		 * SAN-222: one transfer that covers several installments of the same sale: the split of `amount`.
		 * Without it the whole amount goes to `installmentId`. Distinct installments, each amount above zero,
		 * and the parts add up to `amount` (the database checks all of it again, under the locks).
		 */
		applications: z
			.array(z.object({ installmentId: uuid, amount: money }))
			.min(1)
			.max(100)
			.optional(),
		operationNumber: z
			.string()
			.trim()
			.max(OPERATION_NUMBER_MAX)
			// Only letters and digits count: the database normalises «12-34 a» to «1234A».
			.refine((s) => s === '' || /[a-z0-9]/i.test(s))
			.optional(),
		paidDate: z.string().date(),
		/** `HH:MM`, Buenos Aires. Required without an operation number: the matcher compares times. */
		paidTime: z
			.string()
			.regex(/^([01]\d|2[0-3]):[0-5]\d$/)
			.optional()
	})
	.refine((v) => Boolean(v.operationNumber) || Boolean(v.paidTime))
	.refine(
		(v) =>
			!v.applications ||
			(new Set(v.applications.map((a) => a.installmentId.toLowerCase())).size ===
				v.applications.length &&
				v.applications.some(
					(a) => a.installmentId.toLowerCase() === v.installmentId.toLowerCase()
				) &&
				v.applications.reduce((sum, a) => sum + Math.round(a.amount * 100), 0) ===
					Math.round(v.amount * 100))
	);
export type SubmitTransferClaimInput = z.input<typeof submitTransferClaimSchema>;
export type TransferClaimStatus = 'open' | 'matched' | 'in_review' | 'withdrawn' | 'expired';

/**
 * Collector: notify a transfer with the receipt data (S1-13). It is a claim, not a payment: the system
 * looks for the transfer that arrived and administración confirms it. The operation number is
 * preferred; without it, the amount and the time of the transfer have to match. One transfer may cover
 * several installments of the same sale (SAN-222): `applications` splits the amount among them.
 */
export async function submitTransferClaim(
	client: SupabaseClient,
	input: SubmitTransferClaimInput,
	ctx: CollectorPaymentContext
) {
	requireAll(ctx.permissions, 'payment.create_own', 'movement.claim_own');
	const p = submitTransferClaimSchema.safeParse(input);
	if (!p.success || !ctx.requestId?.trim())
		throw new SettlementServiceError('validation', 'Datos de la transferencia inválidos.', {
			cause: p.success ? undefined : p.error
		});
	return rpc<{ claim_id: string; status: TransferClaimStatus; replay: boolean }>(
		client,
		'portal_transfer_claim_submit',
		{
			p_sale_id: p.data.saleId,
			p_amount: p.data.amount,
			p_applications: (
				p.data.applications ?? [{ installmentId: p.data.installmentId, amount: p.data.amount }]
			).map((a) => ({ installment_id: a.installmentId, amount_applied: a.amount })),
			p_operation_number: p.data.operationNumber || null,
			p_paid_at: buenosAiresInstant(p.data.paidDate, p.data.paidTime),
			p_request_id: ctx.requestId
		}
	);
}

/** Operator/treasury: include a submitted draft in an open settlement of that collector. */
export async function attachCollectorPayment(
	client: SupabaseClient,
	input: { settlementId: string; paymentId: string },
	ctx: CollectorPaymentContext
) {
	const p = attachCollectorPaymentSchema.safeParse(input);
	if (!p.success)
		throw new SettlementServiceError('validation', 'Datos del cobro inválidos.', {
			cause: p.error
		});
	requireAll(ctx.permissions, 'payment.create', 'settlement.update_open');
	return rpc<void>(client, 'settlement_attach_collector_payment', {
		p_settlement_id: p.data.settlementId,
		p_payment_id: p.data.paymentId,
		p_request_id: ctx.requestId ?? null
	});
}

/** Operator/treasury: reject a submitted draft; the reason is shown to the collector. */
export async function rejectCollectorPayment(
	client: SupabaseClient,
	input: { paymentId: string; reason: string },
	ctx: CollectorPaymentContext
) {
	const p = rejectCollectorPaymentSchema.safeParse(input);
	if (!p.success)
		throw new SettlementServiceError('validation', 'Ingresar un motivo del rechazo.', {
			cause: p.error
		});
	requireAll(ctx.permissions, 'payment.create', 'settlement.update_open');
	return rpc<void>(client, 'settlement_reject_collector_payment', {
		p_payment_id: p.data.paymentId,
		p_reason: p.data.reason,
		p_request_id: ctx.requestId ?? null
	});
}
