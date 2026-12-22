/* eslint-disable @typescript-eslint/no-explicit-any */
import { beforeEach, describe, expect, it, vi } from 'vitest';
vi.mock('$lib/server/repositories/campaigns', () => ({ getCampaignById: vi.fn() }));
vi.mock('$lib/server/repositories/draws', () => ({
	getDraw: vi.fn(),
	getCurrentDrawRoster: vi.fn(),
	getDrawRosterStaleness: vi.fn(),
	getDrawLateReportedPayments: vi.fn(),
	rosterHasLegacyExtras: vi.fn()
}));
vi.mock('$lib/server/repositories/prizes', () => ({ listDrawPrizes: vi.fn() }));
vi.mock('$lib/server/services/draws', async (original) => ({
	...(await original<any>()),
	updateDraw: vi.fn(),
	annulDraw: vi.fn(),
	completeDraw: vi.fn()
}));
vi.mock('$lib/server/services/draw-rosters', async (original) => ({
	...(await original<any>()),
	generateDrawRoster: vi.fn(),
	freezeDrawRoster: vi.fn()
}));
import { actions, load } from './+page.server';
import { getCampaignById } from '$lib/server/repositories/campaigns';
import {
	getCurrentDrawRoster,
	getDraw,
	getDrawRosterStaleness,
	getDrawLateReportedPayments,
	rosterHasLegacyExtras
} from '$lib/server/repositories/draws';
import { listDrawPrizes } from '$lib/server/repositories/prizes';
import { annulDraw, completeDraw, DrawServiceError, updateDraw } from '$lib/server/services/draws';
import { freezeDrawRoster, generateDrawRoster } from '$lib/server/services/draw-rosters';
import { buenosAiresDateTimeLocal } from '$lib/domain/draws-datetime';
import { CAMPAIGN_ID, makeLocals } from '../../../test-helpers';
const DRAW_ID = 'd0000000-0000-4000-8000-000000000001';
const url = `http://localhost/campaigns/${CAMPAIGN_ID}/draws/${DRAW_ID}`;
const draw = {
	id: DRAW_ID,
	campaignId: CAMPAIGN_ID,
	drawType: 'monthly',
	name: 'December',
	drawDate: '2026-12-10',
	paymentCutoffAt: '2026-12-01T00:00:00-03:00',
	requiredInstallmentNumber: 3,
	eligibilityRule: {},
	status: 'scheduled'
};
const run = async (
	action: keyof typeof actions,
	permissions: string[] | null,
	fields: Record<string, string> = {}
) => {
	const body = new FormData();
	Object.entries(fields).forEach(([key, value]) => body.set(key, value));
	return actions[action]({
		locals: makeLocals({ permissions }),
		params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
		url: new URL(url),
		request: new Request(url, { method: 'POST', body })
	} as never);
};
beforeEach(() => {
	vi.mocked(getCampaignById).mockResolvedValue({
		data: { id: CAMPAIGN_ID, installmentCount: 10 },
		error: null
	} as never);
	vi.mocked(getDraw).mockResolvedValue({ data: draw, error: null } as never);
	vi.mocked(getCurrentDrawRoster).mockResolvedValue({ data: null, error: null });
	vi.mocked(rosterHasLegacyExtras).mockResolvedValue({ data: false, error: null });
	vi.mocked(listDrawPrizes).mockResolvedValue({ data: [], error: null });
	vi.mocked(getDrawLateReportedPayments).mockReset();
	vi.mocked(getDrawLateReportedPayments).mockResolvedValue({
		data: { payments: 0, unconfirmed: 0, detail: true, amount: 0, items: [] },
		error: null
	});
	vi.mocked(freezeDrawRoster).mockReset();
});
describe('draw detail', () => {
	it('counts the prizes for the next step, and leaves them unknown when they cannot be read', async () => {
		const event = {
			locals: makeLocals({ permissions: ['campaign.view', 'draw.view', 'draw.load_winner'] }),
			params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
			url: new URL(url)
		} as never;
		vi.mocked(listDrawPrizes).mockResolvedValue({
			data: [
				{ status: 'pending_validation' },
				{ status: 'pending_delivery' },
				{ status: 'unawarded' },
				{ status: 'annulled' }
			],
			error: null
		} as never);
		const loaded = (await load(event)) as any;
		expect(loaded.prizes).toEqual({ total: 3, unresolved: 1, resolved: 2, pendingDelivery: 1 });
		expect(loaded.can.loadWinner).toBe(true);
		expect(listDrawPrizes).toHaveBeenCalledWith(expect.anything(), DRAW_ID);

		vi.mocked(listDrawPrizes).mockResolvedValue({ data: null, error: new Error('rls') } as never);
		const unknown = (await load(event)) as any;
		expect(unknown.prizes).toBeNull();
		expect(unknown.draw.id).toBe(DRAW_ID);
	});
	it('SAN-182: checks a generated roster only, and a failure leaves the warning off', async () => {
		const event = {
			locals: makeLocals({ permissions: ['campaign.view', 'draw.view'] }),
			params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
			url: new URL(url)
		} as never;
		vi.mocked(getDraw).mockResolvedValue({
			data: { ...draw, status: 'roster_generated' },
			error: null
		} as never);
		vi.mocked(getCurrentDrawRoster).mockResolvedValue({
			data: { id: 'r', status: 'generated' },
			error: null
		} as never);
		const stale = {
			rosterId: 'r',
			generatedAt: '2026-12-01T10:00:00-03:00',
			changedBonds: 2,
			nowEligible: 1,
			noLongerEligible: 1
		};
		vi.mocked(getDrawRosterStaleness).mockResolvedValue({ data: stale, error: null });
		expect(((await load(event)) as any).staleRoster).toEqual(stale);
		expect(getDrawRosterStaleness).toHaveBeenCalledWith(expect.anything(), DRAW_ID);

		vi.mocked(getDrawRosterStaleness).mockResolvedValue({
			data: { ...stale, changedBonds: 0, nowEligible: 0, noLongerEligible: 0 },
			error: null
		});
		expect(((await load(event)) as any).staleRoster).toBeNull();

		const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
		vi.mocked(getDrawRosterStaleness).mockResolvedValue({
			data: null,
			error: new Error('x')
		} as never);
		expect(((await load(event)) as any).staleRoster).toBeNull();
		spy.mockRestore();

		vi.mocked(getDrawRosterStaleness).mockClear();
		vi.mocked(getCurrentDrawRoster).mockResolvedValue({
			data: { id: 'r', status: 'frozen' },
			error: null
		} as never);
		expect(((await load(event)) as any).staleRoster).toBeNull();
		expect(getDrawRosterStaleness).not.toHaveBeenCalled();
	});
	it('draw.update permits editing but not annulment or completion', async () => {
		const loaded = (await load({
			locals: makeLocals({ permissions: ['campaign.view', 'draw.update'] }),
			params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
			url: new URL(url)
		} as never)) as any;
		expect(loaded.can).toMatchObject({ edit: true, annul: false, complete: false });
		expect(
			await run('annul', ['campaign.view', 'draw.update'], { reason: 'Reason' })
		).toMatchObject({ status: 403 });
		expect(annulDraw).not.toHaveBeenCalled();
	});
	it('offers annulment to draw.annul without edit permission', async () => {
		const loaded = (await load({
			locals: makeLocals({ permissions: ['campaign.view', 'draw.view', 'draw.annul'] }),
			params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
			url: new URL(url)
		} as never)) as any;
		expect(loaded.can).toMatchObject({ edit: false, annul: true, complete: false });
		expect(await run('annul', ['campaign.view', 'draw.annul'], { reason: 'Reason' })).toMatchObject(
			{ success: true }
		);
	});
	it.each([
		['extraordinary_full_payment', 'roster_generated', true],
		['monthly', 'roster_generated', false],
		['final', 'roster_generated', false],
		['consolation', 'roster_generated', false],
		['extraordinary_full_payment', 'roster_frozen', false]
	])('annul capability for %s in %s is %s', async (drawType, status, expected) => {
		vi.mocked(getDraw).mockResolvedValue({
			data: { ...draw, drawType, status },
			error: null
		} as never);
		const result = await load({
			locals: makeLocals({ permissions: ['campaign.view', 'draw.view', 'draw.annul'] }),
			params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
			url: new URL(url)
		} as never);
		expect((result as any).can.annul).toBe(expected);
	});
	it('fails closed and denies load', async () => {
		await expect(
			load({
				locals: makeLocals({ permissions: null }),
				params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
				url: new URL(url)
			} as never)
		).rejects.toMatchObject({ status: 500 });
		await expect(
			load({
				locals: makeLocals({ permissions: ['campaign.view'] }),
				params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
				url: new URL(url)
			} as never)
		).rejects.toMatchObject({ status: 403 });
	});
	it.each([
		['update', 'draw.update'],
		['annul', 'draw.annul'],
		['generate', 'draw.generate_roster'],
		['freeze', 'draw.freeze_roster']
	] as const)('denies %s without %s and performs no write', async (action, permission) => {
		expect(permission).toMatch(/^draw\./);
		expect(await run(action, ['campaign.view'])).toMatchObject({ status: 403 });
		expect(updateDraw).not.toHaveBeenCalled();
		expect(annulDraw).not.toHaveBeenCalled();
		expect(generateDrawRoster).not.toHaveBeenCalled();
		expect(freezeDrawRoster).not.toHaveBeenCalled();
	});
	it.each(['update', 'annul', 'generate', 'freeze'] as const)(
		'fails closed on %s when permissions are unavailable',
		async (action) => {
			expect(await run(action, null)).toMatchObject({ status: 500 });
			expect(updateDraw).not.toHaveBeenCalled();
			expect(annulDraw).not.toHaveBeenCalled();
			expect(generateDrawRoster).not.toHaveBeenCalled();
			expect(freezeDrawRoster).not.toHaveBeenCalled();
		}
	);
	it('validates a 1001-code-point annulment reason and freeze confirmation', async () => {
		expect(
			await run('annul', ['campaign.view', 'draw.annul'], { reason: '🧯'.repeat(1001) })
		).toMatchObject({ status: 400 });
		expect(await run('freeze', ['campaign.view', 'draw.freeze_roster'])).toMatchObject({
			status: 400
		});
	});
	describe('SAN-178', () => {
		const freezePerms = ['campaign.view', 'draw.freeze_roster'];
		const generated = (drawDate: string) =>
			vi.mocked(getDraw).mockResolvedValue({
				data: { ...draw, drawDate, status: 'roster_generated' },
				error: null
			} as never);
		it('from the draw day, freezing needs a reason and sends it', async () => {
			generated('2026-12-10');
			expect(await run('freeze', freezePerms, { confirm: 'yes' })).toMatchObject({
				status: 400,
				data: { errors: { reason: [expect.any(String)] } }
			});
			expect(freezeDrawRoster).not.toHaveBeenCalled();
			expect(
				await run('freeze', freezePerms, { confirm: 'yes', reason: ' La oficina se atrasó ' })
			).toMatchObject({ form: 'freeze', success: true });
			expect(freezeDrawRoster).toHaveBeenCalledWith(
				expect.anything(),
				{ drawId: DRAW_ID, reason: 'La oficina se atrasó' },
				expect.anything()
			);
		});
		it('before the draw day, the page asks no reason (the database still does with late cash)', async () => {
			generated('2999-01-01');
			expect(await run('freeze', freezePerms, { confirm: 'yes' })).toMatchObject({
				success: true
			});
			expect(freezeDrawRoster).toHaveBeenCalledWith(
				expect.anything(),
				{ drawId: DRAW_ID, reason: undefined },
				expect.anything()
			);
		});
		it('a reason over the limit is rejected before the service', async () => {
			generated('2026-12-10');
			expect(
				await run('freeze', freezePerms, { confirm: 'yes', reason: '🧯'.repeat(1001) })
			).toMatchObject({ status: 400 });
			expect(freezeDrawRoster).not.toHaveBeenCalled();
		});
		it('a roster service error keeps its message and status', async () => {
			generated('2999-01-01');
			const { DrawRosterServiceError } = await import('$lib/server/services/draw-rosters');
			vi.mocked(freezeDrawRoster).mockRejectedValueOnce(
				new DrawRosterServiceError('conflict', 'Estado inválido.')
			);
			expect(await run('freeze', freezePerms, { confirm: 'yes' })).toMatchObject({
				status: 409,
				data: { message: 'Estado inválido.' }
			});
		});
		it('lists late reported cash before freezing only, and says when a reason is needed', async () => {
			const event = {
				locals: makeLocals({ permissions: ['campaign.view', 'draw.view', 'movement.view'] }),
				params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
				url: new URL(url)
			} as never;
			const late = {
				payments: 1,
				unconfirmed: 0,
				detail: true,
				amount: 500,
				items: [
					{
						paymentId: 'p',
						movementId: 'm',
						paymentDate: '2026-11-30',
						countsFromDate: '2026-12-02',
						amount: 500,
						collector: 'Ana',
						bond: '0068',
						confirmed: true,
						salePending: false
					}
				]
			};
			vi.mocked(getDrawLateReportedPayments).mockResolvedValue({ data: late, error: null });
			const loaded = (await load(event)) as any;
			expect(loaded).toMatchObject({
				lateReported: late,
				canOpenMovements: true,
				freezeNeedsReason: true
			});
			vi.mocked(getDraw).mockResolvedValue({
				data: { ...draw, status: 'roster_frozen' },
				error: null
			} as never);
			vi.mocked(getDrawLateReportedPayments).mockClear();
			expect(((await load(event)) as any).lateReported).toBeNull();
			expect(getDrawLateReportedPayments).not.toHaveBeenCalled();
		});
		it('before the draw day, late reported cash alone makes the page ask for a reason', async () => {
			vi.mocked(getDraw).mockResolvedValue({
				data: { ...draw, drawDate: '2999-01-01', status: 'roster_generated' },
				error: null
			} as never);
			const event = () =>
				({
					locals: makeLocals({ permissions: ['campaign.view', 'draw.view'] }),
					params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
					url: new URL(url)
				}) as never;
			expect(((await load(event())) as any).freezeNeedsReason).toBe(false);
			vi.mocked(getDrawLateReportedPayments).mockResolvedValue({
				data: { payments: 2, unconfirmed: 1, detail: false, amount: null, items: [] },
				error: null
			});
			const loaded = (await load(event())) as any;
			expect(loaded.freezeNeedsReason).toBe(true);
			expect(loaded.lateReported).toMatchObject({ payments: 2, detail: false });
		});
		it('a failed late check leaves the warning off', async () => {
			vi.mocked(getDrawLateReportedPayments).mockResolvedValue({
				data: null,
				error: new Error('rpc') as never
			});
			const loaded = (await load({
				locals: makeLocals({ permissions: ['campaign.view', 'draw.view'] }),
				params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
				url: new URL(url)
			} as never)) as any;
			expect(loaded.lateReported).toBeNull();
			expect(loaded.canOpenMovements).toBe(false);
			// Before the draw day the form still shows the reason, because the database may ask for it.
			vi.mocked(getDraw).mockResolvedValue({
				data: { ...draw, drawDate: '2999-01-01', status: 'roster_generated' },
				error: null
			} as never);
			const before = (await load({
				locals: makeLocals({ permissions: ['campaign.view', 'draw.view'] }),
				params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
				url: new URL(url)
			} as never)) as any;
			expect(before.freezeNeedsReason).toBe(true);
		});
	});
	it('maps service errors', async () => {
		vi.mocked(generateDrawRoster).mockRejectedValueOnce(
			new DrawServiceError('conflict', 'Results required.')
		);
		expect(await run('generate', ['campaign.view', 'draw.generate_roster'])).toMatchObject({
			status: 409
		});
	});
	it('preserves a UTC cutoff instant through load, edit form value, and save', async () => {
		const utcCutoff = '2026-11-20T03:00:00+00:00';
		vi.mocked(getDraw).mockResolvedValue({
			data: { ...draw, paymentCutoffAt: utcCutoff },
			error: null
		} as never);
		const loaded = (await load({
			locals: makeLocals({ permissions: ['campaign.view', 'draw.update'] }),
			params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
			url: new URL(url)
		} as never)) as { draw: typeof draw };
		const paymentCutoffLocal = buenosAiresDateTimeLocal(loaded.draw.paymentCutoffAt);

		await run('update', ['campaign.view', 'draw.update'], {
			name: draw.name,
			drawDate: draw.drawDate,
			paymentCutoffLocal,
			requiredInstallmentNumber: '3',
			consolationRequiredInstallmentNumber: ''
		});

		expect(paymentCutoffLocal).toBe('2026-11-20T00:00');
		expect(updateDraw).toHaveBeenCalledWith(
			expect.anything(),
			expect.objectContaining({ paymentCutoffAt: '2026-11-20T00:00:00-03:00' }),
			expect.anything()
		);
		const saved = vi.mocked(updateDraw).mock.calls.at(-1)?.[1].paymentCutoffAt;
		expect(Date.parse(saved as string)).toBe(Date.parse(utcCutoff));
	});
	describe('complete (SAN-123)', () => {
		const frozen = { ...draw, status: 'roster_frozen' };
		const loadAs = async (permissions: string[], status: string) => {
			vi.mocked(getDraw).mockResolvedValue({ data: { ...draw, status }, error: null } as never);
			return (await load({
				locals: makeLocals({ permissions }),
				params: { id: CAMPAIGN_ID, drawId: DRAW_ID },
				url: new URL(url)
			} as never)) as any;
		};
		beforeEach(() => {
			vi.mocked(completeDraw).mockReset();
			vi.mocked(getDraw).mockResolvedValue({ data: frozen, error: null } as never);
		});
		it('is offered only on a frozen draw with draw.complete', async () => {
			expect(
				(await loadAs(['campaign.view', 'draw.view', 'draw.complete'], 'roster_frozen')).can
					.complete
			).toBe(true);
			expect((await loadAs(['campaign.view', 'draw.view'], 'roster_frozen')).can.complete).toBe(
				false
			);
			expect((await loadAs(['campaign.view', 'draw.update'], 'roster_frozen')).can.complete).toBe(
				false
			);
			expect(
				(await loadAs(['campaign.view', 'draw.view', 'draw.complete'], 'roster_generated')).can
					.complete
			).toBe(false);
			expect(
				(await loadAs(['campaign.view', 'draw.view', 'draw.complete'], 'completed')).can.complete
			).toBe(false);
		});
		it('denies with draw.update alone and fails closed without permissions', async () => {
			expect(await run('complete', ['campaign.view', 'draw.update'])).toMatchObject({
				status: 403
			});
			expect(await run('complete', null)).toMatchObject({ status: 500 });
			expect(completeDraw).not.toHaveBeenCalled();
		});
		it('404s a draw outside the route campaign', async () => {
			vi.mocked(getDraw).mockResolvedValue({ data: null, error: null } as never);
			expect(await run('complete', ['campaign.view', 'draw.complete'])).toMatchObject({
				status: 404
			});
			expect(completeDraw).not.toHaveBeenCalled();
		});
		it('completes with the request context', async () => {
			vi.mocked(completeDraw).mockResolvedValue(undefined);
			expect(await run('complete', ['campaign.view', 'draw.complete'])).toMatchObject({
				form: 'complete',
				success: true
			});
			expect(completeDraw).toHaveBeenCalledWith(
				expect.anything(),
				{ drawId: DRAW_ID },
				expect.objectContaining({ permissions: expect.arrayContaining(['draw.complete']) })
			);
		});
		it('maps unresolved prizes to a 409 with the service message', async () => {
			vi.mocked(completeDraw).mockRejectedValue(
				new DrawServiceError('conflict', 'resolve every prize of the draw before completing it')
			);
			const result = (await run('complete', ['campaign.view', 'draw.complete'])) as any;
			expect(result.status).toBe(409);
			expect(result.data).toMatchObject({ form: 'complete' });
		});
	});
});
