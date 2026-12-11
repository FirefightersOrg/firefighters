import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { hasPermissionIn } from '$lib/server/auth/permissions';
import { mapSettlementRpcError, SettlementServiceError } from './settlements';

export { SettlementServiceError as PaymentCorrectionServiceError };
export function mapPaymentCorrectionRpcError(error: { code?: string; message?: string }) {
	if (
		error.code === '55000' &&
		error.message ===
			"This payment's sale was moved to another collector. Correct the sale collector back before annulling or correcting this payment."
	)
		return new SettlementServiceError(
			'conflict',
			'La venta de este pago fue reasignada a otro cobrador. Primero hay que devolver la venta al cobrador original para anular o corregir el pago.'
		);
	const message = error.message ?? '';
	// SAN-211: movement payments (corrections and reversals).
	if (error.code === '22023' && /keeps the movement method/.test(message))
		return new SettlementServiceError(
			'validation',
			'Un pago con movimiento tiene el medio de pago del movimiento. Hay que anularlo o revertirlo y cargar el movimiento correcto.'
		);
	if (error.code === '22023' && /already has a live payment for that sale/.test(message))
		return new SettlementServiceError(
			'validation',
			'El movimiento ya tiene un pago vigente para esa venta.'
		);
	if (error.code === '22023' && /already reverted/.test(message))
		return new SettlementServiceError('conflict', 'El movimiento ya está revertido.');
	if (error.code === '55000' && /from the open settlement/.test(message))
		return new SettlementServiceError(
			'conflict',
			'Primero hay que sacar el pago de la rendición abierta.'
		);
	return mapSettlementRpcError(error);
}
const uuid = z.guid();
const reason = z
	.string()
	.trim()
	.min(1)
	.refine((value) => Array.from(value).length <= 1000, 'El motivo supera los 1000 caracteres.');
const money = z.coerce.number().positive().max(9_999_999_999.99).multipleOf(0.01);
export const annulPaymentSchema = z.object({ paymentId: uuid, reason });
export const correctPaymentMethodSchema = annulPaymentSchema.extend({
	newMethod: z.enum(['cash', 'transfer'])
});
export const reassociateTransferSchema = annulPaymentSchema.extend({
	newSaleId: uuid,
	applications: z
		.array(z.object({ installmentId: uuid, amountApplied: money }))
		.min(1)
		.refine(
			(values) => new Set(values.map((value) => value.installmentId)).size === values.length,
			'Cuota repetida.'
		)
});
export interface PaymentCorrectionRequestContext {
	requestId: string | null;
	permissions: readonly string[] | null;
}

async function correct<T extends z.ZodType>(
	client: SupabaseClient,
	schema: T,
	input: z.input<T>,
	ctx: PaymentCorrectionRequestContext,
	name: string,
	extra: (value: z.output<T>) => Record<string, unknown>
) {
	if (ctx?.permissions == null)
		throw new SettlementServiceError(
			'internal',
			'No se pudieron cargar los permisos de corrección.'
		);
	if (!hasPermissionIn(ctx.permissions, 'payment.annul'))
		throw new SettlementServiceError('permission', 'Hace falta el permiso de corrección de pagos.');
	const parsed = schema.safeParse(input);
	if (!parsed.success)
		throw new SettlementServiceError('validation', 'Corrección de pago inválida.', {
			cause: parsed.error
		});
	const value = parsed.data as z.output<T> & { paymentId: string; reason: string };
	try {
		const { data, error } = await client.rpc(name, {
			p_payment_id: value.paymentId,
			p_reason: value.reason,
			p_request_id: ctx.requestId,
			...extra(parsed.data)
		});
		if (error) throw mapPaymentCorrectionRpcError(error);
		return data as string | null;
	} catch (cause) {
		if (cause instanceof SettlementServiceError) throw cause;
		throw new SettlementServiceError('internal', 'No se pudo corregir el pago.', { cause });
	}
}
export function annulPayment(
	client: SupabaseClient,
	input: z.input<typeof annulPaymentSchema>,
	ctx: PaymentCorrectionRequestContext
) {
	return correct(client, annulPaymentSchema, input, ctx, 'payment_annul', () => ({}));
}
export function correctPaymentMethod(
	client: SupabaseClient,
	input: z.input<typeof correctPaymentMethodSchema>,
	ctx: PaymentCorrectionRequestContext
) {
	return correct(client, correctPaymentMethodSchema, input, ctx, 'payment_correct_method', (p) => ({
		p_new_method: p.newMethod
	}));
}
export function reassociateTransfer(
	client: SupabaseClient,
	input: z.input<typeof reassociateTransferSchema>,
	ctx: PaymentCorrectionRequestContext
) {
	return correct(
		client,
		reassociateTransferSchema,
		input,
		ctx,
		'payment_reassociate_transfer',
		(p) => ({
			p_new_sale_id: p.newSaleId,
			p_applications: p.applications.map((application) => ({
				installment_id: application.installmentId,
				amount_applied: application.amountApplied
			}))
		})
	);
}

