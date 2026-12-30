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
	/** SAN-254: the collector who told administración about it, when someone recorded one. */
	reported_collector_name: string | null;
}
/** SAN-254: the inbox filters beside the status tab. Missing means no filter. */
export interface InboxSearch {
	collectorId?: string | null;
	bondNumber?: number | null;
	q?: string;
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
		reported_collector_id: string | null;
		reported_collector_name: string | null;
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

/** What the screen says when a movement is under review and the reason cannot be shown. */
export const GENERIC_REVIEW_REASON = 'Hay que revisarlo antes de confirmarlo.';

/**
 * The review reasons the database writes (20270154, 20270155), in Spanish. `payer` marks the ones
 * that reveal something about who paid: those are shown only with `payer.view`, and everyone else
 * reads the generic sentence (Santi, review of #239).
 */
const REVIEW_REASONS: Record<string, { text: string; payer?: true }> = {
	'Two claims for the same movement': { text: 'Dos cobradores avisaron esta misma transferencia.' },
	'Weak claim match: the payer is linked to a buyer of another collector': {
		text: 'Coincidencia débil: la cuenta de quien paga está vinculada a un comprador de otro cobrador.',
		payer: true
	},
	'Claim disagrees with the existing allocation': {
		text: 'El aviso del cobrador no coincide con la asignación que ya tenía.'
	},
	'Conflicting amount or Buenos Aires payment date': {
		text: 'El importe o la fecha del aviso no coinciden con la transferencia.'
	}
};

/** Spanish text of a review reason; unknown or payer-revealing reasons fall back to the generic one. */
export function reviewReasonText(reason: string | null, canViewPayer: boolean): string {
	const known = reason ? REVIEW_REASONS[reason] : undefined;
	if (!known || (known.payer && !canViewPayer)) return GENERIC_REVIEW_REASON;
	return known.text;
}

/** Release reasons the system writes by itself; the ones a person typed are shown as written. */
const SYSTEM_RELEASE_REASONS: Record<string, { text: string; payer?: true }> = {
	'Claim conflict': { text: 'Liberada porque otro aviso apunta a esta transferencia.' },
	'Weak claim re-evaluated: payer data arrived': {
		text: 'Liberada al llegar los datos de quien paga: la coincidencia débil se revisa de nuevo.',
		payer: true
	},
	'Payer changed': { text: 'Liberada porque cambió la cuenta de quien paga.', payer: true },
	'Payer purged': { text: 'Liberada porque se borraron los datos de quien paga.', payer: true }
};
const GENERIC_RELEASE_REASON = 'Liberada automáticamente para revisarla.';

export function releaseReasonText(reason: string | null, canViewPayer: boolean): string | null {
	if (!reason) return null;
	const system = SYSTEM_RELEASE_REASONS[reason];
	if (!system) return reason;
	return system.payer && !canViewPayer ? GENERIC_RELEASE_REASON : system.text;
}

/** S1-14: pending movements dated on or before the cutoff of a draw whose roster is not frozen yet (design 5.11). */
export interface DrawCutoffAlert {
	drawId: string;
	name: string;
	drawDate: string;
	paymentCutoffAt: string;
	movements: number;
	amount: number;
	/** The part that is collector cash still unprocessed («cobro enviado sin procesar» on the home). */
	cashMovements?: number;
	cashAmount?: number;
}
/** SAN-179: pending movements proposed to a pending sale; they cannot be confirmed until the sale is. */
export interface PendingSaleAlert {
	movements: number;
	sales: number;
	amount: number;
	oldestRegisteredAt: string | null;
}
export interface DrawAlerts {
	beforeCutoff: DrawCutoffAlert[];
	pendingSale: PendingSaleAlert;
}
export const NO_DRAW_ALERTS: DrawAlerts = {
	beforeCutoff: [],
	pendingSale: { movements: 0, sales: 0, amount: 0, oldestRegisteredAt: null }
};
const count = (n: number, one: string, many: string) => `${n} ${n === 1 ? one : many}`;
/** «3 movimientos sin confirmar» / «1 movimiento sin confirmar». */
export const unconfirmedMovements = (n: number) =>
	count(n, 'movimiento sin confirmar', 'movimientos sin confirmar');
/** SAN-179 sentence, neutral Spanish (docs/copy.md). */
export function pendingSaleAlertText(a: PendingSaleAlert): string {
	const moves = count(a.movements, 'movimiento está asignado', 'movimientos están asignados');
	const sales = count(a.sales, 'venta pendiente', 'ventas pendientes');
	return `${moves} a ${sales} de confirmación. No se ${a.movements === 1 ? 'puede' : 'pueden'} confirmar hasta que se confirme la venta, y mientras tanto no ${a.movements === 1 ? 'cuenta' : 'cuentan'} para los sorteos.`;
}

/** SAN-228: a failed automated ingestion event, as the inbox shows it. No payer data. */
export interface FailedIngestionEvent {
	eventId: string;
	source: MovementSource;
	receivedAt: string;
	error: string | null;
	grossAmount: number | null;
	operationNumber: string | null;
}

const INGESTION_ERRORS: [string, string][] = [
	['unsupported currency', 'La moneda no es pesos argentinos.'],
	['unsupported direction', 'No es un ingreso de dinero.'],
	['invalid verification or collector', 'El nivel de verificación o el cobrador no es válido.'],
	['invalid operation number', 'El número de operación no es válido.'],
	[
		'operation number requires receiving account',
		'El número de operación necesita la cuenta receptora.'
	]
];
/** The error of a failed event in Spanish when it is a known code; the raw text otherwise. */
export function ingestionErrorText(error: string | null): string {
	if (!error) return 'Sin detalle del error.';
	return INGESTION_ERRORS.find(([code]) => code === error)?.[1] ?? error;
}
