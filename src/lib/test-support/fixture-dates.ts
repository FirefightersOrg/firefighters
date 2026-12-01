/**
 * Date helpers for integration fixtures (SAN-184). The database computes "today" itself (Buenos
 * Aires) and cannot be injected, so fixtures must derive their dates from today in a way that
 * yields the intended outcome on ANY day. All dates are `YYYY-MM-DD` strings, no timezone math.
 */

const parse = (date: string) => {
	const [y, m, d] = date.split('-').map(Number) as [number, number, number];
	return { y, m, d };
};

const format = (y: number, m: number, d: number) =>
	`${String(y).padStart(4, '0')}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;

/** `date` shifted by `days` calendar days (negative = past). */
export function addDays(date: string, days: number): string {
	const { y, m, d } = parse(date);
	return new Date(Date.UTC(y, m - 1, d + days)).toISOString().slice(0, 10);
}

/** `date` + `months`, clamped to the last day of the target month (same as Postgres `+ interval`). */
export function addMonthsClamped(date: string, months: number): string {
	const { y, m, d } = parse(date);
	const index = y * 12 + (m - 1) + months;
	const ty = Math.floor(index / 12);
	const tm = (index % 12) + 1;
	const lastDay = new Date(Date.UTC(ty, tm, 0)).getUTCDate();
	return format(ty, tm, Math.min(d, lastDay));
}

/**
 * Due dates of the schedule `sale_register` builds: installment n is `first + (n - 1) months`,
 * each computed from the first due date (not chained), so the month-end clamp does not drift.
 */
export function installmentDueDates(firstDue: string, count: number): string[] {
	return Array.from({ length: count }, (_, i) => addMonthsClamped(firstDue, i));
}

/** Installments past due on `today` (a due date equal to today is not overdue). */
export function overdueCount(firstDue: string, count: number, today: string): number {
	return installmentDueDates(firstDue, count).filter((due) => due < today).length;
}

/**
 * The most recent first due date for which exactly `overdue` installments of a schedule with more
 * than `overdue` installments are past due on `today`. The sale date can be the same day (a first
 * due date may not precede the sale date, and the sale cannot be in the future).
 */
export function firstDueWithOverdue(today: string, overdue: number): string {
	for (let ago = 1; ago <= 31 * (overdue + 1); ago++) {
		const candidate = addDays(today, -ago);
		if (overdueCount(candidate, overdue + 1, today) === overdue) return candidate;
	}
	throw new Error(`no first due date yields ${overdue} overdue installments on ${today}`);
}

/** Whether both dates fall in the same calendar month. */
export function sameMonth(a: string, b: string): boolean {
	return a.slice(0, 7) === b.slice(0, 7);
}
