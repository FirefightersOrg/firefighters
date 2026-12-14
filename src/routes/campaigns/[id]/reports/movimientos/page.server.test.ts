import { describe, expect, it, vi } from 'vitest';
import { load } from './+page.server';
import { CAMPAIGN_ID, campaignRow, makeLocals, mockSupabase } from '../../../test-helpers';

const BOTH = ['campaign.view', 'report.view_financial', 'movement.view'];
const AMOUNTS = {
	gross_amount: '50.00',
	applied_installments: '50.00',
	proposed_installments: '0.00',
	returned_amount: '0.00',
	not_applicable_amount: '0.00',
	remainder: '0.00',
	live_payments: '50.00',
	allocation_difference: '0.00',
	payment_difference: '0.00'
};
const REPORT_ROWS: Record<string, unknown[]> = {
	report_movement_inbox_aging: [
		{
			age_bucket: '2_7',
			status: 'identified',
			movement_count: 2,
			remainder_total: '30.00',
			without_campaign_count: 1
		}
	],
	report_cash_in_custody: [
		{
			collector_id: 'c1',
			collector_name: 'Ana',
			movement_count: 2,
			total_amount: '70.00',
			oldest_days_held: 45,
			overdue_count: 1
		}
	],
	report_settlement_delay: [
		{
			collector_id: 'c1',
			collector_name: 'Ana',
			payment_count: 1,
			total_amount: '50.00',
			average_days: 5,
			max_days: 5
		}
	],
	report_confirmed_unsettled: [
		{
			collector_id: 'c1',
			collector_name: 'Ana',
			payment_count: 1,
			total_amount: '50.00',
			oldest_age_days: 0,
			estimated_commission: '10.00'
		}
	],
	report_movement_reconciliation: [
		{ row_kind: 'total', movement_id: null, movement_count: 3, ...AMOUNTS }
	]
};

function setup(
	permissions: string[] | null = BOTH,
	opts: { campaign?: unknown; failRpc?: string; failCode?: string } = {}
) {
	const mock = mockSupabase({
		tables: {
			campaigns: { data: opts.campaign === undefined ? campaignRow() : opts.campaign, error: null }
		}
	});
	mock.rpc.mockImplementation(async (name: string) =>
		name === opts.failRpc
			? { data: null, error: { message: 'boom', code: opts.failCode } }
			: { data: REPORT_ROWS[name] ?? [], error: null }
	);
	return { ...mock, locals: makeLocals({ supabase: mock.supabase, permissions }) };
}
function event(locals: App.Locals, search = '', id = CAMPAIGN_ID) {
	return {
		locals,
		params: { id },
		url: new URL(`http://localhost/campaigns/${id}/reports/movimientos${search}`)
	} as unknown as Parameters<typeof load>[0];
}

describe('/campaigns/[id]/reports/movimientos load', () => {
	it('returns the five reports, scoped to the campaign', async () => {
		const { locals, rpc } = setup();
		const data = (await load(event(locals)))!;
		expect(data.view).toBe('aging');
		expect(data.aging.totals).toEqual({ count: 2, remainder: '30.00', withoutCampaignCount: 1 });
		expect(data.cash.totals.overdueCount).toBe(1);
		expect(data.delay.totals.averageDays).toBe('5.0');
		expect(data.unsettled.totals.estimatedCommission).toBe('10.00');
		expect(data.reconciliation.rows).toEqual([]);
		expect(data.reconciliation.totals.movementCount).toBe(3);
		expect(rpc).toHaveBeenCalledTimes(5);
		for (const [, args] of rpc.mock.calls) expect(args.p_campaign_id).toBe(CAMPAIGN_ID);
	});

	it('tells the page whether the person may export (report.export on top of both view permissions)', async () => {
		expect((await load(event(setup().locals)))!.canExport).toBe(false);
		expect((await load(event(setup([...BOTH, 'report.export']).locals)))!.canExport).toBe(true);
	});

	it('accepts a view and a page, ignores an unknown view', async () => {
		const { locals } = setup();
		expect((await load(event(locals, '?view=reconciliation&page=2')))!).toMatchObject({
			view: 'reconciliation',
			page: 2
		});
		expect((await load(event(locals, '?view=nope')))!.view).toBe('aging');
	});

	it('is 403 unless the person has both permissions and campaign.view', async () => {
		for (const permissions of [
			['campaign.view', 'movement.view'],
			['campaign.view', 'report.view_financial'],
			['report.view_financial', 'movement.view'],
			['campaign.view']
		]) {
			const { locals, rpc } = setup(permissions);
			await expect(load(event(locals))).rejects.toMatchObject({ status: 403 });
			expect(rpc).not.toHaveBeenCalled();
		}
	});

	it('is 500 (not 403) when the permissions could not be loaded', async () => {
		const { locals, rpc } = setup(null);
		await expect(load(event(locals))).rejects.toMatchObject({ status: 500 });
		expect(rpc).not.toHaveBeenCalled();
	});

	it('is 404 for a malformed or missing campaign, or when a reader says it does not exist', async () => {
		await expect(load(event(setup().locals, '', 'not-a-uuid'))).rejects.toMatchObject({
			status: 404
		});
		const missing = setup(BOTH, { campaign: null });
		await expect(load(event(missing.locals))).rejects.toMatchObject({ status: 404 });
		expect(missing.rpc).not.toHaveBeenCalled();
		const gone = setup(BOTH, { failRpc: 'report_cash_in_custody', failCode: 'P0002' });
		await expect(load(event(gone.locals))).rejects.toMatchObject({ status: 404 });
	});

	it('is 500 when a reader fails', async () => {
		const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
		const { locals } = setup(BOTH, { failRpc: 'report_settlement_delay' });
		await expect(load(event(locals))).rejects.toMatchObject({ status: 500 });
		spy.mockRestore();
	});

	it('redirects to login without a session', async () => {
		const mock = setup();
		const locals = makeLocals({ signedIn: false, supabase: mock.supabase });
		await expect(load(event(locals))).rejects.toMatchObject({ status: 303 });
	});
});
