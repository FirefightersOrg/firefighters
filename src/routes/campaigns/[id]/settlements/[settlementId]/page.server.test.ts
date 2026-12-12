import { todayInBuenosAires } from '$lib/domain/reports';
/* eslint-disable @typescript-eslint/no-explicit-any */
import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/repositories/settlements', () => ({
	getSettlement: vi.fn(),
	getSettlementTotals: vi.fn(),
	listSettlementPayments: vi.fn(),
	listCollectorPaymentCandidates: vi.fn(),
	listCollectorSubmittedPayments: vi.fn()
}));
vi.mock('$lib/server/services/settlements', async (o) => ({
	...(await o<any>()),
	addPaymentToSettlement: vi.fn(),
	removePaymentFromSettlement: vi.fn(),
	closeSettlement: vi.fn(),
	attachablePayments: vi.fn(async () => []),
	attachConfirmedPayments: vi.fn(),
	detachConfirmedPayment: vi.fn()
}));
vi.mock('$lib/server/services/collector-payments', async (o) => ({
	...(await o<any>()),
	attachCollectorPayment: vi.fn(),
	rejectCollectorPayment: vi.fn()
}));
vi.mock('$lib/server/services/payment-corrections', async (o) => ({
	...(await o<any>()),
	annulPayment: vi.fn(),
	correctPaymentMethod: vi.fn(),
	reassociateTransfer: vi.fn()
}));
vi.mock('$lib/server/services/sale-corrections', async (o) => ({
	...(await o<any>()),
	correctSettlement: vi.fn()
}));
import { actions, load } from './+page.server';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	getSettlement,
	getSettlementTotals,
	listCollectorPaymentCandidates,
	listCollectorSubmittedPayments,
	listSettlementPayments
} from '$lib/server/repositories/settlements';
import {
	addPaymentToSettlement,
	attachablePayments,
	attachConfirmedPayments,
	closeSettlement,
	detachConfirmedPayment,
	removePaymentFromSettlement,
	SettlementServiceError
} from '$lib/server/services/settlements';
import {
	attachCollectorPayment,
	rejectCollectorPayment
} from '$lib/server/services/collector-payments';
import {
	annulPayment,
	annulPaymentSchema,
	correctPaymentMethod,
	correctPaymentMethodSchema,
	reassociateTransfer,
	reassociateTransferSchema
} from '$lib/server/services/payment-corrections';
import { correctSettlement, correctSettlementSchema } from '$lib/server/services/sale-corrections';
import { CAMPAIGN_ID, makeLocals } from '../../../test-helpers';
const SETTLEMENT = 'd0000000-0000-0000-0000-000000000001',
	SALE = 'a0000000-0000-0000-0000-000000000001',
	INSTALLMENT = 'b0000000-0000-0000-0000-000000000001',
	url = `http://localhost/campaigns/${CAMPAIGN_ID}/settlements/${SETTLEMENT}`;
