import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/repositories/parties', () => ({ listActiveCollectorOptions: vi.fn() }));
vi.mock('$lib/server/services/movements', async (original) => {
	const real = await original<typeof import('$lib/server/services/movements')>();
	return { ...real, createManualMovement: vi.fn() };
});
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { listActiveCollectorOptions } from '$lib/server/repositories/parties';
import { createManualMovement, MovementServiceError } from '$lib/server/services/movements';
import { actions, load } from './+page.server';

const campaign = 'a0000000-0000-4000-8000-000000000001';
const movement = 'a0000000-0000-4000-8000-000000000002';
const collector = 'a0000000-0000-4000-8000-000000000003';
const setHeaders = vi.fn();
function event(
	permissions: readonly string[] | null = ['campaign.view', 'movement.create'],
	form: Record<string, string> = { amount: '1500', paidDate: '2026-12-01' }
) {
	const body = new FormData();
	for (const [key, value] of Object.entries(form)) body.set(key, value);
	return {
		locals: {
			supabase: {},
			user: { id: 'u' },
			profile: { id: 'p', status: 'active' },
			permissions,
			requestId: 'req-213'
		},
		params: { id: campaign },
		url: new URL(`http://localhost/campaigns/${campaign}/movimientos/nuevo`),
		setHeaders,
		request: new Request('http://localhost', { method: 'POST', body })
	} as never;
}
beforeEach(() => {
	vi.clearAllMocks();
	vi.mocked(getCampaignById).mockResolvedValue({
		data: { id: campaign, name: 'C' },
		error: null
	} as never);
	vi.mocked(listActiveCollectorOptions).mockResolvedValue({
		data: [{ id: collector, displayName: 'Pedro' }],
		error: null
	});
});

describe('manual movement entry route', () => {
	it.each([null, ['campaign.view', 'movement.view']])('needs movement.create: %s', async (p) => {
		await expect(load(event(p))).rejects.toMatchObject({ status: p === null ? 500 : 403 });
		await expect(actions.default!(event(p))).rejects.toMatchObject({
			status: p === null ? 500 : 403
		});
		expect(createManualMovement).not.toHaveBeenCalled();
	});

	it('offers today in Buenos Aires as the default date', async () => {
		expect(await load(event())).toMatchObject({
			today: expect.stringMatching(/^\d{4}-\d{2}-\d{2}$/)
		});
	});

	it('returns field errors and keeps what was typed', async () => {
		const result = await actions.default!(
			event(undefined, { amount: '', paidDate: '', concept: 'Hola' })
		);
		expect(result).toMatchObject({
			status: 400,
			data: {
				values: { concept: 'Hola' },
				errors: { amount: expect.any(Array), paidDate: expect.any(Array) }
			}
		});
		expect(createManualMovement).not.toHaveBeenCalled();
	});

	it.each([
		[true, 'cargado=1'],
		[false, 'existente=1']
	])('redirects to the movement (created %s)', async (created, query) => {
		vi.mocked(createManualMovement).mockResolvedValue({ movementId: movement, created });
		await expect(actions.default!(event())).rejects.toMatchObject({
			status: 303,
			location: `/campaigns/${campaign}/movimientos/${movement}?${query}`
		});
	});

	it('sends the page key as the request id, so a double click finds the same movement', async () => {
		vi.mocked(createManualMovement).mockResolvedValue({ movementId: movement, created: true });
		const key = 'b0000000-0000-4000-8000-000000000009';
		expect(await load(event())).toMatchObject({
			requestKey: expect.stringMatching(/^[0-9a-f-]{36}$/)
		});
		// Not kept in the back/forward cache: going back gets a fresh key (review of #239).
		expect(setHeaders).toHaveBeenCalledWith({ 'cache-control': 'no-store' });
		await expect(
			actions.default!(
				event(undefined, { amount: '1500', paidDate: '2026-12-01', requestKey: key })
			)
		).rejects.toMatchObject({ status: 303 });
		expect(vi.mocked(createManualMovement).mock.calls[0][2]).toMatchObject({ requestId: key });
		// A malformed key is ignored: the request id of the request is used.
		vi.mocked(createManualMovement).mockClear();
		await expect(
			actions.default!(
				event(undefined, { amount: '1500', paidDate: '2026-12-01', requestKey: 'x' })
			)
		).rejects.toMatchObject({ status: 303 });
		expect(vi.mocked(createManualMovement).mock.calls[0][2]).toMatchObject({
			requestId: 'req-213'
		});
	});

	it('limits the concept to the 200 characters the column allows', async () => {
		const result = await actions.default!(
			event(undefined, { amount: '1500', paidDate: '2026-12-01', concept: 'á'.repeat(201) })
		);
		expect(result).toMatchObject({
			status: 400,
			data: { errors: { concept: ['El concepto admite hasta 200 caracteres.'] } }
		});
		expect(createManualMovement).not.toHaveBeenCalled();
	});

	it('shows a service error in the form', async () => {
		vi.mocked(createManualMovement).mockRejectedValue(
			new MovementServiceError('validation', 'La fecha del pago no puede ser futura.')
		);
		expect(await actions.default!(event())).toMatchObject({
			status: 400,
			data: { message: 'La fecha del pago no puede ser futura.' }
		});
	});
});

describe('SAN-254: the collector who reported the transfer', () => {
	it('offers the active collectors', async () => {
		expect(await load(event())).toMatchObject({
			collectors: [{ id: collector, displayName: 'Pedro' }]
		});
	});

	it('passes the chosen collector to the service', async () => {
		vi.mocked(createManualMovement).mockResolvedValue({ movementId: movement, created: true });
		await expect(
			actions.default(
				event(undefined, { amount: '1500', paidDate: '2026-12-01', reportedCollectorId: collector })
			)
		).rejects.toMatchObject({ status: 303 });
		expect(createManualMovement).toHaveBeenCalledWith(
			expect.anything(),
			expect.objectContaining({ reportedCollectorId: collector }),
			expect.anything()
		);
	});

	it('still loads without the list when it cannot be read', async () => {
		const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.mocked(listActiveCollectorOptions).mockResolvedValue({
			data: null,
			error: new Error('x')
		} as never);
		expect(await load(event())).toMatchObject({ collectors: [] });
		spy.mockRestore();
	});
});
