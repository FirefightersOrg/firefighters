import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/services/movements', async (original) => {
	const real = await original<typeof import('$lib/server/services/movements')>();
	return { ...real, readInbox: vi.fn() };
});
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { readInbox } from '$lib/server/services/movements';
import { load } from './+page.server';

const campaign = 'a0000000-0000-4000-8000-000000000001';
const counts = { pending: 30, unidentified: 30, identified: 0, partially_applied: 0, review: 0 };
const event = (query: string) =>
	({
		locals: {
			supabase: {},
			user: { id: 'u' },
			profile: { id: 'p', status: 'active' },
			permissions: ['campaign.view', 'movement.view'],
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
});
