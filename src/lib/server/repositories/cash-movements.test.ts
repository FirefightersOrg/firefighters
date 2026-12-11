import type { SupabaseClient } from '@supabase/supabase-js';
import { expect, it, vi } from 'vitest';
import { readEligibilityDateChanges, type EligibilityDateChange } from './cash-movements';

it('makes all 1101 override records reachable across bounded pages, with an exact total', async () => {
	const rows: EligibilityDateChange[] = Array.from({ length: 1101 }, (_, i) => ({
		change_id: `change-${i}`,
		payment_id: `payment-${i}`,
		campaign_id: 'campaign',
		bond_numbers: [i],
		number_digits: 4,
		collector_id: 'collector',
		collector_name: 'Collector',
		old_date: '2026-12-10',
		new_date: '2026-12-01',
		reason: 'Late registration',
		actor_id: 'actor',
		actor_name: 'Treasury',
		changed_at: '2026-12-10T12:00:00Z'
	}));
	// Model PostgREST's response cap: an unbounded request would return only 1000 rows.
	const range = vi.fn(async (start: number, end: number) => ({
		data: rows.slice(start, Math.min(end + 1, start + 1000)),
		count: rows.length,
		error: null
	}));
	const order = vi.fn();
	order.mockReturnValue({ order, range });
	const rpc = vi.fn(() => ({ order }));
	const client = { rpc } as unknown as SupabaseClient;
	const seen: string[] = [];
	for (let page = 1; page <= 12; page++) {
		const result = await readEligibilityDateChanges(client, 'campaign', page);
		expect(result.error).toBeNull();
		expect(result.data!.total).toBe(1101);
		seen.push(...result.data!.items.map((row) => row.change_id));
	}
	expect(seen).toHaveLength(1101);
	expect(new Set(seen).size).toBe(1101);
	expect(seen[0]).toBe('change-0');
	expect(seen.at(-1)).toBe('change-1100');
	expect(range.mock.calls.every(([start, end]) => end - start < 500)).toBe(true);
	expect(order).toHaveBeenCalledWith('changed_at', { ascending: false });
	expect(order).toHaveBeenCalledWith('change_id');
});
