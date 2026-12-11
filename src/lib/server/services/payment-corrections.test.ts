import { describe, expect, it, vi } from 'vitest';
import {
	annulPayment,
	annulPaymentSchema,
	correctPaymentMethod,
	reassociateTransfer,
	reassociateTransferSchema,
	mapPaymentCorrectionRpcError,
	movementRevertImpact,
	paymentCorrectionImpact,
	revertMovement
} from './payment-corrections';

const id = '00000000-0000-4000-8000-000000000001';
const ctx = { requestId: 'san71', permissions: ['payment.annul'] };
const input = { paymentId: id, reason: ' mistake ' };
describe('payment corrections', () => {
	it('translates the moved-sale guard into a readable Spanish 409', async () => {
		const rpc = vi.fn().mockResolvedValue({
			error: {
				code: '55000',
				message:
					"This payment's sale was moved to another collector. Correct the sale collector back before annulling or correcting this payment."
			}
		});
		await expect(
			correctPaymentMethod({ rpc } as never, { ...input, newMethod: 'transfer' }, ctx)
		).rejects.toMatchObject({
			status: 409,
			kind: 'conflict',
			message:
				'La venta de este pago fue reasignada a otro cobrador. Primero hay que devolver la venta al cobrador original para anular o corregir el pago.'
		});
	});
	it.each([null, []])('fails closed before RPC for permissions %s', async (permissions) => {
		const rpc = vi.fn();
		await expect(
			annulPayment({ rpc } as never, input, { requestId: null, permissions })
		).rejects.toMatchObject({ kind: permissions === null ? 'internal' : 'permission' });
		expect(rpc).not.toHaveBeenCalled();
	});
	it('serializes each correction and request correlation', async () => {
		const rpc = vi.fn().mockResolvedValue({ data: id, error: null });
		await annulPayment({ rpc } as never, input, ctx);
		expect(rpc).toHaveBeenLastCalledWith('payment_annul', {
			p_payment_id: id,
			p_reason: 'mistake',
			p_request_id: 'san71'
		});
		await correctPaymentMethod({ rpc } as never, { ...input, newMethod: 'transfer' }, ctx);
		expect(rpc).toHaveBeenLastCalledWith(
			'payment_correct_method',
			expect.objectContaining({ p_new_method: 'transfer' })
		);
		await reassociateTransfer(
			{ rpc } as never,
			{ ...input, newSaleId: id, applications: [{ installmentId: id, amountApplied: '10.25' }] },
			ctx
		);
		expect(rpc).toHaveBeenLastCalledWith(
			'payment_reassociate_transfer',
			expect.objectContaining({
				p_new_sale_id: id,
				p_applications: [{ installment_id: id, amount_applied: 10.25 }]
			})
		);
	});
	it('validates reasons by Unicode code points, not UTF-16 units', () => {
		expect(annulPaymentSchema.safeParse({ ...input, reason: '😀'.repeat(1000) }).success).toBe(
			true
		);
		for (const reason of ['', '  ', '😀'.repeat(1001)])
			expect(annulPaymentSchema.safeParse({ ...input, reason }).success).toBe(false);
	});
	it.each([0, -1, 'NaN', 'Infinity', 10.255, 10_000_000_000])(
		'rejects invalid numeric(12,2) amount %s',
		(amountApplied) => {
			expect(
				reassociateTransferSchema.safeParse({
					...input,
					newSaleId: id,
					applications: [{ installmentId: id, amountApplied }]
				}).success
			).toBe(false);
		}
	);
	it('rejects duplicate applications and invalid input without writes', async () => {
		const rpc = vi.fn();
		await expect(
			annulPayment({ rpc } as never, { ...input, reason: '' }, ctx)
		).rejects.toMatchObject({
			kind: 'validation'
		});
		expect(rpc).not.toHaveBeenCalled();
		expect(
			reassociateTransferSchema.safeParse({
				...input,
				newSaleId: id,
				applications: Array(2).fill({ installmentId: id, amountApplied: 1 })
			}).success
		).toBe(false);
	});
	it.each([
		['42501', 'permission'],
		['P0002', 'not_found'],
		['22023', 'validation'],
		['23514', 'validation'],
		['55000', 'conflict'],
		['23001', 'conflict'],
		['XX000', 'internal']
	])('maps SQLSTATE %s', (code, kind) =>
		expect(mapPaymentCorrectionRpcError({ code })).toMatchObject({ kind })
	);
	it('maps returned errors and transport failures', async () => {
		await expect(
			annulPayment(
				{ rpc: vi.fn().mockResolvedValue({ error: { code: '42501' } }) } as never,
				input,
				ctx
			)
		).rejects.toMatchObject({ kind: 'permission' });
		await expect(
			annulPayment({ rpc: vi.fn().mockRejectedValue(new Error('offline')) } as never, input, ctx)
		).rejects.toMatchObject({ kind: 'internal' });
	});
});

