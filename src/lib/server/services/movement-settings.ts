/** Thresholds and windows of the received-money flow (SAN-217): thin wrapper over the SQL functions. */
import type { SupabaseClient } from '@supabase/supabase-js';
import type { MovementSettings, MovementSettingsInput } from '$lib/schemas/movement-settings';

export const MOVEMENT_SETTINGS_MESSAGES = {
	permission: 'No tenés permiso para cambiar estos valores.',
	invalid: 'Algún valor está fuera del rango permitido.',
	internal: 'No se pudo completar la operación. Volver a intentar.'
} as const;

export class MovementSettingsError extends Error {
	constructor(
		readonly status: 400 | 403 | 500,
		message: string
	) {
		super(message);
		this.name = 'MovementSettingsError';
	}
}

interface RawSettings {
	claim_expiry_days: number;
	cash_max_days_without_settlement: number;
	match_window_hours: number;
	amount_tolerance: number | string;
	updated_at?: string | null;
}

function toSettings(raw: unknown): MovementSettings {
	const r = raw as RawSettings | null;
	if (!r || typeof r.claim_expiry_days !== 'number') {
		throw new MovementSettingsError(500, MOVEMENT_SETTINGS_MESSAGES.internal);
	}
	return {
		claimExpiryDays: r.claim_expiry_days,
		cashMaxDaysWithoutSettlement: r.cash_max_days_without_settlement,
		matchWindowHours: r.match_window_hours,
		amountTolerance: Number(r.amount_tolerance).toFixed(2),
		updatedAt: r.updated_at ?? null
	};
}

function mapError(
	error: { code?: string; message?: string },
	fn: string,
	requestId?: string | null
): MovementSettingsError {
	if (error.code === '42501') {
		return new MovementSettingsError(403, MOVEMENT_SETTINGS_MESSAGES.permission);
	}
	if (error.code === '22023' || error.code === '23514') {
		return new MovementSettingsError(400, MOVEMENT_SETTINGS_MESSAGES.invalid);
	}
	console.error(`[movement-settings] ${fn} RPC failed`, { requestId, error });
	return new MovementSettingsError(500, MOVEMENT_SETTINGS_MESSAGES.internal);
}

export async function getMovementSettings(
	supabase: SupabaseClient,
	ctx: { requestId?: string | null } = {}
): Promise<MovementSettings> {
	const { data, error } = await supabase.rpc('movement_settings_get');
	if (error) throw mapError(error, 'movement_settings_get', ctx.requestId);
	return toSettings(data);
}

export async function updateMovementSettings(
	supabase: SupabaseClient,
	input: MovementSettingsInput,
	ctx: { requestId?: string | null } = {}
): Promise<MovementSettings> {
	const { data, error } = await supabase.rpc('movement_settings_update', {
		p_claim_expiry_days: input.claimExpiryDays,
		p_cash_max_days_without_settlement: input.cashMaxDaysWithoutSettlement,
		p_match_window_hours: input.matchWindowHours,
		p_amount_tolerance: input.amountTolerance,
		p_reason: input.reason,
		p_request_id: ctx.requestId ?? null
	});
	if (error) throw mapError(error, 'movement_settings_update', ctx.requestId);
	return toSettings(data);
}
