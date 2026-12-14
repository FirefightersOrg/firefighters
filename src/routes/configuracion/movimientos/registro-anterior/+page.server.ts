/**
 * /configuracion/movimientos/registro-anterior (SAN-218, S1-17): the move of the payments made before the
 * received-money register (design 8.7). Shows the reconciliation per open campaign, completes the register
 * (idempotent backfill) and closes or reopens the legacy «Registrar pago» of a settlement. `movement.settings`
 * only; the SQL functions check it again and audit every write.
 */
import { error, fail } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import { requireActiveUser } from '$lib/server/auth/guards';
import { hasPermissionIn, requirePermissionIn } from '$lib/server/auth/permissions';
import {
	LEGACY_MESSAGES,
	LegacyPaymentsError,
	readLegacyState,
	runLegacyBackfill,
	setLegacyPayments
} from '$lib/server/services/legacy-payments';

const KEY = /^[0-9a-f-]{36}$/i;

export const load: PageServerLoad = async ({ locals, url }) => {
	requireActiveUser(locals, url.pathname + url.search);
	requirePermissionIn(locals.permissions, 'movement.settings');
	try {
		return {
			state: await readLegacyState(locals.supabase, { requestId: locals.requestId }),
			// One key per rendered form: a retried submit is answered from the audit, not applied twice.
			requestKey: crypto.randomUUID()
		};
	} catch (err) {
		if (err instanceof LegacyPaymentsError) error(err.status, err.message);
		throw err;
	}
};

async function act(
	event: Parameters<Actions[string]>[0],
	name: 'backfill' | 'cutover' | 'restore',
	run: (form: FormData, requestId: string) => Promise<string>
) {
	const { locals, request, url } = event;
	requireActiveUser(locals, url.pathname);
	if (!hasPermissionIn(locals.permissions, 'movement.settings'))
		return fail(403, { action: name, success: false, message: LEGACY_MESSAGES.permission });
	const form = await request.formData();
	const key = String(form.get('requestKey') ?? '');
	const requestId = KEY.test(key) ? `${name}:${key}` : (locals.requestId ?? crypto.randomUUID());
	try {
		return { action: name, success: true, message: await run(form, requestId) };
	} catch (err) {
		if (!(err instanceof LegacyPaymentsError)) throw err;
		return fail(err.status, { action: name, success: false, message: err.message });
	}
}

export const actions: Actions = {
	backfill: (event) =>
		act(event, 'backfill', async (_form, requestId) => {
			const n = await runLegacyBackfill(event.locals.supabase, { requestId });
			return n === 0
				? 'No había pagos sin movimiento.'
				: n === 1
					? 'Se creó 1 movimiento.'
					: `Se crearon ${n} movimientos.`;
		}),
	cutover: (event) =>
		act(event, 'cutover', async (form, requestId) => {
			if (form.get('confirm') !== 'yes')
				throw new LegacyPaymentsError(400, 'Confirmar que se cierra el camino anterior.');
			await setLegacyPayments(
				event.locals.supabase,
				{ enabled: false, reason: String(form.get('reason') ?? '') },
				{ requestId }
			);
			return 'Camino anterior cerrado. Los pagos nuevos entran solo como movimientos.';
		}),
	restore: (event) =>
		act(event, 'restore', async (form, requestId) => {
			await setLegacyPayments(
				event.locals.supabase,
				{ enabled: true, reason: String(form.get('reason') ?? '') },
				{ requestId }
			);
			return 'Camino anterior habilitado de nuevo. «Registrar pago» vuelve a funcionar en las rendiciones.';
		})
};