// SAN-211: draw impact of a correction or a reversal (design 4.3 and 5.11). A frozen roster is never changed:
// the list tells administración what to regenerate (generated roster) or decide (a prize of a frozen roster).
const drawImpactSchema = z.array(
	z.object({
		side: z.enum(['source', 'destination']),
		payment_id: uuid,
		draw_id: uuid,
		draw_name: z.string(),
		payment_cutoff_at: z.string(),
		roster_id: uuid,
		roster_status: z.enum(['generated', 'frozen']),
		bond_id: uuid,
		number_value: z.number().int(),
		eligible: z.boolean(),
		awards: z.array(
			z.object({
				award_id: uuid,
				prize_id: uuid,
				prize_name: z.string(),
				prize_status: z.string(),
				award_status: z.string()
			})
		),
		action: z.enum(['regenerate', 'review_prize', 'delivered', 'none'])
	})
);
export type DrawImpact = z.infer<typeof drawImpactSchema>;
export const revertMovementSchema = z.object({ movementId: uuid, reason });
const revertResultSchema = z.object({
	movement_id: uuid,
	status: z.literal('reverted'),
	annulled_payment_ids: z.array(uuid),
	impact: drawImpactSchema,
	stale_draw_ids: z.array(uuid)
});
export type MovementRevertResult = z.infer<typeof revertResultSchema>;

function requirePermission(
	ctx: PaymentCorrectionRequestContext,
	permission: 'payment.annul' | 'movement.revert'
) {
	if (ctx?.permissions == null)
		throw new SettlementServiceError(
			'internal',
			'No se pudieron cargar los permisos de corrección.'
		);
	if (!hasPermissionIn(ctx.permissions, permission))
		throw new SettlementServiceError(
			'permission',
			permission === 'movement.revert'
				? 'Hace falta el permiso para revertir movimientos.'
				: 'Hace falta el permiso de corrección de pagos.'
		);
}

async function callParsed<T>(
	client: SupabaseClient,
	name: string,
	args: Record<string, unknown>,
	schema: z.ZodType<T>,
	failure: string
): Promise<T> {
	try {
		const { data, error } = await client.rpc(name, args);
		if (error) throw mapPaymentCorrectionRpcError(error);
		const parsed = schema.safeParse(data);
		if (!parsed.success)
			throw new SettlementServiceError('internal', failure, { cause: parsed.error });
		return parsed.data;
	} catch (cause) {
		if (cause instanceof SettlementServiceError) throw cause;
		throw new SettlementServiceError('internal', failure, { cause });
	}
}

export function paymentCorrectionImpact(
	client: SupabaseClient,
	paymentId: string,
	ctx: PaymentCorrectionRequestContext,
	newSaleId: string | null = null
): Promise<DrawImpact> {
	requirePermission(ctx, 'payment.annul');
	if (
		!uuid.safeParse(paymentId).success ||
		(newSaleId !== null && !uuid.safeParse(newSaleId).success)
	)
		throw new SettlementServiceError('validation', 'Pago o venta inválidos.');
	return callParsed(
		client,
		'payment_correction_impact',
		{ p_payment_id: paymentId, p_new_sale_id: newSaleId },
		drawImpactSchema,
		'No se pudo calcular el impacto en los sorteos.'
	);
}

export function movementRevertImpact(
	client: SupabaseClient,
	movementId: string,
	ctx: PaymentCorrectionRequestContext
): Promise<DrawImpact> {
	requirePermission(ctx, 'movement.revert');
	if (!uuid.safeParse(movementId).success)
		throw new SettlementServiceError('validation', 'Movimiento inválido.');
	return callParsed(
		client,
		'movement_revert_impact',
		{ p_movement_id: movementId },
		drawImpactSchema,
		'No se pudo calcular el impacto en los sorteos.'
	);
}

export function revertMovement(
	client: SupabaseClient,
	input: z.input<typeof revertMovementSchema>,
	ctx: PaymentCorrectionRequestContext
): Promise<MovementRevertResult> {
	requirePermission(ctx, 'movement.revert');
	const parsed = revertMovementSchema.safeParse(input);
	if (!parsed.success)
		throw new SettlementServiceError('validation', 'Reversión inválida.', { cause: parsed.error });
	return callParsed(
		client,
		'movement_revert',
		{
			p_movement_id: parsed.data.movementId,
			p_reason: parsed.data.reason,
			// The SQL replay key is required; a caller without one still gets a unique, non-replayable request.
			p_request_id: ctx.requestId ?? crypto.randomUUID()
		},
		revertResultSchema,
		'No se pudo revertir el movimiento.'
	);
}