describe('movement corrections (SAN-211)', () => {
	const movementId = '00000000-0000-4000-8000-000000000002';
	const impact = [
		{
			side: 'source',
			payment_id: id,
			draw_id: movementId,
			draw_name: 'Sorteo de marzo',
			payment_cutoff_at: '2027-03-01T02:59:59+00:00',
			roster_id: id,
			roster_status: 'frozen',
			bond_id: movementId,
			number_value: 10,
			eligible: true,
			awards: [
				{
					award_id: id,
					prize_id: movementId,
					prize_name: 'Primer premio',
					prize_status: 'awarded',
					award_status: 'awarded'
				}
			],
			action: 'review_prize'
		}
	];
	const revertCtx = { requestId: 'san211', permissions: ['movement.revert'] };

	it('previews the draw impact of a correction and of a reversal', async () => {
		const rpc = vi.fn().mockResolvedValue({ data: impact, error: null });
		await expect(paymentCorrectionImpact({ rpc } as never, id, ctx)).resolves.toEqual(impact);
		expect(rpc).toHaveBeenCalledWith('payment_correction_impact', {
			p_payment_id: id,
			p_new_sale_id: null
		});
		await paymentCorrectionImpact({ rpc } as never, id, ctx, movementId);
		expect(rpc).toHaveBeenLastCalledWith('payment_correction_impact', {
			p_payment_id: id,
			p_new_sale_id: movementId
		});
		await expect(movementRevertImpact({ rpc } as never, movementId, revertCtx)).resolves.toEqual(
			impact
		);
		expect(rpc).toHaveBeenLastCalledWith('movement_revert_impact', { p_movement_id: movementId });
	});

	it('fails closed without the matching permission and on invalid ids', async () => {
		const rpc = vi.fn();
		expect(() => movementRevertImpact({ rpc } as never, movementId, ctx)).toThrow(
			expect.objectContaining({ kind: 'permission' })
		);
		expect(() =>
			revertMovement(
				{ rpc } as never,
				{ movementId, reason: 'x' },
				{ ...revertCtx, permissions: null }
			)
		).toThrow(expect.objectContaining({ kind: 'internal' }));
		expect(() => paymentCorrectionImpact({ rpc } as never, 'nope', ctx)).toThrow(
			expect.objectContaining({ kind: 'validation' })
		);
		expect(() =>
			revertMovement({ rpc } as never, { movementId, reason: '   ' }, revertCtx)
		).toThrow(expect.objectContaining({ kind: 'validation' }));
		expect(rpc).not.toHaveBeenCalled();
	});

	it('reverts a movement with its reason and request id', async () => {
		const result = {
			movement_id: movementId,
			status: 'reverted',
			annulled_payment_ids: [id],
			impact,
			stale_draw_ids: []
		};
		const rpc = vi.fn().mockResolvedValue({ data: result, error: null });
		await expect(
			revertMovement({ rpc } as never, { movementId, reason: ' Contracargo ' }, revertCtx)
		).resolves.toEqual(result);
		expect(rpc).toHaveBeenCalledWith('movement_revert', {
			p_movement_id: movementId,
			p_reason: 'Contracargo',
			p_request_id: 'san211'
		});
	});

	it('rejects an unexpected RPC shape instead of trusting it', async () => {
		const rpc = vi.fn().mockResolvedValue({ data: [{ draw_id: 'x' }], error: null });
		await expect(paymentCorrectionImpact({ rpc } as never, id, ctx)).rejects.toMatchObject({
			kind: 'internal'
		});
	});

	it.each([
		[
			'22023',
			'a movement payment keeps the movement method: annul or revert it',
			'validation',
			/medio de pago del movimiento/
		],
		[
			'22023',
			'the movement already has a live payment for that sale',
			'validation',
			/pago vigente/
		],
		['22023', 'movement is already reverted', 'conflict', /ya está revertido/],
		[
			'55000',
			'detach the movement payments from the open settlement before reverting it',
			'conflict',
			/rendición abierta/
		]
	])('maps %s "%s" to Spanish', async (code, message, kind, text) => {
		const rpc = vi.fn().mockResolvedValue({ data: null, error: { code, message } });
		await expect(
			revertMovement({ rpc } as never, { movementId, reason: 'Contracargo' }, revertCtx)
		).rejects.toMatchObject({ kind, message: expect.stringMatching(text) });
	});
});
