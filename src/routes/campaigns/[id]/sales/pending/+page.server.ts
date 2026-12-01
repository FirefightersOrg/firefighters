import { error, fail } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { requirePermissionIn } from '$lib/server/auth/permissions';
import { requireUuid, pageParam } from '$lib/server/portal/route';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { pendingSales } from '$lib/server/repositories/portal-sales';
import { reviewPortalSale } from '$lib/server/services/portal-sales';
import { SaleServiceError } from '$lib/server/services/sales';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

export const load: PageServerLoad = async ({ locals, params, url }) => {
	requireCampaignViewer(locals, url);
	requirePermissionIn(locals.permissions, 'sale.create');
	const id = requireUuid(params.id, 'Campaña no encontrada.');
	const campaign = await getCampaignById(locals.supabase, id);
	if (campaign.error) error(500, { message: GENERIC_ERROR_MESSAGE });
	if (!campaign.data) error(404, { message: 'Campaña no encontrada.' });
	const page = pageParam(url);
	const sales = await pendingSales(locals.supabase, id, page);
	if (sales.error) error(500, { message: GENERIC_ERROR_MESSAGE });
	return { campaign: campaign.data, sales: sales.data!.items, total: sales.data!.total, page };
};
const review =
	(reject: boolean): Actions[string] =>
	async ({ locals, params, url, request }) => {
		requireCampaignViewer(locals, url);
		requirePermissionIn(locals.permissions, 'sale.create');
		const campaignId = requireUuid(params.id, 'Campaña no encontrada.');
		const f = await request.formData();
		const saleId = String(f.get('saleId') ?? '');
		if (!/^[0-9a-f-]{36}$/i.test(saleId)) return fail(400, { message: 'Venta no encontrada.' });
		// A form id must belong to this campaign before invoking a write RPC.
		const sale = await locals.supabase
			.from('sales')
			.select('id')
			.eq('id', saleId)
			.eq('campaign_id', campaignId)
			.maybeSingle();
		if (sale.error) return fail(500, { message: GENERIC_ERROR_MESSAGE });
		if (!sale.data) return fail(404, { message: 'Venta no encontrada.' });
		try {
			await reviewPortalSale(
				locals.supabase,
				{ saleId, reject, reason: String(f.get('reason') ?? '') },
				{ permissions: locals.permissions, requestId: locals.requestId ?? crypto.randomUUID() }
			);
		} catch (cause) {
			const e = cause instanceof SaleServiceError ? cause : null;
			return fail(e?.status ?? 500, { message: e?.message ?? GENERIC_ERROR_MESSAGE });
		}
		return {
			success: true,
			message: reject ? 'Venta rechazada. El bono vuelve a estar disponible.' : 'Venta confirmada.'
		};
	};
export const actions: Actions = { confirm: review(false), reject: review(true) };
