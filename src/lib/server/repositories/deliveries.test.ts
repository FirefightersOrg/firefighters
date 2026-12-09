import { describe, expect, it } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import { deliveryDateBounds, listDeliveryNoteBonds } from './deliveries';

function deliveryNoteBondsClient(data: unknown) {
	const query = {
		select: () => query,
		eq: () => query,
		overrideTypes: () => Promise.resolve({ data, error: null })
	};
	return { from: () => query } as unknown as SupabaseClient;
}

const simple = (id: string, base: number) => ({
	id,
	kind: 'simple',
	commercial_unit_count: 1,
	barcode: null,
	numbers: [
		{
			id: `${id}-base`,
			number_value: base,
			number_kind: 'base',
			source_base_number_id: null,
			barcode: null
		}
	],
	groups: []
});

describe('listDeliveryNoteBonds', () => {
	it('sorts bonds and preserves manual-pata members valid when the note was issued', async () => {
		const issuedAt = '2026-11-18T15:30:00Z';
		const result = await listDeliveryNoteBonds(
			deliveryNoteBondsClient([
				{
					bond: {
						...simple('pata', 999),
						kind: 'pata',
						numbers: [],
						groups: [
							{
								grouped_at: '2026-11-01T00:00:00Z',
								ungrouped_at: '2026-11-20T00:00:00Z',
								member: simple('later-ungrouped', 201)
							},
							{
								grouped_at: '2026-11-01T00:00:00Z',
								ungrouped_at: null,
								member: simple('active', 200)
							},
							{
								grouped_at: '2026-11-19T00:00:00Z',
								ungrouped_at: null,
								member: simple('future', 202)
							}
						]
					}
				},
				{ bond: simple('first', 100) }
			]),
			'note',
			issuedAt
		);

		expect(result).toMatchObject({
			data: [
				{ id: 'first' },
				{ id: 'pata', members: [{ id: 'active' }, { id: 'later-ungrouped' }] }
			],
			error: null
		});
		// Every leg the pata had at issue time is readable: the note is complete.
		expect(result.data![1]).not.toHaveProperty('incomplete');
	});

	it('marks a pata incomplete when a leg it had at issue time is not readable (SAN-185)', async () => {
		const issuedAt = '2026-11-18T15:30:00Z';
		const result = await listDeliveryNoteBonds(
			deliveryNoteBondsClient([
				{
					bond: {
						...simple('pata', 999),
						kind: 'pata',
						numbers: [],
						groups: [
							// RLS hides a leg that left the pata and the collector's custody: the embed is null.
							{
								grouped_at: '2026-11-01T00:00:00Z',
								ungrouped_at: '2026-11-20T00:00:00Z',
								member: null
							},
							{
								grouped_at: '2026-11-01T00:00:00Z',
								ungrouped_at: null,
								member: simple('active', 200)
							},
							// A hidden leg grouped only after the note does not make it incomplete.
							{ grouped_at: '2026-11-19T00:00:00Z', ungrouped_at: null, member: null }
						]
					}
				}
			]),
			'note',
			issuedAt
		);
		expect(result).toMatchObject({
			data: [{ id: 'pata', members: [{ id: 'active' }], incomplete: true }],
			error: null
		});
	});

	it('returns an error instead of a pata with no numbers when a timestamp does not parse', async () => {
		const pata = {
			...simple('pata', 999),
			kind: 'pata',
			numbers: [],
			groups: [{ grouped_at: 'not-a-date', ungrouped_at: null, member: simple('leg', 200) }]
		};
		const bad = await listDeliveryNoteBonds(
			deliveryNoteBondsClient([{ bond: pata }]),
			'note',
			'2026-11-18T15:30:00Z'
		);
		expect(bad.data).toBeNull();
		expect(bad.error).toBeInstanceOf(Error);

		const badNote = await listDeliveryNoteBonds(
			deliveryNoteBondsClient([
				{ bond: { ...pata, groups: [{ ...pata.groups[0], grouped_at: '2026-11-01T00:00:00Z' }] } }
			]),
			'note',
			'garbage'
		);
		expect(badNote.error).toBeInstanceOf(Error);
	});
});

describe('deliveryDateBounds', () => {
	it('uses half-open Argentina calendar-day bounds', () => {
		expect(deliveryDateBounds({ from: '2026-11-18', to: '2026-11-18' })).toEqual({
			from: '2026-11-18T00:00:00-03:00',
			to: '2026-11-19T00:00:00-03:00'
		});
	});
});
