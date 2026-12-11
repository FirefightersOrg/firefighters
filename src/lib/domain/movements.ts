/**
 * Received movements (design `docs/received-money-design.md`): types and Spanish labels for the
 * administración screens (SAN-213). Labels follow `docs/copy.md`: plain words, no voseo.
 */
export type MovementStatus =
	| 'unidentified'
	| 'identified'
	| 'partially_applied'
	| 'confirmed'
	| 'not_applicable'
	| 'returned'
	| 'reverted';
export type MovementSource =
	'manual' | 'collector_cash' | 'bank_statement' | 'email' | 'mercadopago' | 'legacy';
export type MovementMethod = 'cash' | 'transfer';
export type MovementVerification =
	'unverified' | 'declared' | 'authenticated' | 'provider_confirmed' | 'statement_confirmed';
export type AllocationKind = 'installment' | 'return' | 'not_applicable';
export type AllocationStatus = 'suggested' | 'proposed' | 'applied' | 'released';
export type AllocationMethod =
	| 'rule_operation_number'
	| 'rule_concept_bond'
	| 'rule_amount_window'
	| 'collector_claim'
	| 'collector_claim_window'
	| 'payer_account_suggestion'
	| 'assistant_suggestion'
	| 'manual';
export type ClaimStatus = 'open' | 'matched' | 'conflict' | 'withdrawn' | 'expired';

/** Inbox filter: every pending movement, one status, or the ones waiting for a review. */
export const INBOX_FILTERS = [
	'pending',
	'unidentified',
	'identified',
	'partially_applied',
	'review'
] as const;
export type InboxFilter = (typeof INBOX_FILTERS)[number];
export const INBOX_FILTER_LABELS: Record<InboxFilter, string> = {
	pending: 'Pendientes',
	unidentified: 'Sin identificar',
	identified: 'Identificados',
	partially_applied: 'Aplicados en parte',
	review: 'A revisar'
};
export function parseInboxFilter(value: string | null): InboxFilter {
	return (INBOX_FILTERS as readonly string[]).includes(value ?? '')
		? (value as InboxFilter)
		: 'pending';
}

export const MOVEMENT_SOURCE_LABELS: Record<MovementSource, string> = {
	manual: 'Carga manual',
	collector_cash: 'Efectivo del cobrador',
	bank_statement: 'Extracto bancario',
	email: 'Aviso del banco',
	mercadopago: 'Mercado Pago',
	legacy: 'Registro anterior'
};
export const MOVEMENT_METHOD_LABELS: Record<MovementMethod, string> = {
	cash: 'Efectivo',
	transfer: 'Transferencia'
};
export const MOVEMENT_VERIFICATION_LABELS: Record<MovementVerification, string> = {
	unverified: 'Sin verificar',
	declared: 'Declarado por el cobrador',
	authenticated: 'Aviso del banco verificado',
	provider_confirmed: 'Confirmado por el proveedor',
	statement_confirmed: 'Visto en el extracto'
};
/** How an allocation was identified; the weak window match says so, so nobody trusts it alone. */
export const ALLOCATION_METHOD_LABELS: Record<AllocationMethod, string> = {
	rule_operation_number: 'Coincide el número de operación',
	rule_concept_bond: 'El concepto nombra el bono',
	rule_amount_window: 'Coinciden el importe y la fecha',
	collector_claim: 'Aviso del cobrador con número de operación',
	collector_claim_window: 'Aviso del cobrador por importe y fecha (coincidencia débil)',
	payer_account_suggestion: 'Cuenta conocida de quien paga',
	assistant_suggestion: 'Sugerencia automática',
	manual: 'Asignado por una persona'
};
export const ALLOCATION_KIND_LABELS: Record<AllocationKind, string> = {
	installment: 'Cuota',
	return: 'Devolución',
	not_applicable: 'No corresponde'
};

/** Shape returned by `movement_inbox` (one row per pending movement). */
export interface InboxRow {
	movement_id: string;
	status: MovementStatus;
	needs_review: boolean;
	review_reason: string | null;
	source: MovementSource;
	method: MovementMethod;
	gross_amount: number;
	remainder: number;
	paid_at: string;
	paid_at_precision: 'instant' | 'date_only';
	registered_at: string;
	waiting_days: number;
	operation_number: string | null;
	concept: string | null;
	collector_name: string | null;
	bond_numbers: number[];
	weak_match: boolean;
	has_suggestion: boolean;
}
export type InboxCounts = Record<InboxFilter, number>;

export interface MovementAllocation {
	id: string;
	kind: AllocationKind;
	status: AllocationStatus;
	amount: number;
	method: AllocationMethod;
	reason: string | null;
	refund_reference: string | null;
	sale_id: string | null;
	installment_number: number | null;
	due_date: string | null;
	bond_numbers: number[];
	buyer_name: string | null;
	collector_name: string | null;
	payment_id: string | null;
	identified_at: string;
	released_at: string | null;
	release_reason: string | null;
}
export interface MovementClaim {
	id: string;
	status: ClaimStatus;
	collector_name: string | null;
	operation_number: string | null;
	claimed_amount: number | null;
	claimed_paid_at: string | null;
	match_kind: string | null;
	match_note: string | null;
	ambiguous: boolean;
	sale_id: string;
	bond_numbers: number[];
}
export interface MovementDetail {
	movement: {
		id: string;
		campaign_id: string | null;
		status: MovementStatus;
		needs_review: boolean;
		review_reason: string | null;
		review_discrepancy: boolean;
		source: MovementSource;
		method: MovementMethod;
		gross_amount: number;
		provider_fee: number | null;
		net_amount: number | null;
		remainder: number;
		paid_at: string;
		paid_at_precision: 'instant' | 'date_only';
		registered_at: string;
		operation_number: string | null;
		receiving_account: string | null;
		concept: string | null;
		verification: MovementVerification;
		custody: string | null;
		collector_note: string | null;
		collector_name: string | null;
		reversed_at: string | null;
		reversal_reason: string | null;
	};
	allocations: MovementAllocation[];
	claims: MovementClaim[];
	payer_visible: boolean;
	payer: {
		holder_name: string | null;
		tax_id: string | null;
		cbu: string | null;
		alias: string | null;
		status: string;
	} | null;
}
export interface SaleLookup {
	sale_id: string;
	status: 'active' | 'pending';
	bond_numbers: number[];
	buyer_name: string | null;
	collector_name: string | null;
	installments: {
		id: string;
		number: number;
		due_date: string;
		amount: number;
		open: number;
	}[];
}

/** Pending statuses: the movement still needs a person (identify, confirm or resolve the rest). */
export function isPending(status: MovementStatus): boolean {
	return status === 'unidentified' || status === 'identified' || status === 'partially_applied';
}
/** Proposed installment allocations waiting for confirmation. */
export function proposedAllocations(detail: MovementDetail): MovementAllocation[] {
	return detail.allocations.filter((a) => a.kind === 'installment' && a.status === 'proposed');
}
/** Confirmation needs at least one proposal and no pending review (design 5.9). */
export function canConfirm(detail: MovementDetail): boolean {
	return (
		!detail.movement.needs_review &&
		isPending(detail.movement.status) &&
		proposedAllocations(detail).length > 0
	);
}
