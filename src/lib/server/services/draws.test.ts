import type { SupabaseClient } from '@supabase/supabase-js';
import { describe, expect, it, vi } from 'vitest';
import {
	createDraw,
	updateDraw,
	annulDraw,
	completeDraw,
	createDrawSchema,
	updateDrawSchema,
	annulDrawSchema,
	mapDrawRpcError
} from './draws';
const id = 'a6380000-0000-4000-8000-000000000001';
const fields = {
	name: 'Monthly',
	drawDate: '2026-12-01',
	paymentCutoffAt: '2026-12-01T23:59:59-03:00',
	requiredInstallmentNumber: 1,
	eligibilityRule: {}
};
const create = { campaignId: id, drawType: 'monthly' as const, ...fields };
const update = { drawId: id, ...fields };
describe('mapDrawRpcError (SAN-183)', () => {
	it('says the cutoff rule in Spanish and leaves the other errors to the roster mapper', () => {
		expect(
			mapDrawRpcError({ code: '22023', message: 'payment cutoff is after the draw date' })
		).toMatchObject({
			kind: 'validation',
			message: 'El corte de pago no puede ser posterior a la fecha del sorteo.'
		});
		expect(mapDrawRpcError({ code: 'P0002', message: 'x' })).toMatchObject({ kind: 'not_found' });
	});
});
describe('draw write schemas', () => {
	it('draw.update alone does not authorize annulment', async () => {
		const rpc = vi.fn();
		await expect(
			annulDraw(
				{ rpc } as unknown as SupabaseClient,
				{ drawId: id, reason: 'Reason' },
				{ permissions: ['draw.update'], requestId: 'update-only' }
			)
		).rejects.toMatchObject({ status: 403 });
		expect(rpc).not.toHaveBeenCalled();
	});
	it('rejects invalid writes without a database call', async () => {
		const rpc = vi.fn();
		const db = { rpc } as unknown as SupabaseClient;
		const ctx = { permissions: ['draw.create', 'draw.update', 'draw.annul'], requestId: 'invalid' };
		await expect(createDraw(db, { ...create, name: ' ' }, ctx)).rejects.toMatchObject({
			status: 400
		});
		await expect(updateDraw(db, { ...update, drawId: 'bad' }, ctx)).rejects.toMatchObject({
			status: 400
		});
		await expect(annulDraw(db, { drawId: id, reason: ' ' }, ctx)).rejects.toMatchObject({
			status: 400
		});
		expect(rpc).not.toHaveBeenCalled();
	});
	it('counts name and reason limits in Unicode code points and trims', () => {
		expect(createDrawSchema.parse({ ...create, name: ` ${'🧯'.repeat(200)} ` }).name).toBe(
			'🧯'.repeat(200)
		);
		expect(createDrawSchema.safeParse({ ...create, name: '🧯'.repeat(201) }).success).toBe(false);
		expect(annulDrawSchema.parse({ drawId: id, reason: '🧯'.repeat(1000) }).reason).toHaveLength(
			2000
		);
		expect(annulDrawSchema.safeParse({ drawId: id, reason: '🧯'.repeat(1001) }).success).toBe(
			false
		);
	});
	it('requires monthly installment, object rule, valid dates and nonblank text', () => {
		for (const change of [
			{ requiredInstallmentNumber: null },
			{ requiredInstallmentNumber: 0 },
			{ eligibilityRule: [] },
			{ name: ' ' },
			{ drawDate: '2026-02-30' },
			{ paymentCutoffAt: 'bad' }
		]) {
			expect(createDrawSchema.safeParse({ ...create, ...change }).success).toBe(false);
		}
		expect(
			createDrawSchema.safeParse({
				...create,
				drawType: 'consolation',
				requiredInstallmentNumber: null
			}).success
		).toBe(true);
		expect(updateDrawSchema.safeParse({ ...update, requiredInstallmentNumber: null }).success).toBe(
			true
		);
	});
});
describe.each([
	[
		'create',
		(db: SupabaseClient, ctx: Parameters<typeof createDraw>[2]) => createDraw(db, create, ctx),
		'draw.create',
		'draw_create'
	],
	[
		'update',
		(db: SupabaseClient, ctx: Parameters<typeof updateDraw>[2]) => updateDraw(db, update, ctx),
		'draw.update',
		'draw_update'
	],
	[
		'annul',
		(db: SupabaseClient, ctx: Parameters<typeof annulDraw>[2]) =>
			annulDraw(db, { drawId: id, reason: 'Reason' }, ctx),
		'draw.annul',
		'draw_annul'
	]
] as const)('%s draw', (action, run, permission, rpcName) => {
	it('fails closed before any DB call', async () => {
		const rpc = vi.fn();
		const db = { rpc } as unknown as SupabaseClient;
		await expect(run(db, { permissions: null, requestId: 'unknown' })).rejects.toMatchObject({
			status: 500
		});
		await expect(run(db, { permissions: [], requestId: 'denied' })).rejects.toMatchObject({
			status: 403
		});
		expect(rpc).not.toHaveBeenCalled();
	});
	it('calls the exact RPC, passing request context', async () => {
		const rpc = vi.fn().mockResolvedValue({ data: action === 'create' ? id : null, error: null });
		await expect(
			run({ rpc } as unknown as SupabaseClient, { permissions: [permission], requestId: 'request' })
		).resolves.toBe(action === 'create' ? id : undefined);
		expect(rpc).toHaveBeenCalledExactlyOnceWith(
			rpcName,
			expect.objectContaining({ p_request_id: 'request' })
		);
	});
	it.each([
		['42501', 403],
		['55000', 409],
		['22023', 400],
		['23514', 400],
		['P0002', 404],
		['unknown', 500]
	])('maps %s explicitly', async (code, status) => {
		const rpc = vi.fn().mockResolvedValue({ error: { code } });
		await expect(
			run({ rpc } as unknown as SupabaseClient, { permissions: [permission], requestId: 'error' })
		).rejects.toMatchObject({ status });
	});
	it('handles transport failures', async () => {
		const rpc = vi.fn().mockRejectedValue(new Error('network'));
		await expect(
			run({ rpc } as unknown as SupabaseClient, { permissions: [permission], requestId: 'error' })
		).rejects.toMatchObject({ status: 500 });
	});
});
describe('completeDraw (SAN-123)', () => {
	it('requires draw.complete, fails closed and validates the id before any call', async () => {
		const rpc = vi.fn();
		const db = { rpc } as unknown as SupabaseClient;
		await expect(
			completeDraw(
				db,
				{ drawId: id },
				{ permissions: ['draw.view', 'draw.update'], requestId: 'r' }
			)
		).rejects.toMatchObject({ status: 403 });
		await expect(
			completeDraw(db, { drawId: id }, { permissions: null, requestId: 'r' } as never)
		).rejects.toMatchObject({ status: 500 });
		await expect(
			completeDraw(db, { drawId: 'bad' }, { permissions: ['draw.complete'], requestId: 'r' })
		).rejects.toMatchObject({ status: 400 });
		expect(rpc).not.toHaveBeenCalled();
	});
	it('calls draw_complete and maps 55000 to a 409 with the database message', async () => {
		const rpc = vi
			.fn()
			.mockResolvedValueOnce({ data: null, error: null })
			.mockResolvedValueOnce({
				data: null,
				error: { code: '55000', message: 'resolve every prize of the draw before completing it' }
			});
		const db = { rpc } as unknown as SupabaseClient;
		const ctx = { permissions: ['draw.complete'], requestId: 'req-1' };
		await completeDraw(db, { drawId: id }, ctx);
		expect(rpc).toHaveBeenCalledWith('draw_complete', { p_draw_id: id, p_request_id: 'req-1' });
		await expect(completeDraw(db, { drawId: id }, ctx)).rejects.toMatchObject({ status: 409 });
	});
});
