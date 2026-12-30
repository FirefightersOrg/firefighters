import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/repositories/portal-sales', () => ({
	pendingSales: vi.fn(),
	pendingSaleExpiry: vi.fn(),
	overduePendingSaleCount: vi.fn()
}));
vi.mock('$lib/server/services/portal-sales', () => ({
	reviewPortalSale: vi.fn(),
	expireOverduePortalSales: vi.fn(),
	updatePendingSaleExpiry: vi.fn()
}));
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	overduePendingSaleCount,
	pendingSaleExpiry,
	pendingSales
} from '$lib/server/repositories/portal-sales';
import {
	expireOverduePortalSales,
	reviewPortalSale,
	updatePendingSaleExpiry
} from '$lib/server/services/portal-sales';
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
	vi.mocked(pendingSaleExpiry).mockResolvedValue({
		data: { expiryDays: 14, warningDays: 3 },
		error: null
	});
	vi.mocked(overduePendingSaleCount).mockResolvedValue({ data: 2, error: null });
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
		expect(await load(event())).toMatchObject({
			campaign: { id },
			sales: [],
			total: 0,
			expiry: { expiryDays: 14, warningDays: 3 },
			overdue: 2,
			canEditExpiry: false
		});
		expect(pendingSales).toHaveBeenCalledWith(expect.anything(), id, 1);
		// SAN-179: overdue means sent at least 14 days ago.
		const sentBefore = Date.parse(vi.mocked(overduePendingSaleCount).mock.calls[0][2]);
		expect(Math.abs(Date.now() - 14 * 86_400_000 - sentBefore)).toBeLessThan(5_000);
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
	describe('SAN-179', () => {
		it('expire requires sale.create and reports how many expired', async () => {
			await expect(actions.expire!(event(['campaign.view']))).rejects.toMatchObject({
				status: 403
			});
			expect(expireOverduePortalSales).not.toHaveBeenCalled();
			vi.mocked(expireOverduePortalSales).mockResolvedValueOnce(2);
			expect(await actions.expire!(event())).toMatchObject({
				success: true,
				message: 'Se vencieron 2 ventas. Sus bonos vuelven a estar disponibles.'
			});
			expect(expireOverduePortalSales).toHaveBeenCalledWith(
				expect.anything(),
				{ campaignId: id },
				{ permissions: ['campaign.view', 'sale.create'], requestId: 'review-request' }
			);
			vi.mocked(expireOverduePortalSales).mockResolvedValueOnce(0);
			expect(await actions.expire!(event())).toMatchObject({
				message: 'No había ventas vencidas.'
			});
		});
		it('expiry settings require campaign.update and pass the days', async () => {
			const settings = (permissions: string[]) => {
				const f = new FormData();
				f.set('expiryDays', '10');
				f.set('warningDays', '2');
				return {
					locals: {
						supabase: { from },
						user: { id: 'u' },
						profile: { id: 'p', status: 'active' },
						permissions,
						requestId: 'r'
					},
					params: { id },
					url: new URL(`http://localhost/campaigns/${id}/sales/pending`),
					request: new Request('http://localhost', { method: 'POST', body: f })
				} as never;
			};
			await expect(
				actions.expiry!(settings(['campaign.view', 'sale.create']))
			).rejects.toMatchObject({
				status: 403
			});
			vi.mocked(updatePendingSaleExpiry).mockResolvedValueOnce(true);
			expect(await actions.expiry!(settings(['campaign.view', 'campaign.update']))).toMatchObject({
				success: true,
				message: 'Plazos guardados.'
			});
			expect(updatePendingSaleExpiry).toHaveBeenCalledWith(
				expect.anything(),
				{ campaignId: id, expiryDays: 10, warningDays: 2 },
				expect.objectContaining({ requestId: 'r' })
			);
		});
	});
});
