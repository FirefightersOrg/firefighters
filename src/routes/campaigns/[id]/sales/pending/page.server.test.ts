import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/repositories/portal-sales', () => ({ pendingSales: vi.fn() }));
vi.mock('$lib/server/services/portal-sales', () => ({ reviewPortalSale: vi.fn() }));
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { pendingSales } from '$lib/server/repositories/portal-sales';
import { reviewPortalSale } from '$lib/server/services/portal-sales';
import { SaleServiceError } from '$lib/server/services/sales';
import { load, actions } from './+page.server';
const id = 'a0000000-0000-0000-0000-000000000001';
const single = vi.fn(),
	from = vi.fn();
const chain = {
	select: vi.fn().mockReturnThis(),
	eq: vi.fn().mockReturnThis(),
	maybeSingle: single
};
function event(
	permissions: readonly string[] | null = ['campaign.view', 'sale.create'],
	reason = 'Motivo'
) {
	const f = new FormData();
	f.set('saleId', id);
	f.set('reason', reason);
	return {
		locals: {
			supabase: { from },
			user: { id: 'u' },
			profile: { id: 'p', status: 'active' },
			permissions,
			requestId: 'review-request'
		},
		params: { id },
		url: new URL(`http://localhost/campaigns/${id}/sales/pending`),
		request: new Request('http://localhost', { method: 'POST', body: f })
	} as never;
}
beforeEach(() => {
	vi.clearAllMocks();
	from.mockReturnValue(chain);
	single.mockResolvedValue({ data: { id }, error: null });
	vi.mocked(getCampaignById).mockResolvedValue({ data: { id }, error: null } as never);
	vi.mocked(pendingSales).mockResolvedValue({ data: { items: [], total: 0 }, error: null });
});
describe('staff pending sales route', () => {
	it.each([null, ['campaign.view']])(
		'denies load and every action before data access: %s',
		async (p) => {
			for (const fn of [load, actions.confirm, actions.reject])
				await expect(fn!(event(p))).rejects.toMatchObject({ status: p === null ? 500 : 403 });
			expect(from).not.toHaveBeenCalled();
			expect(reviewPortalSale).not.toHaveBeenCalled();
		}
	);
	it('load returns campaign-scoped pending sales', async () => {
		expect(await load(event())).toMatchObject({ campaign: { id }, sales: [], total: 0 });
		expect(pendingSales).toHaveBeenCalledWith(expect.anything(), id, 1);
	});
	it('rejects a form sale id outside the campaign before writes', async () => {
		single.mockResolvedValue({ data: null, error: null });
		expect(await actions.confirm!(event())).toMatchObject({ status: 404 });
		expect(chain.eq).toHaveBeenCalledWith('campaign_id', id);
		expect(reviewPortalSale).not.toHaveBeenCalled();
	});
	it.each(['confirm', 'reject'] as const)(
		'%s passes request and required scope',
		async (action) => {
			expect(await actions[action]!(event())).toMatchObject({ success: true });
			expect(reviewPortalSale).toHaveBeenCalledWith(
				expect.anything(),
				{ saleId: id, reject: action === 'reject', reason: 'Motivo' },
				{ permissions: ['campaign.view', 'sale.create'], requestId: 'review-request' }
			);
		}
	);
	it('maps a state conflict to 409', async () => {
		vi.mocked(reviewPortalSale).mockRejectedValueOnce(
			new SaleServiceError('conflict', 'Procesada')
		);
		expect(await actions.reject!(event())).toMatchObject({
			status: 409,
			data: { message: 'Procesada' }
		});
	});
});