const totals = {
	totalCash: '1.00',
	totalTransfer: '2.00',
	totalAmount: '3.00',
	commissionAmount: '0.00',
	commissionPaidAmount: '0.00',
	netToFirefighters: '3.00',
	collectorCreditBalance: '0.00'
};
const settlement = (status = 'open') => ({
	id: SETTLEMENT,
	collectorId: 'c',
	status,
	totals,
	settlementNumber: 1,
	collectorName: 'Ana',
	openedAt: '2026-01-01',
	closedAt: null,
	notes: null
});
const run = async (
	action: keyof typeof actions,
	permissions: string[] | null,
	fields: Record<string, string> = {}
) => {
	const body = new FormData();
	Object.entries(fields).forEach(([k, v]) => body.append(k, v));
	return await actions[action]({
		locals: makeLocals({ permissions }),
		params: { id: CAMPAIGN_ID, settlementId: SETTLEMENT },
		url: new URL(url),
		request: new Request(url, { method: 'POST', body })
	} as never);
};
beforeEach(() => {
	vi.mocked(getCampaignById).mockResolvedValue({ data: { id: CAMPAIGN_ID }, error: null } as never);
	vi.mocked(getSettlement).mockResolvedValue({ data: settlement(), error: null } as never);
	vi.mocked(getSettlementTotals).mockResolvedValue({ data: totals, error: null } as never);
	vi.mocked(listSettlementPayments).mockResolvedValue({ data: [], error: null } as never);
	vi.mocked(listCollectorSubmittedPayments).mockResolvedValue({ data: [], error: null } as never);
	vi.mocked(listCollectorPaymentCandidates).mockResolvedValue({
		data: [{ id: INSTALLMENT, saleId: SALE, amount: '10.00' }],
		error: null
	} as never);
	for (const service of [
		annulPayment,
		correctPaymentMethod,
		reassociateTransfer,
		correctSettlement
	])
		vi.mocked(service).mockReset();
});
describe('settlement workspace', () => {
	it.each(['add', 'remove', 'close'] as const)(
		'returns 500 before authorization or work when permissions are unavailable: %s',
		async (action) => {
			expect(await run(action, null)).toMatchObject({
				status: 500,
				data: { form: action, message: 'No se pudieron cargar los permisos.' }
			});
			expect(getSettlement).not.toHaveBeenCalled();
			expect(addPaymentToSettlement).not.toHaveBeenCalled();
			expect(removePaymentFromSettlement).not.toHaveBeenCalled();
			expect(closeSettlement).not.toHaveBeenCalled();
		}
	);
	it('validates the remaining installment balance rather than the original amount', async () => {
		vi.mocked(listCollectorPaymentCandidates).mockResolvedValueOnce({
			data: [{ id: INSTALLMENT, saleId: SALE, amount: '2.50' }],
			error: null
		} as never);
		expect(
			await run('add', ['campaign.view', 'settlement.update_open', 'payment.create'], {
				saleId: SALE,
				installmentId: INSTALLMENT,
				[`amount-${INSTALLMENT}`]: '2,51',
				paymentMethod: 'cash'
			})
		).toMatchObject({
			status: 400,
			data: {
				errors: {
					[`amount-${INSTALLMENT}`]: ['El importe no puede superar el saldo de la cuota.']
				}
			}
		});
		expect(addPaymentToSettlement).not.toHaveBeenCalled();
	});
	it('counts removal reasons in Unicode code points at the database limit', async () => {
		const permissions = ['campaign.view', 'settlement.update_open'];
		expect(
			await run('remove', permissions, {
				paymentId: SETTLEMENT,
				reason: '😀'.repeat(1000)
			})
		).toMatchObject({ success: true });
		expect(removePaymentFromSettlement).toHaveBeenCalledTimes(1);
		expect(
			await run('remove', permissions, {
				paymentId: SETTLEMENT,
				reason: '😀'.repeat(1001)
			})
		).toMatchObject({ status: 400 });
		expect(removePaymentFromSettlement).toHaveBeenCalledTimes(1);
	});
	it('returns 404 for malformed and missing settlements', async () => {
		await expect(
			load({
				locals: makeLocals({ permissions: ['campaign.view', 'settlement.view'] }),
				params: { id: CAMPAIGN_ID, settlementId: 'bad' },
				url: new URL(url)
			} as never)
		).rejects.toMatchObject({ status: 404 });
		vi.mocked(getSettlement).mockResolvedValueOnce({ data: null, error: null } as never);
		await expect(
			load({
				locals: makeLocals({ permissions: ['campaign.view', 'settlement.view'] }),
				params: { id: CAMPAIGN_ID, settlementId: SETTLEMENT },
				url: new URL(url)
			} as never)
		).rejects.toMatchObject({ status: 404 });
	});
	it('uses RPC totals while open and stored totals plus live balance while closed', async () => {
		await load({
			locals: makeLocals({ permissions: ['campaign.view', 'settlement.view'] }),
			params: { id: CAMPAIGN_ID, settlementId: SETTLEMENT },
			url: new URL(url)
		} as never);
		expect(getSettlementTotals).toHaveBeenCalled();
		vi.mocked(getSettlement).mockResolvedValueOnce({
			data: settlement('closed'),
			error: null
		} as never);
		const out: any = await load({
			locals: makeLocals({ permissions: ['campaign.view', 'settlement.view'] }),
			params: { id: CAMPAIGN_ID, settlementId: SETTLEMENT },
			url: new URL(url)
		} as never);
		expect(out.totals).toEqual(totals);
		expect(getSettlementTotals).toHaveBeenCalledTimes(2);
	});
	it('denies each action without its permission', async () => {
		expect(await run('add', ['campaign.view'])).toMatchObject({ status: 403 });
		expect(await run('remove', ['campaign.view'])).toMatchObject({ status: 403 });
		expect(await run('close', ['campaign.view'])).toMatchObject({ status: 403 });
	});
	it.each([
		'annulPayment',
		'correctPaymentMethod',
		'reassociateTransfer',
		'correctSettlement'
	] as const)('%s fails closed at 500 and denies at 403 before service work', async (action) => {
		expect(await run(action, null)).toMatchObject({ status: 500 });
		expect(await run(action, ['campaign.view'])).toMatchObject({ status: 403 });
		expect(annulPayment).not.toHaveBeenCalled();
		expect(correctPaymentMethod).not.toHaveBeenCalled();
		expect(reassociateTransfer).not.toHaveBeenCalled();
		expect(correctSettlement).not.toHaveBeenCalled();
	});
	it.each([
		['annulPayment', annulPayment, annulPaymentSchema, { paymentId: SETTLEMENT, reason: 'Reason' }],
		[
			'correctPaymentMethod',
			correctPaymentMethod,
			correctPaymentMethodSchema,
			{ paymentId: SETTLEMENT, newMethod: 'transfer', reason: 'Reason' }
		],
		[
			'reassociateTransfer',
			reassociateTransfer,
			reassociateTransferSchema,
			{
				paymentId: SETTLEMENT,
				newSaleId: SALE,
				installmentId: INSTALLMENT,
				amountApplied: '3.00',
				reason: 'Reason'
			}
		],
		[
			'correctSettlement',
			correctSettlement,
			correctSettlementSchema,
			{ commissionDelta: '1.00', cashRetainedDelta: '0.00', reason: 'Reason' }
		]
	] as const)(
		'%s validates, maps 400/404/409, and succeeds',
		async (action, service, schema, valid) => {
			vi.mocked(service).mockImplementation(async (_client, input) => {
				const parsed = schema.safeParse(input);
				if (!parsed.success) throw new SettlementServiceError('validation', 'Corrección inválida.');
				return null;
			});
			const permission =
				action === 'correctSettlement'
					? ['campaign.view', 'settlement.correct']
					: ['campaign.view', 'payment.annul'];
			for (const fields of [
				{ ...valid, reason: '' },
				{ ...valid, reason: '😀'.repeat(1001) },
				action === 'correctSettlement'
					? { ...valid, commissionDelta: 'bad' }
					: { ...valid, paymentId: 'bad' }
			])
				expect(await run(action, permission, fields)).toMatchObject({ status: 400 });
			for (const [kind, status] of [
				['conflict', 409],
				['validation', 400],
				['not_found', 404]
			] as const) {
				vi.mocked(service).mockRejectedValueOnce(new SettlementServiceError(kind, kind));
				expect(await run(action, permission, valid)).toMatchObject({ status });
			}
			vi.mocked(service).mockResolvedValueOnce(null);
			expect(await run(action, permission, valid)).toMatchObject({ success: true });
		}
	);
	it.each(['annulPayment', 'correctPaymentMethod', 'reassociateTransfer'] as const)(
		'%s rejects a settlement outside the route campaign before service work',
		async (action) => {
			vi.mocked(getSettlement).mockResolvedValueOnce({ data: null, error: null } as never);
			const fields: Record<string, string> =
				action === 'annulPayment'
					? { paymentId: SETTLEMENT, reason: 'Reason' }
					: action === 'correctPaymentMethod'
						? { paymentId: SETTLEMENT, newMethod: 'transfer', reason: 'Reason' }
						: {
								paymentId: SETTLEMENT,
								newSaleId: SALE,
								installmentId: INSTALLMENT,
								amountApplied: '3.00',
								reason: 'Reason'
							};
			expect(await run(action, ['campaign.view', 'payment.annul'], fields)).toMatchObject({
				status: 404
			});
			expect(annulPayment).not.toHaveBeenCalled();
			expect(correctPaymentMethod).not.toHaveBeenCalled();
			expect(reassociateTransfer).not.toHaveBeenCalled();
		}
	);
	it('preserves the moved-payment guard message', async () => {
		vi.mocked(correctPaymentMethod).mockRejectedValueOnce(
			new SettlementServiceError(
				'conflict',
				'La venta de este pago fue reasignada a otro cobrador. Primero hay que devolver la venta al cobrador original para anular o corregir el pago.'
			)
		);
		expect(
			await run('correctPaymentMethod', ['campaign.view', 'payment.annul'], {
				paymentId: SETTLEMENT,
				newMethod: 'transfer',
				reason: 'Reason'
			})
		).toMatchObject({
			status: 409,
			data: {
				message:
					'La venta de este pago fue reasignada a otro cobrador. Primero hay que devolver la venta al cobrador original para anular o corregir el pago.'
			}
		});
	});
	it('requires payment.create in addition to settlement.update_open for adds', async () => {
		expect(await run('add', ['campaign.view', 'settlement.update_open'])).toMatchObject({
			status: 403
		});
	});
	it('validates adds and sums cents exactly', async () => {
		const p = ['campaign.view', 'settlement.update_open', 'payment.create'];
		expect(await run('add', p, { saleId: SALE, paymentMethod: 'cash' })).toMatchObject({
			status: 400
		});
		expect(
			await run('add', p, {
				saleId: SALE,
				installmentId: INSTALLMENT,
				[`amount-${INSTALLMENT}`]: 'no',
				paymentMethod: 'cash'
			})
		).toMatchObject({ status: 400 });
		expect(
			await run('add', p, {
				saleId: SALE,
				installmentId: INSTALLMENT,
				[`amount-${INSTALLMENT}`]: '11',
				paymentMethod: 'cash'
			})
		).toMatchObject({ status: 400 });
		expect(
			await run('add', p, {
				saleId: SALE,
				installmentId: INSTALLMENT,
				[`amount-${INSTALLMENT}`]: '1',
				paymentMethod: 'wire'
			})
		).toMatchObject({ status: 400 });
		await run('add', p, {
			saleId: SALE,
			installmentId: INSTALLMENT,
			[`amount-${INSTALLMENT}`]: '0,10',
			paymentMethod: 'cash'
		});
		expect(addPaymentToSettlement).toHaveBeenCalledWith(
			expect.anything(),
			expect.objectContaining({ amount: '0.10', paymentDate: todayInBuenosAires() }),
			expect.anything()
		);
	});
	it.each(['2020-01-15', '2999-01-01', '2026-02-30'])(
		'validates payment date %s',
		async (paymentDate) => {
			const result = await run(
				'add',
				['campaign.view', 'settlement.update_open', 'payment.create'],
				{
					saleId: SALE,
					installmentId: INSTALLMENT,
					[`amount-${INSTALLMENT}`]: '1',
					paymentMethod: 'cash',
					paymentDate
				}
			);
			if (paymentDate === '2020-01-15')
				expect(addPaymentToSettlement).toHaveBeenCalledWith(
					expect.anything(),
					expect.objectContaining({ paymentDate }),
					expect.anything()
				);
			else {
				expect(result).toMatchObject({ status: 400, data: { values: { paymentDate } } });
				expect(addPaymentToSettlement).not.toHaveBeenCalled();
			}
		}
	);
	it('validates removal and maps service errors', async () => {
		expect(
			await run('remove', ['campaign.view', 'settlement.update_open'], { paymentId: SETTLEMENT })
		).toMatchObject({ status: 400 });
		expect(
			await run('remove', ['campaign.view', 'settlement.update_open'], {
				paymentId: SETTLEMENT,
				reason: 'x'.repeat(2001)
			})
		).toMatchObject({ status: 400 });
		vi.mocked(removePaymentFromSettlement).mockRejectedValueOnce(
			new SettlementServiceError('conflict', 'No.')
		);
		expect(
			await run('remove', ['campaign.view', 'settlement.update_open'], {
				paymentId: SETTLEMENT,
				reason: 'why'
			})
		).toMatchObject({ status: 409 });
		vi.mocked(closeSettlement).mockRejectedValueOnce(new SettlementServiceError('conflict', 'No.'));
		expect(await run('close', ['campaign.view', 'settlement.close'])).toMatchObject({
			status: 409
		});
	});
	it('maps add service errors', async () => {
		vi.mocked(addPaymentToSettlement).mockRejectedValueOnce(
			new SettlementServiceError('conflict', 'No.')
		);
		expect(
			await run('add', ['campaign.view', 'settlement.update_open', 'payment.create'], {
				saleId: SALE,
				installmentId: INSTALLMENT,
				[`amount-${INSTALLMENT}`]: '1',
				paymentMethod: 'cash'
			})
		).toMatchObject({ status: 409 });
	});
});

