import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';
import { hasPermissionIn } from '$lib/server/auth/permissions';
import type { PermissionCode } from '$lib/server/auth/permission-codes';
import {
	readCashInCustody,
	readEligibilityDateChanges,
	readMyCashInCustody
} from '$lib/server/repositories/cash-movements';
import { mapSettlementRpcError, SettlementServiceError } from './settlements';

export interface CashRequestContext {
	requestId: string;
	permissions: readonly string[] | null | undefined;
}
const reason = z
	.string()
	.trim()
	.min(1)
	.refine((s) => [...s].length <= 1000);
export const overrideEligibilityDateSchema = z.object({
	paymentId: z.guid(),
	newDate: z.string().date(),
	reason
});
export interface EligibilityOverrideResult {
	payment_id: string;
	campaign_id: string;
	counts_from_date: string;
	counts_from_date_overridden: true;
	stale_draw_ids: string[];
}
export function mapCashMovementError(error: { code?: string; message?: string }) {
	switch (error.code) {
		case '42501':
			return new SettlementServiceError('permission', 'No hay permiso para esta acción.');
		case '22023':
		case '23514':
			return new SettlementServiceError('validation', 'Revisar la fecha, el importe y el motivo.');
		case 'P0002':
			return new SettlementServiceError('not_found', 'No se encontró el cobro.');
		case '55000':
			return new SettlementServiceError(
				'conflict',
				'El cobro no admite este cambio o hay un padrón afectado congelado.'
			);
		case '23001':
		case '23505':
			return new SettlementServiceError('conflict', 'El cobro ya no admite este cambio.');
		case 'FF156':
			return mapSettlementRpcError(error);
		default:
			return new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE, { cause: error });
	}
}
function authorize(ctx: CashRequestContext, permission: PermissionCode) {
	if (ctx.permissions == null) throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (!hasPermissionIn(ctx.permissions, permission))
		throw new SettlementServiceError('permission', 'No hay permiso para esta acción.');
	if (!ctx.requestId.trim())
		throw new SettlementServiceError('validation', 'Falta identificar la solicitud.');
}
async function execute<T>(
	operation: () => PromiseLike<{
		data: T | null;
		error: { code?: string; message?: string } | null;
	}>
): Promise<T> {
	try {
		const result = await operation();
		if (result.error) throw mapCashMovementError(result.error);
		return result.data as T;
	} catch (cause) {
		if (cause instanceof SettlementServiceError) throw cause;
		throw new SettlementServiceError('internal', GENERIC_ERROR_MESSAGE, { cause });
	}
}
function validatePage(page: number) {
	if (!Number.isSafeInteger(page) || page < 1)
		throw new SettlementServiceError('validation', 'Página inválida.');
}
function validateFilter(id: string | null) {
	if (id !== null && !z.guid().safeParse(id).success)
		throw new SettlementServiceError('validation', 'Filtro inválido.');
}
export async function overridePaymentEligibilityDate(
	client: SupabaseClient,
	input: z.input<typeof overrideEligibilityDateSchema>,
	ctx: CashRequestContext
): Promise<EligibilityOverrideResult> {
	authorize(ctx, 'movement.override_eligibility_date');
	const parsed = overrideEligibilityDateSchema.safeParse(input);
	if (!parsed.success)
		throw new SettlementServiceError(
			'validation',
			'Revisar la fecha y el motivo de hasta 1000 caracteres.'
		);
	return execute<EligibilityOverrideResult>(async () => {
		const result = await client.rpc('payment_override_eligibility_date', {
			p_payment_id: parsed.data.paymentId,
			p_new_date: parsed.data.newDate,
			p_reason: parsed.data.reason,
			p_request_id: ctx.requestId
		});
		const known =
			result.error && OVERRIDE_MESSAGES.find(([re]) => re.test(result.error?.message ?? ''));
		if (known) throw new SettlementServiceError(known[1], known[2]);
		return result;
	});
}
/** S1-14: the override's own refusals, said precisely (the database messages are English). */
const OVERRIDE_MESSAGES: [RegExp, 'validation' | 'conflict' | 'permission', string][] = [
	[
		/eligibility date must be between declaration and registration/,
		'validation',
		'La fecha tiene que estar entre el día declarado y el día en que se registró el cobro.'
	],
	[
		/an affected draw has a frozen roster/,
		'conflict',
		'Un sorteo afectado ya tiene el padrón congelado: la fecha no se puede cambiar. Si hace falta, corregir el pago.'
	],
	[
		/only an admin can override cash in a closed settlement/,
		'permission',
		'Con la rendición cerrada, solo un administrador puede cambiar esta fecha.'
	],
	[
		/only confirmed collector cash has an eligibility override/,
		'conflict',
		'Solo se puede cambiar la fecha del efectivo de un cobrador ya confirmado.'
	]
];
export async function myCashInCustody(
	client: SupabaseClient,
	page: number,
	ctx: CashRequestContext
) {
	authorize(ctx, 'movement.view_own');
	validatePage(page);
	return execute(() => readMyCashInCustody(client, page));
}
export async function cashInCustody(
	client: SupabaseClient,
	filters: { campaignId: string | null; collectorId: string | null; page: number },
	ctx: CashRequestContext
) {
	authorize(ctx, 'movement.view');
	validatePage(filters.page);
	validateFilter(filters.campaignId);
	validateFilter(filters.collectorId);
	return execute(() =>
		readCashInCustody(client, filters.campaignId, filters.collectorId, filters.page)
	);
}
export async function eligibilityDateChanges(
	client: SupabaseClient,
	campaignId: string | null,
	page: number,
	ctx: CashRequestContext
) {
	authorize(ctx, 'movement.view');
	validatePage(page);
	validateFilter(campaignId);
	return execute(() => readEligibilityDateChanges(client, campaignId, page));
}
/** Reuses the audited disposition RPC; releasing the proposals and rejecting is one transaction. */
export async function rejectDeclaredCash(
	client: SupabaseClient,
	input: { movementId: string; reason: string },
	ctx: CashRequestContext
) {
	authorize(ctx, 'movement.reject');
	const parsed = z.object({ movementId: z.guid(), reason }).safeParse(input);
	if (!parsed.success)
		throw new SettlementServiceError('validation', 'Ingresar un motivo de hasta 1000 caracteres.');
	return execute<string>(() =>
		client.rpc('movement_dispose', {
			p_movement_id: parsed.data.movementId,
			p_kind: 'not_applicable',
			p_amount: null,
			p_reason: parsed.data.reason,
			p_refund_reference: null,
			p_request_id: ctx.requestId
		})
	);
}
