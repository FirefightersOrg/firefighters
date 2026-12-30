import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/repositories/parties', () => ({ listActiveCollectorOptions: vi.fn() }));
vi.mock('$lib/server/services/movements', async (original) => {
	const real = await original<typeof import('$lib/server/services/movements')>();
	return {
		...real,
		readInbox: vi.fn(),
		readDrawAlerts: vi.fn(),
		readFailedIngestionEvents: vi.fn(),
		dismissFailedIngestionEvent: vi.fn()
	};
});
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { listActiveCollectorOptions } from '$lib/server/repositories/parties';
import {
	dismissFailedIngestionEvent,
	readDrawAlerts,
	readFailedIngestionEvents,
	readInbox
} from '$lib/server/services/movements';
import { NO_DRAW_ALERTS } from '$lib/domain/movements';
import { actions, load } from './+page.server';

const campaign = 'a0000000-0000-4000-8000-000000000001';
const collector = 'c0000000-0000-4000-8000-000000000002';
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
	vi.mocked(listActiveCollectorOptions).mockResolvedValue({
		data: [{ id: collector, displayName: 'Pedro' }],
		error: null
	});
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
	operationNumber: null
};

describe('SAN-228: failed ingestion events in the inbox', () => {
	beforeEach(() => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		vi.mocked(readFailedIngestionEvents).mockResolvedValue({
			events: [failedEvent],
			total: 1
		} as never);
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
		expect(await load(event('', REPROCESS))).toMatchObject({ failedEvents: [], failedTotal: 0 });
		spy.mockRestore();
	});
});

describe('SAN-229: dismissing a failed event', () => {
	const post = (fields: Record<string, string>, permissions = REPROCESS) => {
		const body = new FormData();
		for (const [k, v] of Object.entries(fields)) body.set(k, v);
		return {
			...(event('', permissions) as object),
			request: { formData: async () => body }
		} as never;
	};
	const run = (e: never) => (actions.dismiss as (e: never) => Promise<unknown>)(e);
	it('hands the load the total and a request id per event', async () => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		vi.mocked(readFailedIngestionEvents).mockResolvedValue({
			events: [failedEvent],
			total: 61
		} as never);
		const data = (await load(event('', REPROCESS))) as {
			failedTotal: number;
			failedEvents: { dismissRequestId: string }[];
		};
		expect(data.failedTotal).toBe(61);
		expect(data.failedEvents[0].dismissRequestId).toMatch(/^[0-9a-f-]{36}$/);
	});
	it('dismisses with the reason and the request id of the form', async () => {
		vi.mocked(dismissFailedIngestionEvent).mockResolvedValue(undefined);
		const result = await run(post({ eventId: 'e1', reason: 'no se arregla', requestId: 'r1' }));
		expect(result).toEqual({ success: true, message: 'Se descartó el ingreso.' });
		expect(dismissFailedIngestionEvent).toHaveBeenCalledWith(
			expect.anything(),
			{ eventId: 'e1', reason: 'no se arregla' },
			{ permissions: REPROCESS, requestId: 'r1' }
		);
	});
	it('returns the error in Spanish to the form', async () => {
		const { MovementServiceError } = await import('$lib/server/services/movements');
		vi.mocked(dismissFailedIngestionEvent).mockRejectedValue(
			new MovementServiceError('validation', 'Escribir el motivo.')
		);
		expect(await run(post({ eventId: 'e1', reason: '', requestId: 'r1' }))).toMatchObject({
			status: 400,
			data: { success: false, eventId: 'e1', message: 'Escribir el motivo.' }
		});
	});
});

describe('SAN-254: inbox filters', () => {
	it('reads the collector, bond and search from the query string and offers the collectors', async () => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		const data = await load(event(`?estado=identified&cobrador=${collector}&bono=12&q=+884120+`));
		expect(readInbox).toHaveBeenCalledWith(
			expect.anything(),
			campaign,
			'identified',
			1,
			expect.anything(),
			{ collectorId: collector, bondNumber: 12, q: '884120' }
		);
		expect(data).toMatchObject({
			filters: { cobrador: collector, bono: '12', q: '884120' },
			collectors: [{ id: collector, displayName: 'Pedro' }]
		});
	});

	it('leaves out a malformed collector or bond instead of failing', async () => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		const data = await load(event('?cobrador=nope&bono=12a'));
		expect(readInbox).toHaveBeenCalledWith(
			expect.anything(),
			campaign,
			'pending',
			1,
			expect.anything(),
			{ collectorId: null, bondNumber: null, q: '' }
		);
		expect(data).toMatchObject({ filters: { cobrador: '', bono: '', q: '' } });
	});

	it('keeps the filters when it sends a page past the last one to the last page', async () => {
		vi.mocked(readInbox).mockResolvedValue({ items: [], total: 0, counts });
		await expect(load(event('?bono=12&page=9'))).rejects.toMatchObject({
			status: 303,
			location: `/campaigns/${campaign}/movimientos?bono=12&page=2`
		});
	});
});
