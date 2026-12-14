import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/services/movements', async (original) => {
	const real = await original<typeof import('$lib/server/services/movements')>();
	return {
		...real,
		readInbox: vi.fn(),
		readDrawAlerts: vi.fn(),
		readFailedIngestionEvents: vi.fn(),
		reprocessIngestionEvent: vi.fn()
	};
});
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	MovementServiceError,
	readDrawAlerts,
	readFailedIngestionEvents,
	readInbox,
	reprocessIngestionEvent
} from '$lib/server/services/movements';
import { NO_DRAW_ALERTS } from '$lib/domain/movements';
import { actions, load } from './+page.server';

const campaign = 'a0000000-0000-4000-8000-000000000001';
const counts = { pending: 30, unidentified: 30, identified: 0, partially_applied: 0, review: 0 };
const event = (query: string, permissions = ['campaign.view', 'movement.view']) =>
	({
		locals: {
			supabase: {},
			user: { id: 'u' },
			profile: { id: 'p', status: 'active' },
			permissions,
			requestId: 'req'
		},
		params: { id: campaign },
		url: new URL(`http://localhost/campaigns/${campaign}/movimientos${query}`)
	}) as never;

beforeEach(() => {
	vi.clearAllMocks();
	vi.mocked(getCampaignById).mockResolvedValue({
		data: { id: campaign, name: 'C' },
		error: null
	} as never);
	vi.mocked(readDrawAlerts).mockResolvedValue(NO_DRAW_ALERTS);
});

describe('inbox page load', () => {
	it('sends a page past the last one to the last page, keeping the filter', async () => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		await expect(load(event('?estado=unidentified&page=9'))).rejects.toMatchObject({
			status: 303,
			location: `/campaigns/${campaign}/movimientos?estado=unidentified&page=2`
		});
	});

	it('shows the empty state when there is really nothing pending', async () => {
		vi.mocked(readInbox).mockResolvedValue({
			items: [],
			total: 0,
			counts: { ...counts, pending: 0, unidentified: 0 }
		});
		expect(await load(event('?page=3'))).toMatchObject({ items: [], page: 3 });
	});

	it('S1-14: loads the draw alerts, and a failure leaves them out instead of failing the inbox', async () => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		const alerts = {
			...NO_DRAW_ALERTS,
			pendingSale: { movements: 2, sales: 1, amount: 50, oldestRegisteredAt: null }
		};
		vi.mocked(readDrawAlerts).mockResolvedValue(alerts);
		expect(await load(event(''))).toMatchObject({ alerts });
		expect(readDrawAlerts).toHaveBeenCalledWith(expect.anything(), campaign, expect.anything());

		const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.mocked(readDrawAlerts).mockRejectedValue(new Error('rpc'));
		expect(await load(event(''))).toMatchObject({ alerts: NO_DRAW_ALERTS });
		spy.mockRestore();
	});
});

const REPROCESS = ['campaign.view', 'movement.view', 'ingestion.view', 'movement.identify'];
const failedEvent = {
	eventId: 'e1',
	source: 'email',
	receivedAt: '2026-12-10T15:00:00Z',
	error: 'unsupported currency',
	grossAmount: 100,
	operationNumber: null,
	canReprocess: true
};

describe('SAN-228: failed ingestion events in the inbox', () => {
	beforeEach(() => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		vi.mocked(readFailedIngestionEvents).mockResolvedValue([failedEvent] as never);
	});

	it('loads them for who has ingestion.view and movement.identify', async () => {
		expect(await load(event('', REPROCESS))).toMatchObject({ failedEvents: [failedEvent] });
	});

	it.each([
		['movement.view only', ['campaign.view', 'movement.view']],
		['no ingestion.view', ['campaign.view', 'movement.view', 'movement.identify']],
		['no movement.identify', ['campaign.view', 'movement.view', 'ingestion.view']]
	])('does not read them with %s', async (_n, permissions) => {
		expect(await load(event('', permissions))).toMatchObject({ failedEvents: [] });
		expect(readFailedIngestionEvents).not.toHaveBeenCalled();
	});

	it('a failure of the reader leaves the section out', async () => {
		const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.mocked(readFailedIngestionEvents).mockRejectedValue(new Error('rpc'));
		expect(await load(event('', REPROCESS))).toMatchObject({ failedEvents: [] });
		spy.mockRestore();
	});

	const act = (eventId: string, permissions = REPROCESS) => {
		const body = new FormData();
		body.set('eventId', eventId);
		return actions.reprocess!({
			...(event('', permissions) as object),
			request: { formData: async () => body }
		} as never);
	};

	it('the action reports a created movement', async () => {
		vi.mocked(reprocessIngestionEvent).mockResolvedValue({
			failed: false,
			movementId: 'm1',
			error: null
		});
		expect(await act('e1')).toMatchObject({
			success: true,
			message: 'Se volvió a procesar el ingreso. Se creó el movimiento.'
		});
		expect(reprocessIngestionEvent).toHaveBeenCalledWith(
			expect.anything(),
			'e1',
			expect.objectContaining({ requestId: expect.any(String) })
		);
	});

	it('the action reports that it failed again, with the error in Spanish', async () => {
		vi.mocked(reprocessIngestionEvent).mockResolvedValue({
			failed: true,
			movementId: null,
			error: 'unsupported currency'
		});
		expect(await act('e1')).toMatchObject({
			success: false,
			message: 'El ingreso volvió a fallar: La moneda no es pesos argentinos.'
		});
	});

	it('the action returns the service error', async () => {
		vi.mocked(reprocessIngestionEvent).mockRejectedValue(
			new MovementServiceError('permission', 'No hay permiso para esta acción.')
		);
		const result = await act('e1', ['campaign.view', 'movement.view']);
		expect(result).toMatchObject({ status: 403, data: { success: false } });
	});
});
