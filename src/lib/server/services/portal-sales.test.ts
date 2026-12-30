import { describe, expect, it, vi } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import {
	portalSaleSchema,
	submitPortalSale,
	reviewPortalSale,
	duplicateBuyerWarning,
	portalSaleError,
	expireOverduePortalSales,
	updatePendingSaleExpiry
} from './portal-sales';
const uuid = 'a0000000-0000-0000-0000-000000000001';
const input = {
	campaignId: uuid,
	bondId: uuid,
	buyerId: null,
	newBuyer: { firstName: 'Ana', lastName: 'Pérez', phone: '1234', address: '', document: '' },
	paymentMode: 'full_payment' as const,
	collectInitial: true
};
const mock = () => {
	const rpc = vi.fn().mockResolvedValue({ data: uuid, error: null });
	return { rpc, client: { rpc } as unknown as SupabaseClient };
};
describe('portal sales service', () => {
	it.each([null, undefined])('permissions %s fail closed before any call', async (permissions) => {
		const { rpc, client } = mock();
		await expect(
			submitPortalSale(client, input, { permissions, requestId: 'x' })
		).rejects.toMatchObject({ status: 500 });
		expect(rpc).not.toHaveBeenCalled();
	});
	it.each([['sale.create'], ['sale.view_own']])(
		'without sale.create_own (%s only) denies without writes',
		async (permission) => {
			const { rpc, client } = mock();
			await expect(
				submitPortalSale(client, input, { permissions: [permission], requestId: 'x' })
			).rejects.toMatchObject({ status: 403 });
			await expect(
				duplicateBuyerWarning(
					client,
					{ phone: '1234', document: '' },
					{ permissions: [permission], requestId: 'x' }
				)
			).rejects.toMatchObject({ status: 403 });
			expect(rpc).not.toHaveBeenCalled();
		}
	);
	it('uses exact named RPC contract, including new buyer and request', async () => {
		const { rpc, client } = mock();
		await expect(
			submitPortalSale(client, input, { permissions: ['sale.create_own'], requestId: 'retry' })
		).resolves.toBe(uuid);
		expect(rpc).toHaveBeenCalledWith('portal_sale_submit', {
			p_campaign_id: uuid,
			p_bond_id: uuid,
			p_buyer_id: null,
			p_payment_mode: 'full_payment',
			p_first_due_date: null,
			p_sale_date: null,
			p_request_id: 'retry',
			p_new_buyer: {
				first_name: 'Ana',
				last_name: 'Pérez',
				phone: '1234',
				address: '',
				document: ''
			},
			p_collect_initial: true,
			p_payment_method: 'cash'
		});
	});
	it('SAN-200: a blank last name is refused before the RPC (required in the portal)', async () => {
		const { rpc, client } = mock();
		await expect(
			submitPortalSale(
				client,
				{ ...input, newBuyer: { ...input.newBuyer, lastName: '  ' } },
				{ permissions: ['sale.create_own'], requestId: 'x' }
			)
		).rejects.toMatchObject({ status: 400 });
		expect(rpc).not.toHaveBeenCalled();
	});
	it('validates name and phone with code point limits', () => {
		for (const newBuyer of [
			{ ...input.newBuyer, firstName: '😀'.repeat(100) },
			{ ...input.newBuyer, lastName: '😀'.repeat(100) }
		])
			expect(portalSaleSchema.safeParse({ ...input, newBuyer }).success).toBe(true);
		for (const newBuyer of [
			{ ...input.newBuyer, firstName: '😀'.repeat(101) },
			{ ...input.newBuyer, lastName: '😀'.repeat(101) },
			{ ...input.newBuyer, firstName: ' ' },
			{ ...input.newBuyer, lastName: '' },
			{ ...input.newBuyer, phone: '' }
		])
			expect(portalSaleSchema.safeParse({ ...input, newBuyer }).success).toBe(false);
	});
	it.each([
		['42501', 403],
		['P0002', 404],
		['22023', 400],
		['23514', 400],
		['55000', 409],
		['23505', 409],
		['23001', 409],
		['XX000', 500]
	])('maps %s to %s', (code, status) => {
		expect(portalSaleError({ code }).status).toBe(status);
	});
	it('confirmation/rejection require sale.create', async () => {
		const { rpc, client } = mock();
		await expect(
			reviewPortalSale(
				client,
				{ saleId: uuid, reject: false, reason: '' },
				{ permissions: ['payment.create'], requestId: 'x' }
			)
		).rejects.toMatchObject({ status: 403 });
		expect(rpc).not.toHaveBeenCalled();
	});
	it('rejection passes a trimmed immutable reason and request', async () => {
		const { rpc, client } = mock();
		await reviewPortalSale(
			client,
			{ saleId: uuid, reject: true, reason: ' No se verificó ' },
			{ permissions: ['sale.create'], requestId: 'x' }
		);
		expect(rpc).toHaveBeenCalledWith('sale_reject_collector_submission', {
			p_sale_id: uuid,
			p_reason: 'No se verificó',
			p_request_id: 'x'
		});
	});
	it('duplicate warning returns a boolean only', async () => {
		const { rpc, client } = mock();
		rpc.mockResolvedValue({ data: true, error: null });
		expect(
			await duplicateBuyerWarning(
				client,
				{ phone: '1234', document: '' },
				{ permissions: ['sale.create_own'], requestId: 'x' }
			)
		).toBe(true);
	});
	it('network errors and malformed RPC result become internal failures', async () => {
		const { rpc, client } = mock();
		rpc.mockRejectedValueOnce(new Error('offline'));
		await expect(
			submitPortalSale(client, input, { permissions: ['sale.create_own'], requestId: 'x' })
		).rejects.toMatchObject({ status: 500 });
		rpc.mockResolvedValueOnce({ data: null, error: null });
		await expect(
			submitPortalSale(client, input, { permissions: ['sale.create_own'], requestId: 'x' })
		).rejects.toMatchObject({ status: 500 });
	});
});

