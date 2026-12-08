import { describe, expect, it } from 'vitest';
import {
	installmentDisplayStatus,
	isDisplayStatusCollectable,
	isDisplayStatusOverdue,
	isInstallmentAdvance,
	isInstallmentOverdue
} from './installment-state';

const TODAY = '2026-11-26';

describe('isInstallmentOverdue (vencida = pending and due before today)', () => {
	it('is overdue only when pending and the due date is before today', () => {
		expect(isInstallmentOverdue('pending', '2026-11-25', TODAY)).toBe(true);
		expect(isInstallmentOverdue('pending', '2026-11-26', TODAY)).toBe(false);
		expect(isInstallmentOverdue('pending', '2026-12-01', TODAY)).toBe(false);
	});
	it('a paid or annulled installment is never overdue', () => {
		expect(isInstallmentOverdue('paid', '2026-01-01', TODAY)).toBe(false);
		expect(isInstallmentOverdue('annulled', '2026-01-01', TODAY)).toBe(false);
	});
});

describe('isInstallmentAdvance (adelantada = paid and last confirmed payment before the due date)', () => {
	it('is advance when the last payment is dated before the due date', () => {
		expect(isInstallmentAdvance('paid', '2026-12-01', '2026-11-30')).toBe(true);
	});
	it('is not advance on or after the due date, without a payment date, or when not paid', () => {
		expect(isInstallmentAdvance('paid', '2026-12-01', '2026-12-01')).toBe(false);
		expect(isInstallmentAdvance('paid', '2026-12-01', '2026-12-05')).toBe(false);
		expect(isInstallmentAdvance('paid', '2026-12-01', null)).toBe(false);
		expect(isInstallmentAdvance('paid', '2026-12-01', undefined)).toBe(false);
		expect(isInstallmentAdvance('pending', '2026-12-01', '2026-11-01')).toBe(false);
	});
});

describe('installmentDisplayStatus', () => {
	const display = (
		status: 'pending' | 'paid' | 'annulled',
		dueDate: string,
		last?: string | null
	) => installmentDisplayStatus({ status, dueDate, today: TODAY, lastPaymentDate: last });
	it('mirrors installment_display_status in SQL', () => {
		expect(display('pending', '2026-11-01')).toBe('overdue');
		expect(display('pending', '2026-12-01')).toBe('pending');
		expect(display('paid', '2026-12-01', '2026-11-20')).toBe('paid_advance');
		expect(display('paid', '2026-11-01', '2026-11-20')).toBe('paid');
		expect(display('paid', '2026-12-01')).toBe('paid');
		expect(display('annulled', '2026-11-01')).toBe('annulled');
	});
	it('says what is still to collect', () => {
		expect(isDisplayStatusOverdue('overdue')).toBe(true);
		expect(isDisplayStatusOverdue('pending')).toBe(false);
		expect(isDisplayStatusCollectable('overdue')).toBe(true);
		expect(isDisplayStatusCollectable('pending')).toBe(true);
		expect(isDisplayStatusCollectable('paid_advance')).toBe(false);
		expect(isDisplayStatusCollectable('annulled')).toBe(false);
	});
});
