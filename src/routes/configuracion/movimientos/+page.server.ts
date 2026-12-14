/**
 * /configuracion/movimientos (SAN-217): thresholds and windows of the received-money flow. Readable by
 * `movement.view` or `movement.settings`; the single audited action needs `movement.settings` (the SQL
 * function checks again).
 */
import { error, fail } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import { requireActiveUser } from '$lib/server/auth/guards';
import {
	hasPermissionIn,
	permissionsUnavailable,
	requirePermissionIn
} from '$lib/server/auth/permissions';
import { MOVEMENT_SETTINGS_FIELDS, movementSettingsSchema } from '$lib/schemas/movement-settings';
import {
	getMovementSettings,
	MOVEMENT_SETTINGS_MESSAGES,
	MovementSettingsError,
	updateMovementSettings
} from '$lib/server/services/movement-settings';

type Values = Record<(typeof MOVEMENT_SETTINGS_FIELDS)[number], string>;

const failure = (
	status: number,
	message: string,
	values: Values,
	errors: Record<string, string[]> = {}
) => fail(status, { success: false, message, errors, values });

export const load: PageServerLoad = async ({ locals, url }) => {
	requireActiveUser(locals, url.pathname + url.search);
	if (!hasPermissionIn(locals.permissions, 'movement.settings')) {
		requirePermissionIn(locals.permissions, 'movement.view');
	}
	try {
		return {
			settings: await getMovementSettings(locals.supabase, { requestId: locals.requestId }),
			canEdit: hasPermissionIn(locals.permissions, 'movement.settings')
		};
	} catch (err) {
		if (err instanceof MovementSettingsError) error(err.status, err.message);
		throw err;
	}
};

export const actions: Actions = {
	default: async ({ request, locals, url }) => {
		requireActiveUser(locals, url.pathname);
		const formData = await request.formData();
		const values = {} as Values;
		for (const field of MOVEMENT_SETTINGS_FIELDS) {
			const value = formData.get(field);
			values[field] = typeof value === 'string' ? value : '';
		}

		if (permissionsUnavailable(locals.permissions)) {
			return failure(500, MOVEMENT_SETTINGS_MESSAGES.internal, values);
		}
		if (!hasPermissionIn(locals.permissions, 'movement.settings')) {
			return failure(403, MOVEMENT_SETTINGS_MESSAGES.permission, values);
		}
		// The tolerance has no consumer yet: it is never taken from the form, the stored value is kept.
		try {
			const current = await getMovementSettings(locals.supabase, { requestId: locals.requestId });
			values.amountTolerance = current.amountTolerance;
		} catch (err) {
			if (!(err instanceof MovementSettingsError)) throw err;
			return failure(err.status, err.message, values);
		}
		const parsed = movementSettingsSchema.safeParse(values);
		if (!parsed.success) {
			const errors: Record<string, string[]> = {};
			for (const issue of parsed.error.issues) {
				(errors[String(issue.path[0] ?? '')] ??= []).push(issue.message);
			}
			return failure(400, 'Revisar los campos marcados.', values, errors);
		}
		try {
			await updateMovementSettings(locals.supabase, parsed.data, { requestId: locals.requestId });
		} catch (err) {
			if (!(err instanceof MovementSettingsError)) throw err;
			return failure(err.status, err.message, values);
		}
		return {
			success: true,
			message: 'Configuración guardada.',
			errors: {} as Record<string, string[]>
		};
	}
};
