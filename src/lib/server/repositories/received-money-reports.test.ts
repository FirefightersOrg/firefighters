import { describe, expect, it, vi } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import {
	getCashInCustody,
	getConfirmedUnsettled,
	getInboxAging,
	getMovementReconciliation,
	getSettlementDelay
} from './received-money-reports';

const CAMPAIGN = 'c0000000-0000-0000-0000-000000000001';
function client(data: unknown, error: unknown = null) {
	const rpc = vi.fn().mockResolvedValue({ data, error });
	return { supabase: { rpc } as unknown as SupabaseClient, rpc };
}

describe('received money reports repository', () => {
	it('maps the ageing rows and scopes the call to the campaign', async () => {
		const { supabase, rpc } = client([
			{
				age_bucket: '8_15',
				status: 'unidentified',
				movement_count: '2',
				remainder_total: '80.00',
				without_campaign_count: 1
			}
		]);
		const result = await getInboxAging(supabase, CAMPAIGN);
		expect(rpc).toHaveBeenCalledWith('report_movement_inbox_aging', { p_campaign_id: CAMPAIGN });
		expect(result.data).toEqual([
			{
				ageBucket: '8_15',
				status: 'unidentified',
				movementCount: 2,
				remainderTotal: '80.00',
				withoutCampaignCount: 1
			}
		]);
	});

	it('maps custody, delay and unsettled rows', async () => {
		expect(
			(
				await getCashInCustody(
					client([
						{
							collector_id: 'a',
							collector_name: 'Ana',
							movement_count: 2,
							total_amount: '70.00',
							oldest_days_held: 45,
							overdue_count: 1
						}
					]).supabase,
					CAMPAIGN
				)
			).data
		).toEqual([
			{
				collectorId: 'a',
				collectorName: 'Ana',
				movementCount: 2,
				totalAmount: '70.00',
				oldestDaysHeld: 45,
				overdueCount: 1
			}
		]);
		expect(
			(
				await getSettlementDelay(
					client([
						{
							collector_id: 'a',
							collector_name: 'Ana',
							payment_count: 1,
							total_amount: '50.00',
							average_days: 5,
							max_days: 5
						}
					]).supabase,
					CAMPAIGN
				)
			).data
		).toEqual([
			{
				collectorId: 'a',
				collectorName: 'Ana',
				paymentCount: 1,
				totalAmount: '50.00',
				averageDays: '5.0',
				maxDays: 5
			}
		]);
		expect(
			(
				await getConfirmedUnsettled(
					client([
						{
							collector_id: 'a',
							collector_name: 'Ana',
							payment_count: 1,
							total_amount: '50.00',
							oldest_age_days: 0,
							estimated_commission: '10.00'
						}
					]).supabase,
					CAMPAIGN
				)
			).data
		).toEqual([
			{
				collectorId: 'a',
				collectorName: 'Ana',
				paymentCount: 1,
				totalAmount: '50.00',
				oldestAgeDays: 0,
				estimatedCommission: '10.00'
			}
		]);
	});

	it('splits the reconciliation into rows and the total', async () => {
		const amounts = {
			gross_amount: '50.00',
			applied_installments: '40.00',
			proposed_installments: '0.00',
			returned_amount: '0.00',
			not_applicable_amount: '0.00',
			remainder: '10.00',
			live_payments: '50.00',
			allocation_difference: '10.00',
			payment_difference: '10.00'
		};
		const { supabase, rpc } = client([
			{
				row_kind: 'movement',
				movement_id: 'm1',
				status: 'confirmed',
				method: 'transfer',
				paid_at: '2027-03-01T10:00:00Z',
				collector_name: null,
				bond_numbers: [77],
				movement_count: 1,
				...amounts
			},
			{ row_kind: 'total', movement_id: null, movement_count: 7, ...amounts }
		]);
		const { data } = await getMovementReconciliation(supabase, CAMPAIGN, 50);
		expect(rpc).toHaveBeenCalledWith('report_movement_reconciliation', {
			p_campaign_id: CAMPAIGN,
			p_limit: 50
		});
		expect(data!.rows).toHaveLength(1);
		expect(data!.rows[0]).toMatchObject({
			movementId: 'm1',
			bondNumbers: [77],
			collectorName: null,
			paymentDifference: '10.00'
		});
		expect(data!.totals).toMatchObject({ movementCount: 7, grossAmount: '50.00' });
		// No payer field is ever read.
		expect(Object.keys(data!.rows[0]).join()).not.toMatch(/payer|concept|payload|note/i);
	});

	it('returns the error untouched', async () => {
		const error = { message: 'denied', code: '42501' };
		expect(await getInboxAging(client(null, error).supabase, CAMPAIGN)).toEqual({
			data: null,
			error
		});
		expect((await getMovementReconciliation(client(null, error).supabase, CAMPAIGN)).error).toBe(
			error
		);
	});
});
