import { error, json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { canSearchCampaign } from '$lib/domain/campaign-search';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { isUuid } from '$lib/server/deliveries/route-helpers';
import { searchCampaign } from '$lib/server/repositories/campaign-search';

export const GET: RequestHandler = async ({ locals, params, url }) => {
	if (locals.permissions == null) error(500, 'No se pudieron cargar los permisos.');
	requireCampaignViewer(locals, url);
	if (!canSearchCampaign(locals.permissions)) error(403, 'No hay permiso para esta acción.');
	if (!isUuid(params.id)) error(404, 'Campaña no encontrada.');
	const query = (url.searchParams.get('q') ?? '').trim();
	if ([...query].length > 100) error(400, 'La búsqueda admite hasta 100 caracteres.');
	const result = await searchCampaign(locals.supabase, params.id, query);
	// The RPC raises P0002 for a campaign that does not exist (SAN-185): same 404 as a malformed id.
	if (result.error && 'code' in result.error && result.error.code === 'P0002')
		error(404, 'Campaña no encontrada.');
	if (result.error) {
		console.error('[campaign search]', { requestId: locals.requestId, error: result.error });
		error(500, 'No se pudo realizar la búsqueda. Volver a intentar.');
	}
	return json(result.data, { headers: { 'Cache-Control': 'private, no-store' } });
};
