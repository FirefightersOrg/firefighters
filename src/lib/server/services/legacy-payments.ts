/**
 * SAN-218 (S1-17): the move of legacy payments to the received-money register. Reconciliation per open campaign,
 * the idempotent backfill, and the switch that closes the legacy settlement path (design 8.7). The SQL functions
 * check `movement.settings` again and audit every write.
 */
import type { SupabaseClient } from '@supabase/supabase-js';
import type { LegacyCampaignRow } from '$lib/domain/legacy-payments';

export type { LegacyCampaignRow };

export const LEGACY_REASON_MAX = 1000;
export const LEGACY_MESSAGES = {
	permission: 'Sin permiso para esta acción.',
	reason: `Escribir un motivo de hasta ${LEGACY_REASON_MAX} caracteres.`,
	blocked:
		'Hay campañas que no cuadran: el camino anterior todavía no se puede cerrar. Resolver lo marcado y volver a intentar.',
	already: 'Ya estaba en ese estado. Volver a cargar la página.',
	internal: 'No se pudo completar la operación. Volver a intentar.'
} as const;

export class LegacyPaymentsError extends Error {
	constructor(
		readonly status: 400 | 403 | 409 | 500,
		message: string
	) {
		super(message);
		this.name = 'LegacyPaymentsError';
	}
}

export interface LegacyState {
	enabled: boolean;
	cutoverAt: string | null;
	campaigns: LegacyCampaignRow[];
	/** Every campaign reconciles: the cutover is allowed. */
	ready: boolean;
}

function mapError(
	error: { code?: string; message?: string },
	fn: string,
	requestId?: string | null
) {
	if (error.code === '42501') return new LegacyPaymentsError(403, LEGACY_MESSAGES.permission);
	if (error.code === '22023') return new LegacyPaymentsError(400, LEGACY_MESSAGES.reason);
	if (error.code === '55000' && /do not reconcile/.test(error.message ?? ''))
		return new LegacyPaymentsError(409, LEGACY_MESSAGES.blocked);
	if (error.code === '55000' && /already/.test(error.message ?? ''))
		return new LegacyPaymentsError(409, LEGACY_MESSAGES.already);
	console.error(`[legacy-payments] ${fn} failed`, { requestId, error });
	return new LegacyPaymentsError(500, LEGACY_MESSAGES.internal);
}

type RawRow = {
	campaign_id: string;
	campaign_name: string;
	confirmed_payments: number | string;
	confirmed_amount: number | string;
	applied_amount: number | string;
	without_movement: number | string;
	mismatched: number | string;
	pending_in_settlement: number | string;
	collector_drafts: number | string;
	ok: boolean;
};

export async function readLegacyState(
	supabase: SupabaseClient,
	ctx: { requestId?: string | null } = {}
): Promise<LegacyState> {
	const [rows, settings] = await Promise.all([
		supabase.rpc('movement_legacy_reconcile'),
		supabase
			.from('movement_settings')
			.select('legacy_payments_enabled,legacy_cutover_at')
			.maybeSingle()
	]);
	if (rows.error) throw mapError(rows.error, 'movement_legacy_reconcile', ctx.requestId);
	if (settings.error || !settings.data)
		throw mapError(settings.error ?? {}, 'movement_settings', ctx.requestId);
	const campaigns = ((rows.data ?? []) as RawRow[]).map((r) => ({
		campaignId: r.campaign_id,
		campaignName: r.campaign_name,
		confirmedPayments: Number(r.confirmed_payments),
		confirmedAmount: Number(r.confirmed_amount),
		appliedAmount: Number(r.applied_amount),
		withoutMovement: Number(r.without_movement),
		mismatched: Number(r.mismatched),
		pendingInSettlement: Number(r.pending_in_settlement),
		collectorDrafts: Number(r.collector_drafts),
		ok: r.ok === true
	}));
	const s = settings.data as { legacy_payments_enabled: boolean; legacy_cutover_at: string | null };
	return {
		enabled: s.legacy_payments_enabled,
		cutoverAt: s.legacy_cutover_at,
		campaigns,
		ready: campaigns.every((c) => c.ok)
	};
}

/** Creates the movement of every confirmed payment that has none. Returns how many it created. */
export async function runLegacyBackfill(
	supabase: SupabaseClient,
	ctx: { requestId: string }
): Promise<number> {
	const { data, error } = await supabase.rpc('movement_backfill_legacy', {
		p_request_id: ctx.requestId
	});
	if (error) throw mapError(error, 'movement_backfill_legacy', ctx.requestId);
	return Number(data ?? 0);
}

/** Closes (false) or reopens (true) the legacy settlement path. Closing requires a clean reconciliation. */
export async function setLegacyPayments(
	supabase: SupabaseClient,
	input: { enabled: boolean; reason: string },
	ctx: { requestId: string }
): Promise<boolean> {
	const reason = input.reason.trim();
	if (!reason || [...reason].length > LEGACY_REASON_MAX)
		throw new LegacyPaymentsError(400, LEGACY_MESSAGES.reason);
	const { data, error } = await supabase.rpc('movement_legacy_cutover', {
		p_enabled: input.enabled,
		p_reason: reason,
		p_request_id: ctx.requestId
	});
	if (error) throw mapError(error, 'movement_legacy_cutover', ctx.requestId);
	return (data as { legacy_payments_enabled: boolean }).legacy_payments_enabled;
}