describe('SAN-179: pending sale expiry', () => {
	const campaignId = 'a0000000-0000-0000-0000-000000000009';
	it('expiring needs sale.create and calls sale_expire_overdue with the request', async () => {
		const rpc = vi.fn().mockResolvedValue({ data: 3, error: null });
		const client = { rpc } as unknown as SupabaseClient;
		await expect(
			expireOverduePortalSales(
				client,
				{ campaignId },
				{ permissions: ['sale.create_own'], requestId: 'x' }
			)
		).rejects.toMatchObject({ status: 403 });
		expect(rpc).not.toHaveBeenCalled();
		await expect(
			expireOverduePortalSales(
				client,
				{ campaignId },
				{ permissions: ['sale.create'], requestId: 'x' }
			)
		).resolves.toBe(3);
		expect(rpc).toHaveBeenCalledWith('sale_expire_overdue', {
			p_campaign_id: campaignId,
			p_request_id: 'x'
		});
	});
	it('settings need campaign.update, validate the days and call the RPC', async () => {
		const rpc = vi.fn().mockResolvedValue({ data: true, error: null });
		const client = { rpc } as unknown as SupabaseClient;
		const ctx = { permissions: ['campaign.update'], requestId: 'y' };
		await expect(
			updatePendingSaleExpiry(
				client,
				{ campaignId, expiryDays: 10, warningDays: 2 },
				{ ...ctx, permissions: ['sale.create'] }
			)
		).rejects.toMatchObject({ status: 403 });
		for (const [expiryDays, warningDays] of [
			[0, 0],
			[10, 10],
			[366, 3],
			[10, -1],
			[1.5, 0]
		])
			await expect(
				updatePendingSaleExpiry(client, { campaignId, expiryDays, warningDays }, ctx)
			).rejects.toMatchObject({ status: 400 });
		expect(rpc).not.toHaveBeenCalled();
		await expect(
			updatePendingSaleExpiry(client, { campaignId, expiryDays: 10, warningDays: 2 }, ctx)
		).resolves.toBe(true);
		expect(rpc).toHaveBeenCalledWith('campaign_update_pending_sale_expiry', {
			p_id: campaignId,
			p_expiry_days: 10,
			p_warning_days: 2,
			p_request_id: 'y'
		});
	});
});
