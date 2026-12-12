import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/services/movements', async (original) => {
	const real = await original<typeof import('$lib/server/services/movements')>();
	return {
		...real,
		readMovement: vi.fn(),
		lookupSale: vi.fn(),
		allocateMovement: vi.fn(),
		confirmMovement: vi.fn(),
		releaseAllocation: vi.fn(),
		disposeMovement: vi.fn(),
		clearReview: vi.fn(),
		resolveClaims: vi.fn()
	};
});
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	allocateMovement,
	releaseAllocation,
	confirmMovement,
	disposeMovement,
	lookupSale,
	MovementServiceError,
	readMovement
} from '$lib/server/services/movements';
import { actions, load } from './+page.server';

const campaign = 'a0000000-0000-4000-8000-000000000001';
const movement = 'a0000000-0000-4000-8000-000000000002';
const sale = 'a0000000-0000-4000-8000-000000000003';
const installment = 'a0000000-0000-4000-8000-000000000004';
const maybeSingle = vi.fn();
const chain = { select: vi.fn().mockReturnThis(), eq: vi.fn().mockReturnThis(), maybeSingle };
const from = vi.fn(() => chain);
const detail = (campaignId: string | null = campaign) => ({
	movement: { id: movement, campaign_id: campaignId, status: 'unidentified' },
	allocations: [],
	claims: [],
	payer_visible: false,
	payer: null
});
function event(
	permissions: readonly string[] | null = [
		'campaign.view',
		'movement.view',
		'movement.identify',
		'movement.confirm'
	],
	query = '',
	form: Record<string, string | string[]> = {}
) {
	const body = new FormData();
	for (const [key, value] of Object.entries(form))
		for (const v of Array.isArray(value) ? value : [value]) body.append(key, v);
	return {
		locals: {
			supabase: { from },
			user: { id: 'u' },
			profile: { id: 'p', status: 'active' },
			permissions,
			requestId: 'req-213'
		},
		params: { id: campaign, movementId: movement },
		url: new URL(`http://localhost/campaigns/${campaign}/movimientos/${movement}${query}`),
		request: new Request('http://localhost', { method: 'POST', body })
	} as never;
}
beforeEach(() => {
	vi.clearAllMocks();
	vi.mocked(getCampaignById).mockResolvedValue({
		data: { id: campaign, name: 'C' },
		error: null
	} as never);
	vi.mocked(readMovement).mockResolvedValue(detail() as never);
	maybeSingle.mockResolvedValue({ data: { id: sale }, error: null });
});

