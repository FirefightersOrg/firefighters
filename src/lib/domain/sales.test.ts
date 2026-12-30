import { describe, expect, it } from 'vitest';
import {
	pendingSaleDeadline,
	INSTALLMENT_STATUSES,
	INSTALLMENT_STATUS_LABELS,
	INSTALLMENT_TRANSITIONS,
	PAYMENT_MODE_LABELS,
	PAYMENT_MODES,
	SALE_STATUSES,
	SALE_STATUS_LABELS,
	buildInstallmentSchedule,
	canTransitionInstallment
} from './sales';

describe('sales domain', () => {
	it('mirrors the database CHECK values and labels every one', () => {
		expect(PAYMENT_MODES).toEqual(['full_payment', 'installments']);
		expect(SALE_STATUSES).toEqual(['active', 'annulled', 'pending', 'rejected', 'expired']);
		// SAN-194: only facts are stored; «vencida» and «adelantada» are computed (installment-state.ts).
		expect(INSTALLMENT_STATUSES).toEqual(['pending', 'paid', 'annulled']);
		expect(Object.keys(PAYMENT_MODE_LABELS)).toEqual([...PAYMENT_MODES]);
		expect(Object.keys(SALE_STATUS_LABELS)).toEqual([...SALE_STATUSES]);
		expect(Object.keys(INSTALLMENT_STATUS_LABELS)).toEqual([...INSTALLMENT_STATUSES]);
	});

	it('builds exact schedules with end-of-month clamping', () => {
		expect(
			buildInstallmentSchedule({
				paymentMode: 'installments',
				firstDueDate: '2027-01-31',
				totalAmount: '300.00',
				installmentCount: 3,
				installmentValue: '100.00',
				commercialUnitCount: 1
			})
		).toEqual([
			{ number: 1, dueDate: '2027-01-31', amount: '100.00' },
			{ number: 2, dueDate: '2027-02-28', amount: '100.00' },
			{ number: 3, dueDate: '2027-03-31', amount: '100.00' }
		]);
	});
	it('uses both commercial units for a pata installment preview', () => {
		expect(
			buildInstallmentSchedule({
				paymentMode: 'installments',
				firstDueDate: '2027-01-01',
				totalAmount: '400.00',
				installmentCount: 2,
				installmentValue: '100.00',
				commercialUnitCount: 2
			})
		).toEqual([
			{ number: 1, dueDate: '2027-01-01', amount: '200.00' },
			{ number: 2, dueDate: '2027-02-01', amount: '200.00' }
		]);
	});

	it('allows exactly the documented installment transitions', () => {
		const allowed = INSTALLMENT_STATUSES.flatMap((from) =>
			INSTALLMENT_STATUSES.filter((to) => canTransitionInstallment(from, to)).map(
				(to) => `${from}->${to}`
			)
		);
		expect(allowed.sort()).toEqual(['pending->paid', 'paid->annulled'].sort());
		expect(INSTALLMENT_TRANSITIONS.annulled).toEqual([]);
	});
});

describe('pending sale deadline (SAN-179)', () => {
	const rule = { expiryDays: 14, warningDays: 3 };
	const sent = '2026-12-01T12:00:00Z';
	const at = (iso: string) => new Date(iso);
	it('expires the expiry days after it was sent', () => {
		expect(pendingSaleDeadline(sent, rule, at('2026-12-02T12:00:00Z'))).toEqual({
			expiresAt: '2026-12-15T12:00:00.000Z',
			state: 'ok',
			daysLeft: 13
		});
	});
	it('warns inside the warning days, rounding the days left up', () => {
		expect(pendingSaleDeadline(sent, rule, at('2026-12-12T13:00:00Z'))).toMatchObject({
			state: 'soon',
			daysLeft: 3
		});
		expect(pendingSaleDeadline(sent, rule, at('2026-12-15T11:00:00Z'))).toMatchObject({
			state: 'soon',
			daysLeft: 1
		});
	});
	it('is overdue from the deadline on', () => {
		expect(pendingSaleDeadline(sent, rule, at('2026-12-15T12:00:00Z'))).toMatchObject({
			state: 'overdue',
			daysLeft: 0
		});
	});
	it('with no warning days it is never «soon»', () => {
		expect(
			pendingSaleDeadline(sent, { expiryDays: 14, warningDays: 0 }, at('2026-12-15T11:00:00Z'))
				.state
		).toBe('ok');
	});
});
