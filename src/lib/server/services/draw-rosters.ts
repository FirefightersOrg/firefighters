import type { SupabaseClient } from '@supabase/supabase-js';
import { z } from 'zod';
import { hasPermissionIn } from '$lib/server/auth/permissions';

export interface DrawRosterRequestContext {
	requestId: string | null;
	permissions: readonly string[] | null;
}
export class DrawRosterServiceError extends Error {
	constructor(
		readonly kind: 'permission' | 'validation' | 'not_found' | 'conflict' | 'internal',
		message: string,
		options?: ErrorOptions
	) {
		super(message, options);
		this.name = 'DrawRosterServiceError';
	}
	get status() {
		return { permission: 403, validation: 400, not_found: 404, conflict: 409, internal: 500 }[
			this.kind
		];
	}
}
export function mapDrawRosterRpcError(error: { code?: string; message?: string }) {
	switch (error.code) {
		case '42501':
			return new DrawRosterServiceError('permission', 'Hace falta el permiso de padrones.');
		case '55000':
			return new DrawRosterServiceError(
				'conflict',
				error.message || 'El estado del sorteo no permite esta acción.'
			);
		case '22023':
		case '23514':
			// SAN-178: the database message is English; this one reaches the person freezing the roster.
			if (error.message?.includes('reason is required to freeze'))
				return new DrawRosterServiceError(
					'validation',
					'Para congelar el padrón desde el día del sorteo o con cobros informados tarde sin resolver hace falta escribir un motivo.'
				);
			return new DrawRosterServiceError(
				'validation',
				error.message || 'Datos del padrón inválidos.'
			);
		case 'P0002':
			return new DrawRosterServiceError('not_found', 'Sorteo no encontrado.');
		default:
			return new DrawRosterServiceError('internal', 'No se pudo modificar el padrón.', {
				cause: error
			});
	}
}
export const drawRosterSchema = z.object({
	drawId: z.guid(),
	/** SAN-178: required by the database from the draw day or with late reported cash unresolved. */
	reason: z
		.string()
		.trim()
		.refine((s) => [...s].length <= 1000)
		.optional()
});
async function changeRoster(
	client: SupabaseClient,
	input: z.input<typeof drawRosterSchema>,
	ctx: DrawRosterRequestContext,
	action: 'generate' | 'freeze'
) {
	if (ctx?.permissions == null)
		throw new DrawRosterServiceError('internal', 'No se pudieron cargar los permisos de sorteos.');
	if (!hasPermissionIn(ctx.permissions, `draw.${action}_roster`))
		throw new DrawRosterServiceError('permission', 'Hace falta el permiso de padrones.');
	const parsed = drawRosterSchema.safeParse(input);
	if (!parsed.success)
		throw new DrawRosterServiceError('validation', 'Datos del padrón inválidos.', {
			cause: parsed.error
		});
	try {
		const { data, error } = await client.rpc(`draw_${action}_roster`, {
			p_draw_id: parsed.data.drawId,
			p_request_id: ctx.requestId,
			...(action === 'freeze' ? { p_reason: parsed.data.reason || null } : {})
		});
		if (error) throw mapDrawRosterRpcError(error);
		return data as string;
	} catch (cause) {
		if (cause instanceof DrawRosterServiceError) throw cause;
		throw new DrawRosterServiceError('internal', 'No se pudo modificar el padrón.', { cause });
	}
}
export function generateDrawRoster(
	client: SupabaseClient,
	input: z.input<typeof drawRosterSchema>,
	ctx: DrawRosterRequestContext
) {
	return changeRoster(client, input, ctx, 'generate');
}
export function freezeDrawRoster(
	client: SupabaseClient,
	input: z.input<typeof drawRosterSchema>,
	ctx: DrawRosterRequestContext
) {
	return changeRoster(client, input, ctx, 'freeze').then(() => undefined);
}