describe('collector submissions (SAN-147)', () => {
	const PAYMENT = 'e0000000-0000-0000-0000-000000000001';
	const VIEWER = ['campaign.view'];
	const REVIEW = [...VIEWER, 'settlement.update_open', 'payment.create'];
	beforeEach(() => {
		vi.mocked(attachCollectorPayment).mockReset();
		vi.mocked(rejectCollectorPayment).mockReset();
	});
	it('loads the drafts only while the settlement is open and flags who can review', async () => {
		vi.mocked(listCollectorSubmittedPayments).mockResolvedValue({
			data: [{ id: PAYMENT }],
			error: null
		} as never);
		const data = (await load({
			locals: makeLocals({ permissions: ['settlement.view', ...REVIEW] }),
			params: { id: CAMPAIGN_ID, settlementId: SETTLEMENT },
			url: new URL(url)
		} as never)) as any;
		expect(data.submitted).toEqual([{ id: PAYMENT }]);
		expect(data.can.reviewSubmitted).toBe(true);
		expect(vi.mocked(listCollectorSubmittedPayments)).toHaveBeenCalledWith(
			expect.anything(),
			CAMPAIGN_ID,
			'c'
		);
	});
	it('includes a draft in this settlement', async () => {
		vi.mocked(attachCollectorPayment).mockResolvedValue(undefined as never);
		const result = (await run('includeSubmitted', REVIEW, { paymentId: PAYMENT })) as any;
		expect(result.success).toBe(true);
		expect(vi.mocked(attachCollectorPayment)).toHaveBeenCalledWith(
			expect.anything(),
			{ settlementId: SETTLEMENT, paymentId: PAYMENT },
			expect.objectContaining({ permissions: REVIEW })
		);
	});
	it('requires both settlement.update_open and payment.create', async () => {
		for (const permissions of [
			[...VIEWER, 'settlement.update_open'],
			[...VIEWER, 'payment.create'],
			[...VIEWER, 'settlement.view']
		]) {
			expect(
				(await run('includeSubmitted', permissions, { paymentId: PAYMENT })) as any
			).toMatchObject({ status: 403 });
			expect(
				(await run('rejectSubmitted', permissions, { paymentId: PAYMENT, reason: 'x' })) as any
			).toMatchObject({ status: 403 });
		}
		expect(attachCollectorPayment).not.toHaveBeenCalled();
		expect(rejectCollectorPayment).not.toHaveBeenCalled();
	});
	it('rejects with a mandatory reason, shown back to the operator when missing', async () => {
		const missing = (await run('rejectSubmitted', REVIEW, {
			paymentId: PAYMENT,
			reason: '  '
		})) as any;
		expect(missing.status).toBe(400);
		expect(missing.data.errors.reason).toBeTruthy();
		expect(rejectCollectorPayment).not.toHaveBeenCalled();
		vi.mocked(rejectCollectorPayment).mockResolvedValue(undefined as never);
		const ok = (await run('rejectSubmitted', REVIEW, {
			paymentId: PAYMENT,
			reason: 'No llegó'
		})) as any;
		expect(ok.success).toBe(true);
		expect(vi.mocked(rejectCollectorPayment)).toHaveBeenCalledWith(
			expect.anything(),
			{ paymentId: PAYMENT, reason: 'No llegó' },
			expect.anything()
		);
	});
	it('maps service failures without leaking internals', async () => {
		vi.mocked(attachCollectorPayment).mockRejectedValue(
			new SettlementServiceError('conflict', 'La rendición ya no está abierta.')
		);
		expect((await run('includeSubmitted', REVIEW, { paymentId: PAYMENT })) as any).toMatchObject({
			status: 409,
			data: { message: 'La rendición ya no está abierta.' }
		});
	});
});

