import { describe, expect, it } from 'vitest';
import { extraction, FAKE_CBU, FAKE_TAX_ID_DESTINATION, movement } from './fixtures';
import { destinationMismatch, matchStrength, rankBatch, rankMatches } from './match';

const options = { windowMinutes: 30 };
const paid = (time: string, amount = '100.00') =>
	extraction({ amount, occurredAt: `2026-03-10T${time}:00-03:00` });

describe('matchStrength', () => {
	it('is exact on the Mercado Pago payment id, only for Mercado Pago movements', () => {
		const read = extraction({ providerOperationId: '900000000001' });
		expect(matchStrength(read, movement(), options)).toBe('exact');
		expect(matchStrength(read, movement({ source: 'manual' }), options)).toBe('none');
	});

	it('is exact on the Coelsa id against operation number or e2e id, as the database writes them', () => {
		const read = extraction({ coelsaId: 'AB12CD' });
		expect(matchStrength(read, movement({ operationNumber: 'ab-12-cd' }), options)).toBe('exact');
		expect(matchStrength(read, movement({ e2eId: 'AB12CD' }), options)).toBe('exact');
		expect(matchStrength(read, movement(), options)).toBe('none');
	});

	it('is a candidate on equal amount inside the window', () => {
		expect(matchStrength(paid('12:30'), movement(), options)).toBe('candidate');
		expect(matchStrength(paid('11:30'), movement({ grossAmount: 100 }), options)).toBe('candidate');
		expect(matchStrength(paid('12:31'), movement(), options)).toBe('none');
		expect(matchStrength(paid('12:00', '100.01'), movement(), options)).toBe('none');
		expect(matchStrength(extraction({ amount: '100.00' }), movement(), options)).toBe('none');
	});

	it('compares days when one side has no time', () => {
		const dateOnly = extraction({ amount: '100.00', occurredAt: '2026-03-10' });
		expect(matchStrength(dateOnly, movement(), options)).toBe('candidate');
		const byDay = movement({ paidAt: '2026-03-10T03:00:00Z', paidAtPrecision: 'date_only' });
		expect(matchStrength(paid('23:00'), byDay, options)).toBe('candidate');
		const nextDay = movement({ paidAt: '2026-03-11T12:00:00-03:00' });
		expect(matchStrength(dateOnly, nextDay, options)).toBe('none');
	});
});

describe('ranking', () => {
	const movements = [
		movement({ id: 'far', sourceRef: '1', paidAt: '2026-03-10T12:20:00-03:00' }),
		movement({ id: 'near', sourceRef: '2', paidAt: '2026-03-10T12:01:00-03:00' }),
		movement({ id: 'exact', sourceRef: '3', paidAt: '2026-03-09T12:00:00-03:00' })
	];

	it('puts exact first, then the closest in time, and drops the rest', () => {
		const read = { ...paid('12:00'), providerOperationId: '3' };
		expect(rankMatches(read, movements, options).map((m) => m.movement.id)).toEqual([
			'exact',
			'near',
			'far'
		]);
		expect(rankMatches(paid('08:00'), movements, options)).toEqual([]);
	});

	it('flags receipts that share their best movement', () => {
		const batch = rankBatch(
			[paid('12:00'), null, paid('12:02'), paid('12:25'), paid('08:00')],
			movements,
			options
		);
		expect(batch.map((b) => b.sharedWith)).toEqual([[2], [], [0], [], []]);
		expect(batch.map((b) => b.ambiguous)).toEqual([false, false, false, false, false]);
	});

	it('flags a tie for first place', () => {
		const dateOnly = extraction({ amount: '100.00', occurredAt: '2026-03-10' });
		expect(rankBatch([dateOnly], movements, options)[0].ambiguous).toBe(true);
	});
});

describe('destinationMismatch', () => {
	const ours = { account: FAKE_CBU, taxId: '30-22222222-9' };

	it('is false when it matches or nothing can be compared', () => {
		const same = extraction({
			destinationAccount: FAKE_CBU,
			destinationTaxId: FAKE_TAX_ID_DESTINATION
		});
		expect(destinationMismatch(same, ours)).toBe(false);
		expect(destinationMismatch(extraction(), ours)).toBe(false);
		expect(destinationMismatch(same, { account: 'BOMBEROS' })).toBe(false);
	});

	it('is true on another account or tax id', () => {
		const other = extraction({ destinationAccount: '1'.repeat(22) });
		expect(destinationMismatch(other, ours)).toBe(true);
		expect(destinationMismatch(extraction({ destinationTaxId: '20111111112' }), ours)).toBe(true);
	});
});
