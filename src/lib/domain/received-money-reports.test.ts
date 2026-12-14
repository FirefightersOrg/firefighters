import { describe, expect, it } from 'vitest';
import {
	AGING_BUCKETS,
	AGING_BUCKET_LABELS,
	buildAgingMatrix,
	formatDays,
	totalCashInCustody,
	totalConfirmedUnsettled,
	totalSettlementDelay,
	type InboxAgingRow
} from './received-money-reports';

const row = (over: Partial<InboxAgingRow>): InboxAgingRow => ({
	ageBucket: '0_1',
	status: 'unidentified',
	movementCount: 1,
	remainderTotal: '10.00',
	withoutCampaignCount: 0,
	...over
});

describe('received money reports (SAN-216)', () => {
	it('labels every bucket in neutral Spanish', () => {
		expect(AGING_BUCKETS.map((b) => AGING_BUCKET_LABELS[b])).toEqual([
			'0 a 1 día',
			'2 a 7 días',
			'8 a 15 días',
			'16 a 30 días',
			'Más de 30 días'
		]);
	});

	it('builds the ageing matrix with every bucket, also the empty ones', () => {
		const empty = buildAgingMatrix([]);
		expect(empty.rows).toHaveLength(5);
		expect(empty.totals).toEqual({ count: 0, remainder: '0.00', withoutCampaignCount: 0 });
		const matrix = buildAgingMatrix([
			row({
				ageBucket: '8_15',
				movementCount: 2,
				remainderTotal: '80.10',
				withoutCampaignCount: 1
			}),
			row({ ageBucket: '8_15', status: 'identified', remainderTotal: '0.20' }),
			row({ ageBucket: 'over_30', status: 'partially_applied', remainderTotal: '5.00' })
		]);
		const bucket = matrix.rows.find((r) => r.bucket === '8_15')!;
		expect(bucket.cells.unidentified).toEqual({ count: 2, remainder: '80.10' });
		expect(bucket.count).toBe(3);
		expect(bucket.remainder).toBe('80.30');
		expect(matrix.totals).toEqual({ count: 4, remainder: '85.30', withoutCampaignCount: 1 });
		expect(matrix.rows.find((r) => r.bucket === '0_1')!.count).toBe(0);
	});

	it('totals the custody, delay and unsettled reports in cents', () => {
		expect(
			totalCashInCustody([
				{
					collectorId: 'a',
					collectorName: 'A',
					movementCount: 2,
					totalAmount: '0.10',
					oldestDaysHeld: 3,
					overdueCount: 0
				},
				{
					collectorId: 'b',
					collectorName: 'B',
					movementCount: 1,
					totalAmount: '0.20',
					oldestDaysHeld: 45,
					overdueCount: 1
				}
			])
		).toEqual({ movementCount: 3, totalAmount: '0.30', oldestDaysHeld: 45, overdueCount: 1 });
		expect(
			totalSettlementDelay([
				{
					collectorId: 'a',
					collectorName: 'A',
					paymentCount: 3,
					totalAmount: '30.00',
					averageDays: '2.0',
					maxDays: 4
				},
				{
					collectorId: 'b',
					collectorName: 'B',
					paymentCount: 1,
					totalAmount: '10.00',
					averageDays: '6.0',
					maxDays: 6
				}
			])
		).toEqual({ paymentCount: 4, totalAmount: '40.00', averageDays: '3.0', maxDays: 6 });
		expect(totalSettlementDelay([]).averageDays).toBe('0.0');
		expect(
			totalConfirmedUnsettled([
				{
					collectorId: 'a',
					collectorName: 'A',
					paymentCount: 1,
					totalAmount: '50.00',
					oldestAgeDays: 2,
					estimatedCommission: '5.00'
				},
				{
					collectorId: 'b',
					collectorName: 'B',
					paymentCount: 2,
					totalAmount: '70.50',
					oldestAgeDays: 9,
					estimatedCommission: '7.05'
				}
			])
		).toEqual({
			paymentCount: 3,
			totalAmount: '120.50',
			oldestAgeDays: 9,
			estimatedCommission: '12.05'
		});
	});

	it('writes days with the Spanish plural and decimal comma', () => {
		expect(formatDays(1)).toBe('1 día');
		expect(formatDays(0)).toBe('0 días');
		expect(formatDays('5')).toBe('5 días');
		expect(formatDays('1.5')).toBe('1,5 días');
	});
});