describe('movement detail route', () => {
	it.each([null, ['campaign.view']])(
		'denies load and actions without movement.view: %s',
		async (p) => {
			for (const fn of [load, actions.confirm, actions.allocate])
				await expect(fn!(event(p))).rejects.toMatchObject({ status: p === null ? 500 : 403 });
			expect(readMovement).not.toHaveBeenCalled();
		}
	);

	it('hides a movement that belongs to another campaign', async () => {
		vi.mocked(readMovement).mockResolvedValue(
			detail('a0000000-0000-4000-8000-00000000ffff') as never
		);
		await expect(load(event())).rejects.toMatchObject({ status: 404 });
		await expect(actions.confirm!(event())).rejects.toMatchObject({ status: 404 });
		expect(confirmMovement).not.toHaveBeenCalled();
	});

	it('shows a movement with no campaign yet and looks the bond up from the query string', async () => {
		vi.mocked(readMovement).mockResolvedValue(detail(null) as never);
		vi.mocked(lookupSale).mockResolvedValue(null);
		const data = await load(event(undefined, '?bono=77'));
		expect(lookupSale).toHaveBeenCalledWith(expect.anything(), campaign, '77', expect.anything());
		expect(data).toMatchObject({
			lookup: { bond: '77', sale: null, error: null },
			can: { identify: true }
		});
	});

	it('does not look up without movement.identify', async () => {
		await load(event(['campaign.view', 'movement.view'], '?bono=77'));
		expect(lookupSale).not.toHaveBeenCalled();
	});

	it('refuses to allocate to a sale outside the campaign before the write', async () => {
		maybeSingle.mockResolvedValue({ data: null, error: null });
		const result = await actions.allocate!(
			event(undefined, '', { _action: 'allocate', saleId: sale, installmentId: installment })
		);
		expect(result).toMatchObject({ status: 404, data: { message: 'Venta no encontrada.' } });
		expect(allocateMovement).not.toHaveBeenCalled();
	});

	it('allocates only the installments with an amount', async () => {
		const other = 'a0000000-0000-4000-8000-000000000005';
		await actions.allocate!(
			event(undefined, '', {
				_action: 'allocate',
				saleId: sale,
				installmentId: [installment, other],
				[`amount-${installment}`]: '50',
				[`amount-${other}`]: ''
			})
		);
		expect(allocateMovement).toHaveBeenCalledWith(
			expect.anything(),
			{ movementId: movement, saleId: sale, items: [{ installmentId: installment, amount: '50' }] },
			expect.objectContaining({ requestId: 'req-213' })
		);
	});

	it('refuses a new allocation to a sale that already has a confirmed payment from this movement', async () => {
		vi.mocked(readMovement).mockResolvedValue({
			...detail(),
			allocations: [{ id: 'x', status: 'applied', sale_id: sale }]
		} as never);
		const result = await actions.allocate!(
			event(undefined, '', {
				_action: 'allocate',
				saleId: sale,
				installmentId: installment,
				[`amount-${installment}`]: '10'
			})
		);
		expect(result).toMatchObject({
			status: 400,
			data: { message: expect.stringContaining('ya tiene un pago') }
		});
		expect(allocateMovement).not.toHaveBeenCalled();
	});

	it('rejects a cash declaration whole: no amount goes to the service', async () => {
		await actions.dispose!(
			event(undefined, '', { _action: 'dispose', kind: 'not_applicable', reason: 'No entregado' })
		);
		expect(disposeMovement).toHaveBeenCalledWith(
			expect.anything(),
			expect.objectContaining({
				kind: 'not_applicable',
				amount: undefined,
				reason: 'No entregado'
			}),
			expect.anything()
		);
	});

	it('returns service errors to the form with the action name', async () => {
		vi.mocked(confirmMovement).mockRejectedValue(
			new MovementServiceError('validation', 'El movimiento no se puede confirmar.')
		);
		expect(await actions.confirm!(event(undefined, '', { _action: 'confirm' }))).toMatchObject({
			status: 400,
			data: { success: false, action: 'confirm', message: 'El movimiento no se puede confirmar.' }
		});
	});

	it('confirms and says how many payments were created', async () => {
		vi.mocked(confirmMovement).mockResolvedValue({ status: 'confirmed', paymentIds: ['a', 'b'] });
		expect(await actions.confirm!(event())).toMatchObject({
			success: true,
			message: expect.stringContaining('2 pagos')
		});
	});

	it('releases only a proposal of this movement', async () => {
		const own = 'a0000000-0000-4000-8000-0000000000a1';
		vi.mocked(readMovement).mockResolvedValue({
			...detail(),
			allocations: [{ id: own, status: 'proposed' }]
		} as never);
		const foreign = await actions.release!(
			event(undefined, '', { _action: 'release', allocationId: installment, reason: 'x' })
		);
		expect(foreign).toMatchObject({ status: 404 });
		expect(releaseAllocation).not.toHaveBeenCalled();
		await actions.release!(
			event(undefined, '', { _action: 'release', allocationId: own, reason: 'x' })
		);
		expect(releaseAllocation).toHaveBeenCalledWith(
			expect.anything(),
			{ allocationId: own, reason: 'x' },
			expect.anything()
		);
	});
});
