import { error } from '@sveltejs/kit';
import { z } from 'zod';
import type { PageServerLoad } from './$types';
import { MOVEMENT_REPORT_VIEWS, reportPage, reportView } from '$lib/report-views';
import {
	buildAgingMatrix,
	totalCashInCustody,
	totalConfirmedUnsettled,
	totalSettlementDelay
} from '$lib/domain/received-money-reports';
import { hasPermissionIn, requirePermissionIn } from '$lib/server/auth/permissions';
import { requireCampaignViewer } from '$lib/server/campaigns/route-helpers';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	getCashInCustody,
	getConfirmedUnsettled,
	getInboxAging,
	getMovementReconciliation,
	getSettlementDelay
} from '$lib/server/repositories/received-money-reports';
import { CAMPAIGN_MESSAGES } from '$lib/server/services/campaigns';

/**
 * /campaigns/[id]/reports/movimientos: reports of received money (SAN-216). Only people with BOTH
 * `movement.view` and `report.view_financial` (plus `campaign.view`): 403 otherwise. The SQL functions check the
 * three again. No report carries payer data.
 */
export const load: PageServerLoad = async ({ locals, params, url }) => {
	requireCampaignViewer(locals, url);
	requirePermissionIn(locals.permissions, 'report.view_financial');
	requirePermissionIn(locals.permissions, 'movement.view');
	if (!z.guid().safeParse(params.id).success) error(404, { message: CAMPAIGN_MESSAGES.notFound });

	const campaign = await getCampaignById(locals.supabase, params.id);
	if (campaign.error) {
		console.error('[reports] campaign load failed', {
			requestId: locals.requestId,
			error: campaign.error
		});
		error(500, { message: 'No se pudieron cargar los reportes. Volver a intentar.' });
	}
	if (!campaign.data) error(404, { message: CAMPAIGN_MESSAGES.notFound });

	const [aging, cash, delay, unsettled, reconciliation] = await Promise.all([
		getInboxAging(locals.supabase, params.id),
		getCashInCustody(locals.supabase, params.id),
		getSettlementDelay(locals.supabase, params.id),
		getConfirmedUnsettled(locals.supabase, params.id),
		getMovementReconciliation(locals.supabase, params.id)
	]);
	const failed = [aging, cash, delay, unsettled, reconciliation].find((r) => r.error);
	if (failed?.error) {
		const code = (failed.error as { code?: string }).code;
		if (code === 'P0002') error(404, { message: CAMPAIGN_MESSAGES.notFound });
		console.error('[reports] movement report load failed', {
			requestId: locals.requestId,
			campaignId: params.id,
			error: failed.error
		});
		error(500, { message: 'No se pudieron cargar los reportes. Volver a intentar.' });
	}

	return {
		// The export needs report.export on top of the two view permissions this page already requires.
		canExport: hasPermissionIn(locals.permissions, 'report.export'),
		view: reportView(url.searchParams, MOVEMENT_REPORT_VIEWS),
		page: reportPage(url.searchParams.get('page')),
		campaign: campaign.data,
		aging: buildAgingMatrix(aging.data!),
		cash: { rows: cash.data!, totals: totalCashInCustody(cash.data!) },
		delay: { rows: delay.data!, totals: totalSettlementDelay(delay.data!) },
		unsettled: { rows: unsettled.data!, totals: totalConfirmedUnsettled(unsettled.data!) },
		reconciliation: reconciliation.data!
	};
};