describe('«Incluir todo lo pendiente» (S1-13)', () => {
	const P1 = 'e0000000-0000-0000-0000-000000000011';
	const P2 = 'e0000000-0000-0000-0000-000000000012';
	const VIEWER = ['campaign.view'];
	const ATTACH = [...VIEWER, 'settlement.view', 'settlement.update_open', 'payment.create'];
	const loadWith = async (permissions: string[]) =>
		(await load({
			locals: makeLocals({ permissions }),
			params: { id: CAMPAIGN_ID, settlementId: SETTLEMENT },
			url: new URL(url)
		} as never)) as any;
	beforeEach(() => {
		vi.mocked(getCampaignById).mockResolvedValue({
			data: { id: CAMPAIGN_ID, numberDigits: 4 },
			error: null
		} as never);
		vi.mocked(attachablePayments).mockReset();
		vi.mocked(attachConfirmedPayments).mockReset();
		vi.mocked(detachConfirmedPayment).mockReset();
	});

	it('offers the confirmed payments with no settlement, with bond, age and estimated commission', async () => {
		vi.mocked(attachablePayments).mockResolvedValue([
			{
				payment_id: P1,
				sale_id: SALE,
				bond_number: 68,
				method: 'cash',
				amount: 15000,
				payment_date: '2026-12-01',
				paid_at: '2026-12-01T03:00:00Z',
				confirmed_at: '2026-12-02T12:00:00Z',
				operation_number: null,
				age_days: 11,
				estimated_commission: 1500.5,
				received_movement_id: 'm1'
			}
		] as never);
		const data = await loadWith(ATTACH);
		expect(data.can.attach).toBe(true);
		expect(data.pendingConfirmed).toEqual([
			{
				id: P1,
				saleId: SALE,
				bond: '0068',
				method: 'cash',
				amount: '15000.00',
				date: '2026-12-01',
				ageDays: 11,
				commission: '1500.50',
				operationNumber: null,
				movementId: 'm1'
			}
		]);
	});

	it('reads nothing without every permission the inclusion needs, or once the settlement is closed', async () => {
		for (const permissions of [
			[...VIEWER, 'settlement.view', 'settlement.update_open'],
			[...VIEWER, 'settlement.update_open', 'payment.create']
		]) {
			const data = await loadWith(permissions);
			expect(data.can.attach).toBe(false);
			expect(data.pendingConfirmed).toEqual([]);
		}
		vi.mocked(getSettlement).mockResolvedValueOnce({
			data: settlement('closed'),
			error: null
		} as never);
		expect((await loadWith(ATTACH)).pendingConfirmed).toEqual([]);
		expect(attachablePayments).not.toHaveBeenCalled();
	});

	it('includes every checked payment in one call', async () => {
		vi.mocked(attachConfirmedPayments).mockResolvedValue({
			settlement_id: SETTLEMENT,
			payment_ids: [P1, P2]
		});
		const body = new FormData();
		body.append('paymentId', P1);
		body.append('paymentId', P2);
		const result = (await actions.attachConfirmed({
			locals: makeLocals({ permissions: ATTACH }),
			params: { id: CAMPAIGN_ID, settlementId: SETTLEMENT },
			url: new URL(url),
			request: new Request(url, { method: 'POST', body })
		} as never)) as any;
		expect(result).toMatchObject({
			success: true,
			message: 'Se incluyeron 2 pagos en la rendición.'
		});
		expect(attachConfirmedPayments).toHaveBeenCalledWith(
			expect.anything(),
			SETTLEMENT,
			[P1, P2],
			expect.objectContaining({ permissions: ATTACH })
		);
	});

	it('refuses nothing checked, a malformed id and a missing permission before the service', async () => {
		expect(await run('attachConfirmed', ATTACH)).toMatchObject({
			status: 400,
			data: { message: 'Marcar al menos un pago para incluir.' }
		});
		expect(await run('attachConfirmed', ATTACH, { paymentId: 'x' })).toMatchObject({
			status: 400
		});
		expect(
			await run('attachConfirmed', [...VIEWER, 'settlement.update_open'], { paymentId: P1 })
		).toMatchObject({ status: 403 });
		expect(attachConfirmedPayments).not.toHaveBeenCalled();
	});

	it('returns the service error to the form', async () => {
		vi.mocked(attachConfirmedPayments).mockRejectedValue(
			new SettlementServiceError('conflict', 'La rendición ya no está abierta.')
		);
		expect(await run('attachConfirmed', ATTACH, { paymentId: P1 })).toMatchObject({
			status: 409,
			data: { form: 'attachConfirmed', message: 'La rendición ya no está abierta.' }
		});
	});

	it('takes a confirmed payment out with its reason', async () => {
		vi.mocked(detachConfirmedPayment).mockResolvedValue({
			settlement_id: SETTLEMENT,
			payment_ids: [P1]
		});
		const result = (await run('detachConfirmed', [...VIEWER, 'settlement.update_open'], {
			paymentId: P1,
			reason: 'No lo entregó'
		})) as any;
		expect(result.success).toBe(true);
		expect(detachConfirmedPayment).toHaveBeenCalledWith(
			expect.anything(),
			SETTLEMENT,
			P1,
			'No lo entregó',
			expect.anything()
		);
		expect(
			await run('detachConfirmed', [...VIEWER, 'settlement.update_open'], { paymentId: P1 })
		).toMatchObject({ status: 400, data: { errors: { reason: expect.any(Array) } } });
		expect(await run('detachConfirmed', VIEWER, { paymentId: P1, reason: 'x' })).toMatchObject({
			status: 403
		});
	});
});
