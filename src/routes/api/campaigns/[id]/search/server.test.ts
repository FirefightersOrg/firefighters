import { beforeEach, describe, expect, it, vi } from 'vitest';
import { GET } from './+server';
const rpc = vi.fn();
const id = 'f0000000-0000-4000-8000-000000000001';
function event(
	permissions: string[] | null = ['campaign.view', 'buyer.view'],
	query = 'Stella',
	campaign = id
) {
	return {
		locals: {
			user: { id },
			profile: { id, status: 'active' },
			permissions,
			supabase: { rpc },
			requestId: 'search-test'
		},
		params: { id: campaign },
		url: new URL(
			`http://localhost/api/campaigns/${campaign}/search?${new URLSearchParams({ q: query })}`
		)
	} as unknown as Parameters<typeof GET>[0];
}
beforeEach(() => {
	vi.resetAllMocks();
	rpc.mockResolvedValue({ data: [], error: null });
});
describe('campaign search endpoint', () => {
	it.each([
		[null, 500],
		[['campaign.view'], 403],
		[['buyer.view'], 403]
	] as const)('fails closed for %j', async (permissions, status) => {
		await expect(GET(event(permissions as string[] | null))).rejects.toMatchObject({ status });
		expect(rpc).not.toHaveBeenCalled();
	});
	it('validates campaign and query before querying', async () => {
		await expect(GET(event(undefined, 'Stella', 'bad'))).rejects.toMatchObject({ status: 404 });
		await expect(GET(event(undefined, 'a'.repeat(101)))).rejects.toMatchObject({ status: 400 });
		expect(rpc).not.toHaveBeenCalled();
	});
	it('returns the RPC rows without caching personal information', async () => {
		const rows = [{ kind: 'buyer', id: 'buyer', label: 'Stella', detail: null }];
		rpc.mockResolvedValue({ data: rows, error: null });
		const response = await GET(event(undefined, ' Stella '));
		expect(rpc).toHaveBeenCalledExactlyOnceWith('campaign_search', {
			p_campaign_id: id,
			p_query: 'Stella'
		});
		expect(await response.json()).toEqual(rows);
		expect(response.headers.get('cache-control')).toBe('private, no-store');
	});
	it('answers 404 when the RPC reports an unknown campaign (SAN-185)', async () => {
		rpc.mockResolvedValue({
			data: null,
			error: { code: 'P0002', message: `campaign ${id} not found` }
		});
		await expect(GET(event())).rejects.toMatchObject({ status: 404 });
	});
	it('does not return success for an RPC error', async () => {
		vi.spyOn(console, 'error').mockImplementation(() => {});
		rpc.mockResolvedValue({ data: null, error: { message: 'unavailable' } });
		await expect(GET(event())).rejects.toMatchObject({ status: 500 });
	});
});
