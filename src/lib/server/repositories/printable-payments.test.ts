import { describe, expect, it } from 'vitest';
import { mockSupabase } from '../../../routes/campaigns/test-helpers';
import { getPaymentCertificate, getSettlementPrint } from './printable-payments';

describe('printable payments repository', () => {
	it('preserves SQL payment dates without manufacturing a timestamp', async () => {
		const { supabase } = mockSupabase({
			tables: {
				payments: {
					data: {
						id: 'payment',
						status: 'confirmed',
						payment_date: '2026-11-18',
						created_at: '2026-11-18T15:30:00Z',
						amount: '100.00',
						payment_method: 'cash'
					},
					error: null
				}
			}
		});
		const result = await getPaymentCertificate(supabase, 'campaign', 'payment');
		expect(result.data?.payment.paymentDate).toBe('2026-11-18');
		expect(result.data?.payment.createdAt).toBe('2026-11-18T15:30:00Z');
		expect(result.data?.payment.legend).toBeNull();
	});

	it('reads more than a thousand settlement payments in ordered pages', async () => {
		const rows = Array.from({ length: 1001 }, (_, i) => ({
			id: String(i),
			amount: '1.00',
			payment_method: 'cash',
			payment_date: '2026-11-18'
		}));
		const { supabase, chains } = mockSupabase({
			tables: {
				settlements: {
					data: {
						settlement_number: 1,
						status: 'closed',
						opened_at: '',
						closed_at: '',
						total_cash: '1001',
						total_transfer: '0',
						total_amount: '1001',
						commission_amount: '0',
						commission_paid_amount: '0',
						net_to_firefighters: '1001',
						collector_balance_at_close: '0'
					},
					error: null
				},
				payments: [
					{ data: rows.slice(0, 500), error: null },
					{ data: rows.slice(500, 1000), error: null },
					{ data: rows.slice(1000), error: null }
				]
			}
		});
		const result = await getSettlementPrint(supabase, 'campaign', 'settlement');
		expect(result.data?.payments).toHaveLength(1001);
		expect(chains.payments.map((chain) => chain.range.mock.calls[0])).toEqual([
			[0, 499],
			[500, 999],
			[1000, 1499]
		]);
	});

	it.each(['closed', 'annulled', 'corrected'])(
		'preserves closing snapshot totals for %s notes even when current rows differ',
		async (status) => {
			const { supabase, chains, rpc } = mockSupabase({
				tables: {
					settlements: {
						data: {
							settlement_number: 7,
							status,
							opened_at: '2026-11-18T15:30:00Z',
							closed_at: '2026-11-18T16:00:00Z',
							total_cash: '150.00',
							total_transfer: '0.00',
							total_amount: '150.00',
							commission_amount: '10.00',
							commission_paid_amount: '10.00',
							net_to_firefighters: '140.00',
							collector_balance_at_close: '23.45'
						},
						error: null
					},
					payments: {
						data: [{ amount: '100.00', payment_method: 'cash', payment_date: '2026-11-18' }],
						error: null
					}
				}
			});
			const result = await getSettlementPrint(supabase, 'campaign', 'settlement');
			expect(result.error).toBeNull();
			expect(result.data?.totals).toMatchObject({ amount: '150.00', balance: '23.45' });
			expect(result.data?.balanceSnapshotMissing).toBe(false);
			expect(result.data?.payments).toHaveLength(1);
			expect(result.data?.payments[0].amount).toBe('100.00');
			expect(chains.payments[0].in).toHaveBeenCalledWith('status', ['confirmed']);
			expect(rpc).toHaveBeenCalledWith('settlement_print_operations', {
				p_settlement_id: 'settlement'
			});
		}
	);
});
