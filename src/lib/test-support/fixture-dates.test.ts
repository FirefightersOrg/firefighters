import { describe, expect, it } from 'vitest';
import {
	addDays,
	addMonthsClamped,
	firstDueWithOverdue,
	installmentDueDates,
	overdueCount,
	sameMonth
} from './fixture-dates';

describe('addDays / addMonthsClamped', () => {
	it('crosses month and year boundaries', () => {
		expect(addDays('2026-12-01', -1)).toBe('2026-11-30');
		expect(addDays('2026-12-31', 1)).toBe('2027-01-01');
		expect(addDays('2026-12-01', -31)).toBe('2026-10-31');
	});
	it('clamps to the end of shorter months', () => {
		expect(addMonthsClamped('2026-10-31', 1)).toBe('2026-11-30');
		expect(addMonthsClamped('2027-01-31', 1)).toBe('2027-02-28');
		expect(addMonthsClamped('2028-01-31', 1)).toBe('2028-02-29');
		expect(addMonthsClamped('2026-11-30', 3)).toBe('2027-02-28');
		expect(addMonthsClamped('2026-12-15', 2)).toBe('2027-02-15');
	});
});

describe('installmentDueDates', () => {
	it('computes every due date from the first one, not chained', () => {
		expect(installmentDueDates('2026-10-31', 4)).toEqual([
			'2026-10-31',
			'2026-11-30',
			'2026-12-31',
			'2027-01-31'
		]);
	});
});

describe('the SAN-184 regression', () => {
	it('"today - 31 days" yields two overdue installments on 2026-12-01', () => {
		expect(overdueCount('2026-10-31', 3, '2026-12-01')).toBe(2);
	});
});

describe('firstDueWithOverdue', () => {
	const days = [
		'2026-12-01',
		'2026-01-01',
		'2026-03-01',
		'2026-03-28',
		'2026-03-29',
		'2026-03-30',
		'2026-03-31',
		'2026-05-31',
		'2027-02-28',
		'2028-02-29',
		'2028-03-01',
		'2026-12-31'
	];
	it.each(days)('gives exactly 1 overdue installment on %s', (today) => {
		const first = firstDueWithOverdue(today, 1);
		expect(first < today).toBe(true);
		expect(overdueCount(first, 12, today)).toBe(1);
	});
	it.each(days)('gives exactly 2 overdue installments on %s', (today) => {
		expect(overdueCount(firstDueWithOverdue(today, 2), 12, today)).toBe(2);
	});
	it('holds on every day of two years', () => {
		let today = '2026-01-01';
		for (let i = 0; i < 730; i++) {
			for (const n of [1, 2, 3]) {
				expect(overdueCount(firstDueWithOverdue(today, n), 12, today)).toBe(n);
			}
			today = addDays(today, 1);
		}
	});
	it('picks the day before today for one overdue installment', () => {
		expect(firstDueWithOverdue('2026-12-01', 1)).toBe('2026-11-30');
	});
});

describe('sameMonth', () => {
	it('compares year and month', () => {
		expect(sameMonth('2026-12-01', '2026-12-31')).toBe(true);
		expect(sameMonth('2026-11-30', '2026-12-01')).toBe(false);
		expect(sameMonth('2025-12-01', '2026-12-01')).toBe(false);
	});
});
