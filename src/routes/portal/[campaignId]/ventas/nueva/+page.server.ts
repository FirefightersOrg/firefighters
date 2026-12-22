import { error, fail, redirect } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import { requireUuid, loadFailed, pageParam } from '$lib/server/portal/route';
import { requireOwnCollector } from '$lib/server/auth/own-collector';

/** Submitting a sale is a write: it needs sale.create_own, not just the read scope. */
const requireSaleSubmitter = (locals: App.Locals, url: URL) =>
	requireOwnCollector(locals, url.pathname + url.search, 'sale.create_own');
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { getMyBond } from '$lib/server/portal/my-bonds';
import { saleBuyerChoices } from '$lib/server/repositories/portal-sales';
import {
	duplicateBuyerWarning,
	submitPortalSale,
	portalSaleSchema
} from '$lib/server/services/portal-sales';
import { SaleServiceError } from '$lib/server/services/sales';
import { buenosAiresToday } from '$lib/portal/labels';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

export const load: PageServerLoad = async ({ locals, params, url }) => {
	const collector = await requireSaleSubmitter(locals, url);
	if (!collector || collector.status !== 'active')
		error(403, { message: 'La cuenta de cobrador no está activa.' });
	const campaignId = requireUuid(params.campaignId, 'Campaña no encontrada.');
	const campaign = await getCampaignById(locals.supabase, campaignId);
	if (campaign.error) loadFailed(locals, 'la campaña', campaign.error);
	if (!campaign.data) error(404, { message: 'Campaña no encontrada.' });
	if (campaign.data.status !== 'active') error(409, { message: 'La campaña debe estar activa.' });
	const bondId = requireUuid(url.searchParams.get('bono') ?? '', 'Bono no encontrado.');
	const bond = await getMyBond(locals.supabase, collector.id, campaign.data, bondId);
	if (bond.error) loadFailed(locals, 'el bono', bond.error);
	if (!bond.data) error(404, { message: 'Bono no encontrado.' });
	if (bond.data.bond.commercialStatus !== 'delivered_to_collector' || bond.data.bond.pendingSaleId)
		error(409, { message: 'El bono ya está vendido o reservado.' });
	const search = (url.searchParams.get('comprador') ?? '').trim();
	const page = pageParam(url);
	const buyers = await saleBuyerChoices(locals.supabase, search, page);
	if (buyers.error) loadFailed(locals, 'los compradores', buyers.error);
	return {
		campaign: campaign.data,
		bond: bond.data.bond,
		buyers: buyers.data ?? [],
		search,
		page,
		today: buenosAiresToday(),
		requestKey: crypto.randomUUID()
	};
};
const field = (f: FormData, k: string) => String(f.get(k) ?? '').trim();
/** SAN-185: says only that a match exists, never whose buyer, which collector or which field. */
const DUPLICATE_BUYER_MESSAGE = 'Ya existe un comprador con este dato.';
export const actions: Actions = {
	registrar: async ({ locals, params, url, request }) => {
		const collector = await requireSaleSubmitter(locals, url);
		if (!collector || collector.status !== 'active')
			error(403, { message: 'La cuenta de cobrador no está activa.' });
		const campaignId = requireUuid(params.campaignId, 'Campaña no encontrada.');
		const f = await request.formData();
		const values = Object.fromEntries(
			[
				'buyerId',
				'buyerMode',
				'firstName',
				'lastName',
				'phone',
				'address',
				'document',
				'paymentMode',
				'saleDate',
				'firstDueDate',
				'requestKey'
			].map((k) => [k, field(f, k)])
		);
		const input = {
			campaignId,
			bondId: field(f, 'bondId'),
			buyerId: values.buyerMode === 'new' ? null : values.buyerId,
			newBuyer:
				values.buyerMode === 'new'
					? {
							firstName: values.firstName,
							lastName: values.lastName,
							phone: values.phone,
							address: values.address,
							document: values.document
						}
					: null,
			paymentMode: values.paymentMode,
			saleDate: values.saleDate || null,
			firstDueDate: values.firstDueDate || null,
			collectInitial: f.get('collectInitial') === 'on'
		};
		const state = { values, collectInitial: input.collectInitial };
		const parsed = portalSaleSchema.safeParse(input);
		if (!parsed.success)
			return fail(400, {
				...state,
				message:
					'Revisar los campos de la venta. El nombre, el apellido y el teléfono son obligatorios para un comprador nuevo.',
				duplicate: false
			});
		const campaign = await getCampaignById(locals.supabase, campaignId);
		if (campaign.error)
			return fail(500, { ...state, message: GENERIC_ERROR_MESSAGE, duplicate: false });
		if (!campaign.data)
			return fail(404, { ...state, message: 'Campaña no encontrada.', duplicate: false });
		const scopedBond = await getMyBond(
			locals.supabase,
			collector.id,
			campaign.data,
			parsed.data.bondId
		);
		if (scopedBond.error)
			return fail(500, { ...state, message: GENERIC_ERROR_MESSAGE, duplicate: false });
		if (!scopedBond.data)
			return fail(404, { ...state, message: 'Bono no encontrado.', duplicate: false });
		const requestKey = /^[0-9a-f-]{36}$/i.test(values.requestKey)
			? values.requestKey
			: (locals.requestId ?? crypto.randomUUID());
		const ctx = { permissions: locals.permissions, requestId: requestKey };
		let saleId: string;
		try {
			if (
				parsed.data.newBuyer &&
				f.get('continueDuplicate') !== '1' &&
				(await duplicateBuyerWarning(locals.supabase, parsed.data.newBuyer, ctx))
			)
				return fail(400, {
					...state,
					message: DUPLICATE_BUYER_MESSAGE,
					duplicate: true
				});
			saleId = await submitPortalSale(locals.supabase, parsed.data, ctx);
		} catch (cause) {
			const e = cause instanceof SaleServiceError ? cause : null;
			return fail(e?.status ?? 500, {
				...state,
				message: e?.message ?? GENERIC_ERROR_MESSAGE,
				duplicate: false
			});
		}
		redirect(303, `/portal/${campaignId}/ventas/${saleId}`);
	}
};
