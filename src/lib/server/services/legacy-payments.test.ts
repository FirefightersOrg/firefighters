import { describe, expect, it, vi } from 'vitest';
import { readLegacyState, runLegacyBackfill, setLegacyPayments } from './legacy-payments';

const row = (over: Record<string, unknown> = {}) => ({
	campaign_id: 'c1',
	campaign_name: 'Campaña 2026',
	confirmed_payments: '3',
	confirmed_amount: '450.00',
	applied_amount: '450.00',
	without_movement: '0',
	mismatched: '0',
	pending_in_settlement: '0',
	collector_drafts: '0',
	ok: true,
	...over
});
function client(
	rpc: { data?: unknown; error?: unknown } = {},
	settings: { data?: unknown; error?: unknown } = {
		data: { legacy_payments_enabled: true, legacy_cutover_at: null }
	}
) {
	const maybeSingle = vi.fn().mockResolvedValue({ data: null, error: null, ...settings });
	const select = vi.fn(() => ({ maybeSingle }));
	return {
		rpc: vi.fn().mockResolvedValue({ data: null, error: null, ...rpc }),
		from: vi.fn(() => ({ select }))
	};
}

describe('legacy payments (SAN-218)', () => {
	it('reads the reconciliation and the flag, and is ready only when every campaign reconciles', async () => {
		const ok = client({ data: [row()] });
		const state = await readLegacyState(ok as never);
		expect(ok.rpc).toHaveBeenCalledWith('movement_legacy_reconcile');
		expect(state).toMatchObject({
			enabled: true,
			cutoverAt: null,
			ready: true,
			campaigns: [{ campaignId: 'c1', confirmedPayments: 3, confirmedAmount: 450, ok: true }]
		});
		const blocked = client({
			data: [row(), row({ campaign_id: 'c2', collector_drafts: '1', ok: false })]
		});
		expect((await readLegacyState(blocked as never)).ready).toBe(false);
	});
	it('runs the backfill with the request id', async () => {
		const c = client({ data: 4 });
		expect(await runLegacyBackfill(c as never, { requestId: 'r1' })).toBe(4);
		expect(c.rpc).toHaveBeenCalledWith('movement_backfill_legacy', { p_request_id: 'r1' });
	});
	it('sends a trimmed reason, and refuses a blank one before SQL', async () => {
		const c = client({ data: { legacy_payments_enabled: false } });
		expect(
			await setLegacyPayments(
				c as never,
				{ enabled: false, reason: '  Todo conciliado ' },
				{ requestId: 'r2' }
			)
		).toBe(false);
		expect(c.rpc).toHaveBeenCalledWith('movement_legacy_cutover', {
			p_enabled: false,
			p_reason: 'Todo conciliado',
			p_request_id: 'r2'
		});
		const blank = client();
		await expect(
			setLegacyPayments(blank as never, { enabled: false, reason: '   ' }, { requestId: 'r' })
		).rejects.toMatchObject({ status: 400 });
		await expect(
			setLegacyPayments(
				blank as never,
				{ enabled: false, reason: 'x'.repeat(1001) },
				{ requestId: 'r' }
			)
		).rejects.toMatchObject({ status: 400 });
		expect(blank.rpc).not.toHaveBeenCalled();
	});
	it.each([
		[{ code: '42501' }, 403, /Sin permiso/],
		[{ code: '22023' }, 400, /motivo/],
		[
			{ code: '55000', message: 'SAN-218: 2 campaign(s) do not reconcile; the cutover is blocked' },
			409,
			/no cuadran/
		],
		[{ code: '55000', message: 'legacy payments are already disabled' }, 409, /Ya estaba/],
		[{ code: 'XX000' }, 500, /No se pudo/]
	])('maps %o to a Spanish message', async (error, status, text) => {
		const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
		await expect(
			setLegacyPayments(
				client({ error }) as never,
				{ enabled: false, reason: 'x' },
				{ requestId: 'r' }
			)
		).rejects.toMatchObject({ status, message: expect.stringMatching(text) });
		spy.mockRestore();
	});
});
