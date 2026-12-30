import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { hasPermissionIn } from '$lib/server/auth/permissions';
import { saleRegisterSchema } from '$lib/schemas/sale';
import { SaleServiceError } from './sales';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

const text = (max: number) =>
	z
		.string()
		.trim()
		.refine((s) => [...s].length <= max);
export const newPortalBuyerSchema = z.object({
	firstName: text(100).refine((s) => s.length > 0),
	lastName: text(100).refine((s) => s.length > 0),
	phone: text(50).refine((s) => s.length > 0),
	address: text(500),
	document: text(30)
});
export const portalSaleSchema = saleRegisterSchema
	.omit({ buyerId: true })
	.extend({
		buyerId: z.guid().nullable(),
		newBuyer: newPortalBuyerSchema.nullable(),
		collectInitial: z.boolean()
	})
	.refine((v) => (v.buyerId !== null) !== (v.newBuyer !== null));
export type PortalSaleInput = z.output<typeof portalSaleSchema>;
export interface SaleRequestContext {
	requestId: string;
	permissions: readonly string[] | null | undefined;
}

function authorize(
	ctx: SaleRequestContext,
	permission: 'sale.create' | 'sale.create_own' | 'campaign.update'
) {
	if (ctx.permissions == null) throw new SaleServiceError('internal', GENERIC_ERROR_MESSAGE);
	if (!hasPermissionIn(ctx.permissions, permission))
		throw new SaleServiceError('permission', 'No hay permiso para esta acción.');
}
export function portalSaleError(error: { code?: string }): SaleServiceError {
	switch (error.code) {
		case '42501':
			return new SaleServiceError('permission', 'No hay permiso para esta acción.');
		case 'P0002':
			return new SaleServiceError('not_found', 'Venta, bono o comprador no encontrado.');
		case '22023':
		case '23514':
			return new SaleServiceError(
				'validation',
				'Revisar los datos: comprador, forma de pago y fechas de venta y primer vencimiento.'
			);
		case '55000':
		case '23505':
		case '23001':
			return new SaleServiceError(
				'conflict',
				'El bono o la venta ya no está disponible para esta acción. Actualizar la página.'
			);
		default:
			return new SaleServiceError('internal', GENERIC_ERROR_MESSAGE, { cause: error });
	}
}
async function rpc(client: SupabaseClient, name: string, args: Record<string, unknown>) {
	let result;
	try {
		result = await client.rpc(name, args);
	} catch (cause) {
		throw new SaleServiceError('internal', GENERIC_ERROR_MESSAGE, { cause });
	}
	if (result.error) throw portalSaleError(result.error);
	return result.data;
}
export async function duplicateBuyerWarning(
	client: SupabaseClient,
	input: { phone: string; document: string },
	ctx: SaleRequestContext
): Promise<boolean> {
	authorize(ctx, 'sale.create_own');
	return (
		(await rpc(client, 'portal_buyer_duplicate_warning', {
			p_phone: input.phone,
			p_document: input.document || null
		})) === true
	);
}
export async function submitPortalSale(
	client: SupabaseClient,
	input: PortalSaleInput,
	ctx: SaleRequestContext
): Promise<string> {
	authorize(ctx, 'sale.create_own');
	const parsed = portalSaleSchema.safeParse(input);
	if (!parsed.success) throw new SaleServiceError('validation', 'Revisar los datos de la venta.');
	const v = parsed.data;
	const id = await rpc(client, 'portal_sale_submit', {
		p_campaign_id: v.campaignId,
		p_bond_id: v.bondId,
		p_buyer_id: v.buyerId,
		p_payment_mode: v.paymentMode,
		p_first_due_date: v.firstDueDate ?? null,
		p_sale_date: v.saleDate ?? null,
		p_request_id: ctx.requestId,
		// SAN-200: first and last name stay separate, like a buyer created by the office.
		p_new_buyer: v.newBuyer && {
			first_name: v.newBuyer.firstName,
			last_name: v.newBuyer.lastName,
			phone: v.newBuyer.phone,
			address: v.newBuyer.address,
			document: v.newBuyer.document
		},
		p_collect_initial: v.collectInitial,
		// The initial collection is cash only; transfers are notified once the sale is approved (SAN-224).
		p_payment_method: 'cash'
	});
	if (typeof id !== 'string' || !z.guid().safeParse(id).success)
		throw new SaleServiceError('internal', GENERIC_ERROR_MESSAGE);
	return id;
}
export async function reviewPortalSale(
	client: SupabaseClient,
	input: { saleId: string; reject: boolean; reason: string },
	ctx: SaleRequestContext
): Promise<void> {
	authorize(ctx, 'sale.create');
	if (
		!z.guid().safeParse(input.saleId).success ||
		(input.reject && (!input.reason.trim() || [...input.reason.trim()].length > 1000))
	)
		throw new SaleServiceError(
			'validation',
			'Ingresar un motivo de rechazo de hasta 1000 caracteres.'
		);
	await rpc(
		client,
		input.reject ? 'sale_reject_collector_submission' : 'sale_confirm_collector_submission',
		{
			p_sale_id: input.saleId,
			p_request_id: ctx.requestId,
			...(input.reject ? { p_reason: input.reason.trim() } : {})
		}
	);
}

/** SAN-179: expires the campaign's pending sales past their deadline. Returns how many expired. */
export async function expireOverduePortalSales(
	client: SupabaseClient,
	input: { campaignId: string },
	ctx: SaleRequestContext
): Promise<number> {
	authorize(ctx, 'sale.create');
	if (!z.guid().safeParse(input.campaignId).success)
		throw new SaleServiceError('not_found', 'Campaña no encontrada.');
	const count = await rpc(client, 'sale_expire_overdue', {
		p_campaign_id: input.campaignId,
		p_request_id: ctx.requestId
	});
	return Number(count ?? 0);
}
export const pendingSaleExpirySchema = z
	.object({
		expiryDays: z.coerce.number().int().min(1).max(365),
		warningDays: z.coerce.number().int().min(0).max(364)
	})
	.refine((v) => v.warningDays < v.expiryDays, { path: ['warningDays'] });
/** SAN-179: how many days a pending sale lasts and how many days before the office is warned. */
export async function updatePendingSaleExpiry(
	client: SupabaseClient,
	input: { campaignId: string; expiryDays: number; warningDays: number },
	ctx: SaleRequestContext
): Promise<boolean> {
	authorize(ctx, 'campaign.update');
	const parsed = pendingSaleExpirySchema.safeParse(input);
	if (!z.guid().safeParse(input.campaignId).success || !parsed.success)
		throw new SaleServiceError(
			'validation',
			'Los días para vencer van de 1 a 365, y el aviso tiene que ser antes del vencimiento.'
		);
	return (
		(await rpc(client, 'campaign_update_pending_sale_expiry', {
			p_id: input.campaignId,
			p_expiry_days: parsed.data.expiryDays,
			p_warning_days: parsed.data.warningDays,
			p_request_id: ctx.requestId
		})) === true
	);
}
