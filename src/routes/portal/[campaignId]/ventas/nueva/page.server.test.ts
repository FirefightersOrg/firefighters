import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/portal/my-bonds', () => ({ getMyBond: vi.fn() }));
vi.mock('$lib/server/repositories/portal-sales', () => ({ saleBuyerChoices: vi.fn() }));
vi.mock('$lib/server/services/portal-sales', async (o) => ({
	...(await o<typeof import('$lib/server/services/portal-sales')>()),
	duplicateBuyerWarning: vi.fn(),
	submitPortalSale: vi.fn()
}));
import { load, actions } from './+page.server';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import { getMyBond } from '$lib/server/portal/my-bonds';
import { saleBuyerChoices } from '$lib/server/repositories/portal-sales';
import { duplicateBuyerWarning, submitPortalSale } from '$lib/server/services/portal-sales';
import { SaleServiceError } from '$lib/server/services/sales';
const campaign = 'a0000000-0000-0000-0000-000000000001',
	bond = 'a0000000-0000-0000-0000-000000000002';
const fields = {
	bondId: bond,
	buyerMode: 'new',
	firstName: 'Ana',
	lastName: 'Pérez',
	phone: '1234',
	paymentMode: 'full_payment',
	saleDate: '2026-11-30',
	firstDueDate: '2026-11-30'
};
const rpc = vi.fn();
function event(
	permissions: readonly string[] | null = ['sale.view_own', 'sale.create_own'],
	values: Record<string, string> = fields
) {
	const f = new FormData();
	Object.entries(values).forEach(([k, v]) => f.set(k, v));
	return {
		locals: {
			supabase: { rpc },
			user: { id: 'u' },
			profile: { id: 'p', status: 'active' },
			permissions,
			requestId: 'route-request'
		},
		params: { campaignId: campaign },
		url: new URL(`http://localhost/portal/${campaign}/ventas/nueva?bono=${bond}`),
		request: new Request('http://localhost', { method: 'POST', body: f })
	} as never;
}
beforeEach(() => {
	vi.clearAllMocks();
	rpc.mockResolvedValue({ data: [{ id: 'c', display_name: 'A', status: 'active' }], error: null });
	vi.mocked(getCampaignById).mockResolvedValue({
		data: { id: campaign, status: 'active' },
		error: null
	} as never);
	vi.mocked(getMyBond).mockResolvedValue({
		data: { bond: { id: bond, commercialStatus: 'delivered_to_collector' } },
		error: null
	} as never);
	vi.mocked(saleBuyerChoices).mockResolvedValue({ data: [], error: null });
	vi.mocked(duplicateBuyerWarning).mockResolvedValue(false);
	vi.mocked(submitPortalSale).mockResolvedValue(bond);
});
describe('portal new sale route', () => {
	it.each([null, [], ['sale.view_own']])(
		'load and action deny missing permissions %s before RPC',
		async (p) => {
			for (const fn of [load, actions.registrar])
				await expect(fn!(event(p))).rejects.toMatchObject({ status: p === null ? 500 : 403 });
			expect(rpc).not.toHaveBeenCalled();
			expect(submitPortalSale).not.toHaveBeenCalled();
		}
	);
	it('loads only own delivered bond and own choices', async () => {
		const r = await load(event());
		expect(r).toMatchObject({ bond: { id: bond }, buyers: [] });
		expect(getMyBond).toHaveBeenCalledWith(expect.anything(), 'c', expect.anything(), bond);
	});
	it('missing and reserved bonds return 404/409', async () => {
		vi.mocked(getMyBond).mockResolvedValueOnce({ data: null, error: null });
		await expect(load(event())).rejects.toMatchObject({ status: 404 });
		vi.mocked(getMyBond).mockResolvedValueOnce({
			data: { bond: { commercialStatus: 'delivered_to_collector', pendingSaleId: bond } },
			error: null
		} as never);
		await expect(load(event())).rejects.toMatchObject({ status: 409 });
	});
	it('validates required buyer fields before writes', async () => {
		for (const missing of [{ phone: '' }, { firstName: '' }]) {
			const r = await actions.registrar!(event(undefined, { ...fields, ...missing }));
			expect(r).toMatchObject({ status: 400 });
		}
		expect(submitPortalSale).not.toHaveBeenCalled();
	});
	it('SAN-200: sends first and last name separately; the last name is optional', async () => {
		await expect(actions.registrar!(event())).rejects.toMatchObject({ status: 303 });
		expect(vi.mocked(submitPortalSale).mock.calls[0][1].newBuyer).toMatchObject({
			firstName: 'Ana',
			lastName: 'Pérez'
		});
		await expect(
			actions.registrar!(event(undefined, { ...fields, lastName: '' }))
		).rejects.toMatchObject({ status: 303 });
		expect(vi.mocked(submitPortalSale).mock.calls[1][1].newBuyer).toMatchObject({
			firstName: 'Ana',
			lastName: ''
		});
	});
	it('duplicate warning preserves all input; continuation submits without blocking', async () => {
		vi.mocked(duplicateBuyerWarning).mockResolvedValue(true);
		expect(await actions.registrar!(event())).toMatchObject({
			status: 400,
			data: { duplicate: true, values: { firstName: 'Ana', lastName: 'Pérez' } }
		});
		// SAN-185: only that a match exists, not whose buyer, which collector or which field matched.
		expect(await actions.registrar!(event())).toMatchObject({
			data: { message: 'Ya existe un comprador con este dato.' }
		});
		expect(submitPortalSale).not.toHaveBeenCalled();
		await expect(
			actions.registrar!(event(undefined, { ...fields, continueDuplicate: '1' }))
		).rejects.toMatchObject({ status: 303, location: `/portal/${campaign}/ventas/${bond}` });
		expect(submitPortalSale).toHaveBeenCalledOnce();
	});
	it('maps service error and keeps form values', async () => {
		vi.mocked(submitPortalSale).mockRejectedValue(new SaleServiceError('conflict', 'Reservado'));
		expect(await actions.registrar!(event())).toMatchObject({
			status: 409,
			data: { message: 'Reservado', values: { firstName: 'Ana', lastName: 'Pérez' } }
		});
	});
	it('inactive account denied on load/action with no write', async () => {
		rpc.mockResolvedValue({ data: [{ id: 'c', status: 'inactive' }], error: null });
		for (const fn of [load, actions.registrar])
			await expect(fn!(event())).rejects.toMatchObject({ status: 403 });
		expect(submitPortalSale).not.toHaveBeenCalled();
	});
});
