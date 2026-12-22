/** SAN-75 storage contracts; dates remain date-only and snapshots are historical. */
export const DRAW_NAME_MAX = 200;
export const DRAW_REASON_MAX = 1000;
export const DRAW_TYPES = [
	'monthly',
	'extraordinary_full_payment',
	'final',
	'consolation'
] as const;
export type DrawType = (typeof DRAW_TYPES)[number];
export const DRAW_TYPE_LABELS: Record<DrawType, string> = {
	monthly: 'Mensual',
	extraordinary_full_payment: 'Extraordinario por pago total',
	final: 'Final',
	consolation: 'Consuelo'
};
/** Draws that take only fully paid bonds: any stored required installment is ignored (SAN-246). */
export const requiresFullPayment = (type: string) =>
	type === 'final' || type === 'extraordinary_full_payment';
export const DRAW_STATUSES = [
	'scheduled',
	'roster_generated',
	'roster_frozen',
	'completed',
	'closed',
	'annulled'
] as const;
export type DrawStatus = (typeof DRAW_STATUSES)[number];
export const DRAW_STATUS_LABELS: Record<DrawStatus, string> = {
	scheduled: 'Programado',
	roster_generated: 'Padrón generado',
	roster_frozen: 'Padrón congelado',
	completed: 'Realizado',
	closed: 'Cerrado',
	annulled: 'Anulado'
};
/** Common transitions; use canTransitionDraw for the type-specific SAN-117 exception. */
export const DRAW_TRANSITIONS: Record<DrawStatus, readonly DrawStatus[]> = {
	scheduled: ['roster_generated', 'annulled'],
	roster_generated: ['roster_frozen'],
	roster_frozen: ['completed'],
	completed: ['closed'],
	closed: [],
	annulled: []
};
export const canTransitionDraw = (from: DrawStatus, to: DrawStatus, type?: DrawType) =>
	DRAW_TRANSITIONS[from].includes(to) ||
	(from === 'roster_generated' && to === 'annulled' && type === 'extraordinary_full_payment');
export const DRAW_ROSTER_STATUSES = ['generated', 'frozen', 'superseded'] as const;
export type DrawRosterStatus = (typeof DRAW_ROSTER_STATUSES)[number];
export const DRAW_ROSTER_STATUS_LABELS: Record<DrawRosterStatus, string> = {
	generated: 'Generado',
	frozen: 'Congelado',
	superseded: 'Reemplazado'
};
export const DRAW_ROSTER_TRANSITIONS: Record<DrawRosterStatus, readonly DrawRosterStatus[]> = {
	generated: ['frozen', 'superseded'],
	frozen: [],
	superseded: []
};
export const canTransitionDrawRoster = (from: DrawRosterStatus, to: DrawRosterStatus) =>
	DRAW_ROSTER_TRANSITIONS[from].includes(to);
export interface Draw {
	id: string;
	campaignId: string;
	drawType: DrawType;
	name: string;
	drawDate: string;
	paymentCutoffAt: string;
	requiredInstallmentNumber: number | null;
	eligibilityRule: Record<string, unknown>;
	status: DrawStatus;
	createdAt: string;
	createdBy: string;
	updatedAt: string;
	annulledAt: string | null;
	annulledBy: string | null;
	annulReason: string | null;
}
export interface DrawRoster {
	id: string;
	drawId: string;
	status: DrawRosterStatus;
	generatedAt: string;
	generatedBy: string;
	frozenAt: string | null;
	frozenBy: string | null;
	createdAt: string;
	createdBy: string;
	updatedAt: string;
}
export interface DrawRosterEntry {
	id: string;
	drawRosterId: string;
	bondId: string;
	bondNumberId: string;
	numberValue: number;
	buyerSnapshot: Record<string, unknown>;
	collectorSnapshot: Record<string, unknown>;
	eligible: boolean;
	ineligibilityReason: string | null;
	createdAt: string;
	createdBy: string;
}

/** SAN-182: what changed since the roster was generated, from `draw_roster_staleness`. */
export interface StaleRosterCounts {
	changedBonds: number;
	nowEligible: number;
	noLongerEligible: number;
}
const bonds = (n: number) => (n === 1 ? '1 bono' : `${n} bonos`);
/**
 * One sentence for the stale-roster warning, in neutral Spanish (docs/copy.md). The detail names who would
 * enter and who would leave; any other change (buyer, numbers, reason) is covered by the total.
 */
export function staleRosterDetail(s: StaleRosterCounts): string {
	const parts: string[] = [];
	if (s.nowEligible > 0)
		parts.push(
			`${bonds(s.nowEligible)} ${s.nowEligible === 1 ? 'quedaría' : 'quedarían'} habilitado${s.nowEligible === 1 ? '' : 's'}`
		);
	if (s.noLongerEligible > 0)
		parts.push(
			`${bonds(s.noLongerEligible)} ${s.noLongerEligible === 1 ? 'dejaría' : 'dejarían'} de estar habilitado${s.noLongerEligible === 1 ? '' : 's'}`
		);
	const head = `Hubo cambios después de generarlo que afectan a ${bonds(s.changedBonds)}`;
	return parts.length ? `${head}: ${parts.join(' y ')}.` : `${head}.`;
}

/** SAN-183: the form and the database refuse a payment cutoff after the draw day (Buenos Aires). */
export const CUTOFF_AFTER_DRAW = 'El corte de pago no puede ser posterior a la fecha del sorteo.';
