/**
 * SAN-194: an installment STORES only facts (`pending`, `paid`, `annulled`; see `InstallmentStatus`). Two
 * refinements are computed when read, here in TypeScript and in SQL by the stable functions that mirror this module
 * (`installment_is_overdue`, `installment_is_advance`, `installment_display_status`):
 *
 * - vencida: pending and its due date is before today in Buenos Aires.
 * - pagada por adelantado: paid and its last confirmed payment is dated before its due date.
 *
 * Every reader (reports, dashboards, portal, bond and buyer pages, exports) uses these helpers; nobody compares a
 * status with `'overdue'` or `'paid_advance'`.
 */
import type { InstallmentStatus } from './sales';

/** What a screen shows: the stored status, or its computed refinement. Never stored. */
export type InstallmentDisplayStatus = InstallmentStatus | 'overdue' | 'paid_advance';

export const INSTALLMENT_DISPLAY_STATUS_LABELS: Record<InstallmentDisplayStatus, string> = {
	pending: 'Pendiente',
	overdue: 'Vencida',
	paid: 'Pagada',
	paid_advance: 'Pagada por adelantado',
	annulled: 'Anulada'
};

/** Pending and due before `today` (`YYYY-MM-DD`, Buenos Aires). A due date equal to today is not overdue. */
export function isInstallmentOverdue(
	status: InstallmentStatus,
	dueDate: string,
	today: string
): boolean {
	return status === 'pending' && dueDate < today;
}

/** Paid, and the last confirmed payment (`YYYY-MM-DD`; null when there is none) is before the due date. */
export function isInstallmentAdvance(
	status: InstallmentStatus,
	dueDate: string,
	lastPaymentDate: string | null | undefined
): boolean {
	return status === 'paid' && !!lastPaymentDate && lastPaymentDate < dueDate;
}

/** The status a screen shows for a stored one. */
export function installmentDisplayStatus(input: {
	status: InstallmentStatus;
	dueDate: string;
	today: string;
	lastPaymentDate?: string | null;
}): InstallmentDisplayStatus {
	if (isInstallmentOverdue(input.status, input.dueDate, input.today)) return 'overdue';
	if (isInstallmentAdvance(input.status, input.dueDate, input.lastPaymentDate))
		return 'paid_advance';
	return input.status;
}

/** The display status of an overdue installment (as the portal's SQL readers return it). */
export function isDisplayStatusOverdue(status: InstallmentDisplayStatus): boolean {
	return status === 'overdue';
}

/** Still to collect: the display status says so (`pending` or `overdue`). */
export function isDisplayStatusCollectable(status: InstallmentDisplayStatus): boolean {
	return status === 'pending' || status === 'overdue';
}
