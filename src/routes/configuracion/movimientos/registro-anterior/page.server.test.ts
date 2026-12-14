import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/services/legacy-payments', async (original) => {
	const real = await original<typeof import('$lib/server/services/legacy-payments')>();
	return {
		...real,
		readLegacyState: vi.fn(),
		runLegacyBackfill: vi.fn(),
		setLegacyPayments: vi.fn()
	};
});
import { actions, load } from './+page.server';
import { makeLocals, postRequest } from '../../../campaigns/test-helpers';
import {
	LegacyPaymentsError,
	readLegacyState,
	runLegacyBackfill,
	setLegacyPayments
} from '$lib/server/services/legacy-payments';

const URL_PAGE = 'http://localhost:5173/configuracion/movimientos/registro-anterior';
const KEY = '11111111-1111-4111-8111-111111111111';
const state = { enabled: true, cutoverAt: null, campaigns: [], ready: true };
const loadEvent = (permissions: string[]) =>
	({ locals: makeLocals({ permissions }), url: new URL(URL_PAGE) }) as never;
const actionEvent = (permissions: string[], fields: Record<string, string>) =>
	({
		locals: makeLocals({ permissions }),
		url: new URL(URL_PAGE),
		request: postRequest(URL_PAGE, fields)
	}) as never;

describe('/configuracion/movimientos/registro-anterior (SAN-218)', () => {
	beforeEach(() => {
		vi.clearAllMocks();
		vi.mocked(readLegacyState).mockResolvedValue(state);
	});
	it('only movement.settings opens it', async () => {
		await expect(load(loadEvent(['movement.view']))).rejects.toMatchObject({ status: 403 });
		expect(readLegacyState).not.toHaveBeenCalled();
		const data = (await load(loadEvent(['movement.settings']))) as {
			state: unknown;
			requestKey: string;
		};
		expect(data.state).toEqual(state);
		expect(data.requestKey).toMatch(/^[0-9a-f-]{36}$/);
	});
	it('every action is refused without movement.settings, before any RPC', async () => {
		for (const name of ['backfill', 'cutover', 'restore'] as const)
			expect(
				await actions[name](actionEvent(['movement.view'], { reason: 'x', confirm: 'yes' }))
			).toMatchObject({
				status: 403
			});
		expect(runLegacyBackfill).not.toHaveBeenCalled();
		expect(setLegacyPayments).not.toHaveBeenCalled();
	});
	it('backfills with a request id derived from the form key, and says how many', async () => {
		vi.mocked(runLegacyBackfill).mockResolvedValue(3);
		expect(
			await actions.backfill(actionEvent(['movement.settings'], { requestKey: KEY }))
		).toMatchObject({
			success: true,
			message: 'Se crearon 3 movimientos.'
		});
		expect(runLegacyBackfill).toHaveBeenCalledWith(expect.anything(), {
			requestId: `backfill:${KEY}`
		});
	});
	it('cuts over only with the confirmation, and maps a blocked reconciliation', async () => {
		expect(
			await actions.cutover(actionEvent(['movement.settings'], { reason: 'Listo' }))
		).toMatchObject({
			status: 400
		});
		expect(setLegacyPayments).not.toHaveBeenCalled();
		vi.mocked(setLegacyPayments).mockResolvedValue(false);
		expect(
			await actions.cutover(
				actionEvent(['movement.settings'], { reason: 'Listo', confirm: 'yes', requestKey: KEY })
			)
		).toMatchObject({ success: true });
		expect(setLegacyPayments).toHaveBeenCalledWith(
			expect.anything(),
			{ enabled: false, reason: 'Listo' },
			{ requestId: `cutover:${KEY}` }
		);
		vi.mocked(setLegacyPayments).mockRejectedValue(
			new LegacyPaymentsError(409, 'Hay campañas que no cuadran')
		);
		expect(
			await actions.cutover(actionEvent(['movement.settings'], { reason: 'Listo', confirm: 'yes' }))
		).toMatchObject({ status: 409, data: { message: 'Hay campañas que no cuadran' } });
	});
	it('restores the legacy path with a reason', async () => {
		vi.mocked(setLegacyPayments).mockResolvedValue(true);
		expect(
			await actions.restore(actionEvent(['movement.settings'], { reason: 'Volver' }))
		).toMatchObject({
			success: true
		});
		expect(setLegacyPayments).toHaveBeenCalledWith(
			expect.anything(),
			{ enabled: true, reason: 'Volver' },
			expect.anything()
		);
	});
});
