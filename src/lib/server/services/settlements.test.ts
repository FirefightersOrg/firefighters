import { describe, expect, it, vi } from 'vitest';
import {
	attachConfirmedPayments,
	attachablePayments,
	detachConfirmedPayment,
	addPaymentToSettlement,
	addPaymentToSettlementSchema,
	closeSettlement,
	mapSettlementRpcError,
	removePaymentFromSettlementSchema,
	SettlementServiceError
} from './settlements';
const id = '00000000-0000-4000-8000-000000000001';
describe('settlement services', () => {
	it('pages attachable payments beyond the PostgREST row limit', async () => {
		const rows = Array.from({ length: 1001 }, (_, i) => ({ payment_id: String(i) }));
		const ranges: number[][] = [];
		const rpc = vi.fn(() => {
			const query = {
				order: vi.fn(),
				range: vi.fn(async (from: number, to: number) => {
					ranges.push([from, to]);
					return { data: rows.slice(from, to + 1), error: null };
				})
			};
			query.order.mockReturnValue(query);
			return query;
		});
		const result = await attachablePayments({ rpc } as never, id, {
			permissions: ['settlement.view']
		});
		expect(result).toHaveLength(1001);
		expect(ranges).toEqual([
			[0, 499],
			[500, 999],
			[1000, 1499]
		]);
	});

	it('maps SQLSTATEs for confirmed settlement operations', async () => {
		for (const [code, status] of [
			['42501', 403],
			['22023', 400],
			['P0002', 404],
			['55000', 409],
			['23514', 400]
		] as const) {
			const result = Promise.resolve({ data: null, error: { code } });
			const builder = Object.assign(result, { order: vi.fn(), range: vi.fn(() => result) });
			builder.order.mockReturnValue(builder);
			const client = { rpc: vi.fn().mockReturnValue(builder) } as never;
			await expect(
				attachablePayments(client, id, { permissions: ['settlement.view'] })
			).rejects.toMatchObject({ status });
			await expect(
				attachConfirmedPayments(client, id, [id], {
					permissions: ['settlement.update_open', 'payment.create'],
					requestId: 'req'
				})
			).rejects.toMatchObject({ status });
			await expect(
				detachConfirmedPayment(client, id, id, 'reason', {
					permissions: ['settlement.update_open'],
					requestId: 'req'
				})
			).rejects.toMatchObject({ status });
		}
	});

	it('counts annulment reasons like PostgreSQL char_length, not UTF-16 units', () => {
		expect(
			removePaymentFromSettlementSchema.safeParse({
				paymentId: id,
				reason: '😀'.repeat(1000)
			}).success
		).toBe(true);
		expect(
			removePaymentFromSettlementSchema.safeParse({
				paymentId: id,
				reason: '😀'.repeat(1001)
			}).success
		).toBe(false);
	});
	it('checks payment permission before RPC', async () => {
		const rpc = vi.fn();
		await expect(
			addPaymentToSettlement(
				{ rpc } as never,
				{
					settlementId: id,
					saleId: id,
					amount: 1,
					paymentMethod: 'cash',
					applications: [{ installmentId: id, amountApplied: 1 }]
				},
				{ permissions: [] }
			)
		).rejects.toBeInstanceOf(SettlementServiceError);
		expect(rpc).not.toHaveBeenCalled();
	});
	it('serializes applications for the settlement RPC', async () => {
		const rpc = vi.fn().mockResolvedValue({ data: id, error: null });
		await addPaymentToSettlement(
			{ rpc } as never,
			{
				settlementId: id,
				saleId: id,
				amount: 1,
				paymentMethod: 'cash',
				applications: [{ installmentId: id, amountApplied: 1 }]
			},
			{ requestId: 'r', permissions: ['payment.create'] }
		);
		expect(rpc).toHaveBeenCalledWith(
			'settlement_add_payment',
			expect.objectContaining({
				p_request_id: 'r',
				p_applications: [{ installment_id: id, amount_applied: 1 }]
			})
		);
	});
	it('maps a payment dated before the sale to a Spanish validation message', () => {
		expect(
			mapSettlementRpcError({
				code: '22023',
				message: 'payment date cannot be before the sale date'
			})
		).toMatchObject({
			kind: 'validation',
			message: 'La fecha del cobro no puede ser anterior a la fecha de la venta.'
		});
	});
	it.each([
		[
			'22023',
			'all cash movement payments must be attached together',
			'validation',
			/se incluye junto/
		],
		['22023', 'payment is not attachable', 'validation', /ya no se puede incluir/],
		['22023', 'cash movement collector does not match settlement', 'validation', /otro cobrador/],
		// The database raises it as 22023 (20270153).
		['22023', 'payment is not attached', 'validation', /ya no está en esta rendición/],
		['55000', 'settlement must be open', 'conflict', /ya no está abierta/],
		// SAN-218: after the cutover.
		[
			'55000',
			'legacy payments are disabled: register the money as a received movement',
			'conflict',
			/ya no se registran dentro de la rendición/
		]
	])(
		'«Incluir todo lo pendiente» never shows the English RPC text: %s %s',
		(code, message, kind, text) =>
			expect(mapSettlementRpcError({ code, message })).toMatchObject({
				kind,
				message: expect.stringMatching(text)
			})
	);
	it.each([
		[{ code: '42501' }, 'permission'],
		[{ code: 'P0002' }, 'not_found'],
		[{ code: '22023' }, 'validation'],
		[{ code: '55000' }, 'conflict'],
		[{ code: 'XX000' }, 'internal']
	] as const)('maps RPC errors', (error, kind) =>
		expect(mapSettlementRpcError(error)).toMatchObject({ kind })
	);
});

