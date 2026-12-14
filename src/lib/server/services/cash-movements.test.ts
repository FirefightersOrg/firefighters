import { describe, expect, it, vi } from 'vitest';
import {
	cashInCustody,
	eligibilityDateChanges,
	mapCashMovementError,
	myCashInCustody,
	overridePaymentEligibilityDate,
	rejectDeclaredCash
} from './cash-movements';
const ID = '11111111-1111-4111-8111-111111111111';
const context = (permissions: string[] | null | undefined) => ({
	requestId: '209-test',
	permissions
});
const input = { paymentId: ID, newDate: '2026-12-01', reason: '  Registro tardío  ' };
function client(error: { code: string; message?: string } | null = null) {
	const result = { data: [], count: 1101, error };
	const range = vi.fn(async () => result);
	const order = vi.fn();
	order.mockReturnValue({ order, range });
	const rpc = vi.fn().mockReturnValue(Object.assign(Promise.resolve(result), { order }));
	return { rpc, order, range, db: { rpc } as never };
}
describe('cash movement services', () => {
	it.each([
		['42501', 403],
		['P0002', 404],
		['22023', 400],
		['23514', 400],
		['55000', 409],
		['FF156', 409],
		['23001', 409],
		['23505', 409],
		['XX000', 500]
	])('maps SQLSTATE %s explicitly', (code, status) => {
		expect(mapCashMovementError({ code }).status).toBe(status);
	});
	it('sends a trimmed reason and request id to the audited override', async () => {
		const c = client();
		await overridePaymentEligibilityDate(
			c.db,
			input,
			context(['movement.override_eligibility_date'])
		);
		expect(c.rpc).toHaveBeenCalledWith('payment_override_eligibility_date', {
			p_payment_id: ID,
			p_new_date: '2026-12-01',
			p_reason: 'Registro tardío',
			p_request_id: '209-test'
		});
	});
	it.each([
		[
			'22023',
			'eligibility date must be between declaration and registration',
			400,
			'La fecha tiene que estar entre el día declarado y el día en que se registró el cobro.'
		],
		[
			'55000',
			'an affected draw has a frozen roster',
			409,
			'Un sorteo afectado ya tiene el padrón congelado: la fecha no se puede cambiar. Si hace falta, corregir el pago.'
		],
		[
			'42501',
			'permission denied: only an admin can override cash in a closed settlement',
			403,
			'Con la rendición cerrada, solo un administrador puede cambiar esta fecha.'
		],
		[
			'55000',
			'only confirmed collector cash has an eligibility override',
			409,
			'Solo se puede cambiar la fecha del efectivo de un cobrador ya confirmado.'
		]
	])('S1-14: says the override refusal %s «%s» precisely', async (code, message, status, text) => {
		const c = client({ code, message });
		await expect(
			overridePaymentEligibilityDate(c.db, input, context(['movement.override_eligibility_date']))
		).rejects.toMatchObject({ status, message: text });
	});
	it('rejects invalid dates and reasons in Unicode code points before calling SQL', async () => {
		const c = client();
		for (const patch of [
			{ reason: ' ' },
			{ reason: '😀'.repeat(1001) },
			{ newDate: 'ayer' },
			{ paymentId: 'bad' }
		]) {
			await expect(
				overridePaymentEligibilityDate(
					c.db,
					{ ...input, ...patch },
					context(['movement.override_eligibility_date'])
				)
			).rejects.toMatchObject({ status: 400 });
		}
		expect(c.rpc).not.toHaveBeenCalled();
		await overridePaymentEligibilityDate(
			c.db,
			{ ...input, reason: '😀'.repeat(1000) },
			context(['movement.override_eligibility_date'])
		);
	});
	it('every read and write fails closed without permissions and denies insufficient ones before SQL', async () => {
		const c = client();
		const calls = [
			(ctx: ReturnType<typeof context>) => overridePaymentEligibilityDate(c.db, input, ctx),
			(ctx: ReturnType<typeof context>) =>
				rejectDeclaredCash(c.db, { movementId: ID, reason: 'Motivo' }, ctx),
			(ctx: ReturnType<typeof context>) => myCashInCustody(c.db, 1, ctx),
			(ctx: ReturnType<typeof context>) =>
				cashInCustody(c.db, { campaignId: null, collectorId: null, page: 1 }, ctx),
			(ctx: ReturnType<typeof context>) => eligibilityDateChanges(c.db, null, 1, ctx)
		];
		for (const call of calls) {
			for (const permissions of [null, undefined])
				await expect(call(context(permissions))).rejects.toMatchObject({ status: 500 });
			await expect(call(context([]))).rejects.toMatchObject({ status: 403 });
		}
		expect(c.rpc).not.toHaveBeenCalled();
	});
	it('paginates beyond PostgREST 1000 rows with stable ordering and exact total', async () => {
		const c = client();
		expect(await eligibilityDateChanges(c.db, ID, 11, context(['movement.view']))).toMatchObject({
			total: 1101,
			page: 11,
			pageSize: 100
		});
		expect(c.rpc).toHaveBeenCalledWith(
			'payment_eligibility_date_changes',
			{ p_campaign_id: ID },
			{ count: 'exact' }
		);
		expect(c.range).toHaveBeenCalledWith(1000, 1099);
		expect(c.order.mock.calls).toEqual([['changed_at', { ascending: false }], ['change_id']]);
	});
	it('reads own and staff custody pages with filters and deterministic ordering', async () => {
		const c = client();
		await myCashInCustody(c.db, 2, context(['movement.view_own']));
		await cashInCustody(
			c.db,
			{ campaignId: ID, collectorId: ID, page: 3 },
			context(['movement.view'])
		);
		expect(c.range.mock.calls).toEqual([
			[100, 199],
			[200, 299]
		]);
		expect(c.rpc).toHaveBeenCalledWith(
			'movement_cash_in_custody',
			{ p_campaign_id: ID, p_collector_id: ID },
			{ count: 'exact' }
		);
	});
	it('rejects invalid pagination and filters before SQL', async () => {
		const c = client();
		await expect(myCashInCustody(c.db, 0, context(['movement.view_own']))).rejects.toMatchObject({
			status: 400
		});
		await expect(
			cashInCustody(
				c.db,
				{ campaignId: 'bad', collectorId: null, page: 1 },
				context(['movement.view'])
			)
		).rejects.toMatchObject({ status: 400 });
		expect(c.rpc).not.toHaveBeenCalled();
	});
	it('uses the existing disposition for atomic cash rejection', async () => {
		const c = client();
		await rejectDeclaredCash(
			c.db,
			{ movementId: ID, reason: '  No entregado  ' },
			context(['movement.reject'])
		);
		expect(c.rpc).toHaveBeenCalledWith('movement_dispose', {
			p_movement_id: ID,
			p_kind: 'not_applicable',
			p_amount: null,
			p_reason: 'No entregado',
			p_refund_reference: null,
			p_request_id: '209-test'
		});
	});
	it('maps RPC and read errors, including frozen rosters, and catches transport failures', async () => {
		const c = client({ code: '55000' });
		await expect(
			overridePaymentEligibilityDate(c.db, input, context(['movement.override_eligibility_date']))
		).rejects.toMatchObject({ status: 409 });
		await expect(myCashInCustody(c.db, 1, context(['movement.view_own']))).rejects.toMatchObject({
			status: 409
		});
		c.rpc.mockRejectedValueOnce(new Error('network'));
		await expect(
			rejectDeclaredCash(c.db, { movementId: ID, reason: 'Motivo' }, context(['movement.reject']))
		).rejects.toMatchObject({ status: 500 });
	});
});