describe('settlement service review hardening (SAN-63)', () => {
	const ids = {
		settlementId: '00000000-0000-4000-8000-000000000001',
		saleId: '00000000-0000-4000-8000-000000000002',
		installmentId: '00000000-0000-4000-8000-000000000003'
	};
	const input = (amount: string | number) => ({
		settlementId: ids.settlementId,
		saleId: ids.saleId,
		amount,
		paymentMethod: 'cash' as const,
		applications: [{ installmentId: ids.installmentId, amountApplied: amount }]
	});

	it('fails closed when permissions could not be loaded', async () => {
		const rpc = vi.fn();
		await expect(
			addPaymentToSettlement({ rpc } as never, input(10), { permissions: null })
		).rejects.toMatchObject({ kind: 'internal' });
		expect(rpc).not.toHaveBeenCalled();
	});

	it('limits amounts to numeric(12,2)', () => {
		expect(addPaymentToSettlementSchema.safeParse(input('10.25')).success).toBe(true);
		expect(addPaymentToSettlementSchema.safeParse(input('10.255')).success).toBe(false);
		expect(addPaymentToSettlementSchema.safeParse(input('10000000000')).success).toBe(false);
	});

	it('maps restrict and guard raises to conflicts', () => {
		expect(mapSettlementRpcError({ code: '23001' }).kind).toBe('conflict');
		expect(mapSettlementRpcError({ code: 'P0001' }).kind).toBe('conflict');
	});
	// SAN-91 minimum testing contract: closeSettlement.
	describe('closeSettlement', () => {
		it('requires settlement.close and validates the id before any RPC', async () => {
			const rpc = vi.fn();
			await expect(
				closeSettlement(
					{ rpc } as never,
					{ settlementId: id },
					{ permissions: ['settlement.view'] }
				)
			).rejects.toMatchObject({ status: 403 });
			await expect(
				closeSettlement(
					{ rpc } as never,
					{ settlementId: 'bad' },
					{ permissions: ['settlement.close'] }
				)
			).rejects.toMatchObject({ status: 400 });
			expect(rpc).not.toHaveBeenCalled();
		});
		it('calls settlement_close with the request id', async () => {
			const rpc = vi.fn().mockResolvedValue({ data: null, error: null });
			await closeSettlement(
				{ rpc } as never,
				{ settlementId: id },
				{ permissions: ['settlement.close'], requestId: 'req-close' }
			);
			expect(rpc).toHaveBeenCalledWith('settlement_close', {
				p_settlement_id: id,
				p_request_id: 'req-close'
			});
		});
		it.each([
			[
				1,
				'Hay 1 cobro enviado por el cobrador sin procesar. Inclúyalo o rechácelo antes de cerrar la rendición.'
			],
			[
				3,
				'Hay 3 cobros enviados por el cobrador sin procesar. Inclúyalos o rechácelos antes de cerrar la rendición.'
			]
		])(
			'maps unprocessed collector payments (FF156, %i) to a Spanish 409 that says what to do',
			async (count, message) => {
				const rpc = vi.fn().mockResolvedValue({
					data: null,
					error: {
						code: 'FF156',
						message: `settlement has ${count} unprocessed collector payments`
					}
				});
				await expect(
					closeSettlement(
						{ rpc } as never,
						{ settlementId: id },
						{ permissions: ['settlement.close'] }
					)
				).rejects.toMatchObject({ status: 409, kind: 'conflict', message });
			}
		);
		it('still gives a clear message when the FF156 count cannot be read', () => {
			expect(mapSettlementRpcError({ code: 'FF156', message: 'x' })).toMatchObject({
				kind: 'conflict',
				message: expect.stringContaining('sin procesar')
			});
		});
		it('maps a settlement that can no longer be closed to a 409', async () => {
			const rpc = vi.fn().mockResolvedValue({
				data: null,
				error: { code: '55000', message: 'settlement has no pending payments' }
			});
			await expect(
				closeSettlement(
					{ rpc } as never,
					{ settlementId: id },
					{ permissions: ['settlement.close'] }
				)
			).rejects.toMatchObject({ status: 409 });
		});
	});
});
