/**
 * Operational backup exports (pure definitions, SAN-90; docs/backup-operations.md).
 *
 * Each export is a read of one table (RLS applies) in a stable order, written as CSV. Money columns
 * are selected with `::text` so amounts keep their exact two decimals.
 */
import type { CsvColumn } from './csv-export';

export const BACKUP_EXPORT_KINDS = [
	'bonds',
	'payments',
	'settlements',
	'collector-ledger',
	'settlement-corrections',
	'frozen-rosters',
	'winners-prizes',
	'received-movements',
	'received-movements-unassigned',
	'movement-allocations',
	'movement-allocations-unassigned',
	'movement-claims',
	'movement-settings'
] as const;
export type BackupExportKind = (typeof BACKUP_EXPORT_KINDS)[number];

export function isBackupExportKind(value: string): value is BackupExportKind {
	return (BACKUP_EXPORT_KINDS as readonly string[]).includes(value);
}

// eslint-disable-next-line @typescript-eslint/no-explicit-any -- loose rows come from PostgREST
export type ExportRow = Record<string, any>;

export interface BackupExportDefinition {
	kind: BackupExportKind;
	label: string;
	table: string;
	/** PostgREST select list (money cast to text, embeds for readable names). */
	select: string;
	/** Stable total order: unique tiebreaker last, so keyset pages never skip or repeat rows. Every column must be in `select` and non-null. */
	order: readonly string[];
	/** Permissions required besides `report.export` (all of them). */
	permissions: readonly (
		| 'bond.view'
		| 'payment.view'
		| 'settlement.view'
		| 'collector.ledger.view'
		| 'draw.view'
		| 'movement.view'
		| 'sale.view'
	)[];
	/**
	 * Campaign filter column when the table has no `campaign_id` of its own (a dotted PostgREST
	 * path through `!inner` embeds in `select`). Defaults to `campaign_id`.
	 */
	campaignColumn?: string;
	/**
	 * Which rows the export takes: those of the campaign (default), those whose `campaignColumn` is
	 * null (movements still unidentified, SAN-216) or all rows regardless of the campaign (the single
	 * `movement_settings` row).
	 */
	scope?: 'campaign' | 'unassigned' | 'global';
	/** Extra equality filters (column path -> value), e.g. only frozen rosters. */
	filters?: Readonly<Record<string, string>>;
	/** Column filtered by the optional `from`/`to` period (date or timestamp). */
	periodColumn?: string;
	columns: readonly CsvColumn<ExportRow>[];
}

const col = (header: string, key: string, text = false): CsvColumn<ExportRow> => ({
	header,
	text,
	value: (r) => r[key]
});
/** Buenos Aires wall-clock `YYYY-MM-DD HH:mm:ss` of a timestamptz (Argentina has no DST). */
const BA_FORMAT = new Intl.DateTimeFormat('en-CA', {
	timeZone: 'America/Argentina/Buenos_Aires',
	year: 'numeric',
	month: '2-digit',
	day: '2-digit',
	hour: '2-digit',
	minute: '2-digit',
	second: '2-digit',
	hourCycle: 'h23'
});
export function buenosAiresDateTime(value: unknown): string | null {
	if (typeof value !== 'string' || value === '') return null;
	const d = new Date(value);
	if (Number.isNaN(d.getTime())) return null;
	const p = Object.fromEntries(BA_FORMAT.formatToParts(d).map((x) => [x.type, x.value]));
	return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}:${p.second}`;
}

/** Buyer display name from a roster snapshot: business name, else "last, first". */
export function snapshotBuyerName(buyer: ExportRow | null | undefined): string | null {
	if (!buyer) return null;
	if (buyer.business_name) return String(buyer.business_name);
	const name = [buyer.last_name, buyer.first_name].filter(Boolean).join(', ');
	return name || null;
}

/** A to-one embed may come back as an object or a one-element array, depending on the FK. */
const one = (value: unknown): ExportRow | null =>
	Array.isArray(value)
		? ((value[0] as ExportRow | undefined) ?? null)
		: ((value as ExportRow) ?? null);

/**
 * The award a prize resolved to: its live (awarded/delivered) award, else the most recent one
 * (annulled), else none. A prize has at most one live award.
 */
export function currentAward(awards: unknown): ExportRow | null {
	const list = (Array.isArray(awards) ? awards : awards ? [awards] : []) as ExportRow[];
	const live = list.find((a) => a.status !== 'annulled');
	if (live) return live;
	return (
		[...list].sort((a, b) => String(b.awarded_at).localeCompare(String(a.awarded_at)))[0] ?? null
	);
}

const nested = (header: string, a: string, b: string, text = true): CsvColumn<ExportRow> => ({
	header,
	text,
	value: (r) => r[a]?.[b]
});

const MOVEMENT_COLUMNS: readonly CsvColumn<ExportRow>[] = [
	col('movement_id', 'id'),
	col('campaign_id', 'campaign_id'),
	col('source', 'source'),
	col('source_ref', 'source_ref', true),
	col('direction', 'direction'),
	col('method', 'method'),
	col('gross_amount', 'gross_amount'),
	col('provider_fee', 'provider_fee'),
	col('net_amount', 'net_amount'),
	col('currency', 'currency'),
	col('paid_at', 'paid_at'),
	col('paid_at_precision', 'paid_at_precision'),
	col('operation_number', 'operation_number', true),
	col('receiving_account', 'receiving_account', true),
	col('collector_id', 'collector_id'),
	col('registered_at', 'registered_at'),
	col('custody', 'custody'),
	col('verification', 'verification'),
	col('verified_at', 'verified_at'),
	col('status', 'status'),
	col('needs_review', 'needs_review'),
	col('review_reason', 'review_reason', true),
	col('review_discrepancy', 'review_discrepancy'),
	col('reversed_at', 'reversed_at'),
	col('reversed_by', 'reversed_by'),
	col('reversal_reason', 'reversal_reason', true),
	col('created_by', 'created_by'),
	col('created_at', 'created_at'),
	col('updated_at', 'updated_at')
];
// Payer privacy (SAN-216, docs/received-money-design.md 8.5): never `payer_account_id`, `concept`
// (free text that often holds the payer's name) nor the collector's free note.
const MOVEMENT_SELECT =
	'id, campaign_id, source, source_ref, direction, method, gross_amount::text, provider_fee::text, net_amount::text, currency, paid_at, paid_at_precision, operation_number, receiving_account, collector_id, registered_at, custody, verification, verified_at, status, needs_review, review_reason, review_discrepancy, reversed_at, reversed_by, reversal_reason, created_by, created_at, updated_at';

const ALLOCATION_COLUMNS: readonly CsvColumn<ExportRow>[] = [
	col('allocation_id', 'id'),
	col('movement_id', 'movement_id'),
	{ header: 'movement_campaign_id', value: (r) => r.received_movements?.campaign_id },
	col('kind', 'kind'),
	col('status', 'status'),
	col('method', 'method'),
	col('amount', 'amount'),
	col('sale_id', 'sale_id'),
	col('installment_id', 'installment_id'),
	col('payment_plan_id', 'payment_plan_id'),
	col('payment_id', 'payment_id'),
	col('identified_by', 'identified_by'),
	col('identified_at', 'identified_at'),
	col('reason', 'reason', true),
	col('refund_reference', 'refund_reference', true),
	col('returned_at', 'returned_at'),
	col('released_by', 'released_by'),
	col('released_at', 'released_at'),
	col('release_reason', 'release_reason', true),
	col('created_at', 'created_at'),
	col('updated_at', 'updated_at')
];
const ALLOCATION_SELECT =
	'id, movement_id, kind, sale_id, installment_id, payment_plan_id, amount::text, status, method, identified_by, identified_at, reason, refund_reference, returned_at, payment_id, released_by, released_at, release_reason, created_at, updated_at, received_movements!inner(campaign_id)';

export const BACKUP_EXPORTS: Record<BackupExportKind, BackupExportDefinition> = {
	bonds: {
		kind: 'bonds',
		label: 'Bonos de la campaña',
		table: 'bonds',
		select:
			'id, kind, origin, internal_code, barcode, commercial_status, financial_status_snapshot, current_collector_id, current_buyer_id, commercial_unit_count, total_value::text, annulled_at, annul_reason, created_at, bond_numbers(number_value, number_kind, released_at)',
		order: ['created_at', 'id'],
		permissions: ['bond.view'],
		columns: [
			col('bond_id', 'id'),
			col('kind', 'kind'),
			col('origin', 'origin'),
			col('internal_code', 'internal_code', true),
			col('barcode', 'barcode', true),
			col('commercial_status', 'commercial_status'),
			col('financial_status', 'financial_status_snapshot'),
			col('collector_id', 'current_collector_id'),
			col('buyer_id', 'current_buyer_id'),
			col('commercial_unit_count', 'commercial_unit_count'),
			col('total_value', 'total_value'),
			{
				header: 'numbers',
				value: (r) =>
					(r.bond_numbers ?? [])
						.filter((n: ExportRow) => !n.released_at)
						.map((n: ExportRow) => `${n.number_kind}:${n.number_value}`)
						.join(' ')
			},
			col('annulled_at', 'annulled_at'),
			col('annul_reason', 'annul_reason', true),
			col('created_at', 'created_at')
		]
	},
	payments: {
		kind: 'payments',
		label: 'Pagos por período',
		table: 'payments',
		select:
			'id, sale_id, collector_id, buyer_id, settlement_id, replaces_payment_id, amount::text, payment_method, payment_date, status, created_at, annulled_at, annulment_reason, received_movement_id, paid_at, confirmed_at, confirmed_by, rendered_at, counts_from_date, counts_from_date_overridden',
		order: ['payment_date', 'created_at', 'id'],
		permissions: ['payment.view'],
		periodColumn: 'payment_date',
		columns: [
			col('payment_id', 'id'),
			col('payment_date', 'payment_date'),
			col('amount', 'amount'),
			col('method', 'payment_method'),
			col('status', 'status'),
			col('sale_id', 'sale_id'),
			col('collector_id', 'collector_id'),
			col('buyer_id', 'buyer_id'),
			col('settlement_id', 'settlement_id'),
			col('replaces_payment_id', 'replaces_payment_id'),
			col('created_at', 'created_at'),
			col('annulled_at', 'annulled_at'),
			col('annulment_reason', 'annulment_reason', true),
			col('received_movement_id', 'received_movement_id'),
			col('paid_at', 'paid_at'),
			col('confirmed_at', 'confirmed_at'),
			col('confirmed_by', 'confirmed_by'),
			col('rendered_at', 'rendered_at'),
			col('counts_from_date', 'counts_from_date'),
			col('counts_from_date_overridden', 'counts_from_date_overridden')
		]
	},
	settlements: {
		kind: 'settlements',
		label: 'Rendiciones',
		table: 'settlements',
		select:
			'id, settlement_number, collector_id, status, opened_at, closed_at, total_cash::text, total_transfer::text, total_amount::text, commission_amount::text, commission_paid_amount::text, net_to_firefighters::text, notes, collectors(display_name)',
		order: ['settlement_number', 'id'],
		permissions: ['settlement.view'],
		columns: [
			col('settlement_id', 'id'),
			col('settlement_number', 'settlement_number'),
			col('collector_id', 'collector_id'),
			nested('collector', 'collectors', 'display_name'),
			col('status', 'status'),
			col('opened_at', 'opened_at'),
			col('closed_at', 'closed_at'),
			col('total_cash', 'total_cash'),
			col('total_transfer', 'total_transfer'),
			col('total_amount', 'total_amount'),
			col('commission_amount', 'commission_amount'),
			col('commission_paid_amount', 'commission_paid_amount'),
			col('net_to_firefighters', 'net_to_firefighters'),
			col('notes', 'notes', true)
		]
	},
	'collector-ledger': {
		kind: 'collector-ledger',
		label: 'Cuentas corrientes de cobradores',
		table: 'collector_ledger_entries',
		select:
			'id, collector_id, settlement_id, payment_id, corrects_sale_id, original_entry_id, entry_type, direction, amount::text, affects_balance, status, occurred_at, reason, annulled_at, annul_reason, collectors(display_name)',
		order: ['collector_id', 'occurred_at', 'id'],
		permissions: ['collector.ledger.view'],
		periodColumn: 'occurred_at',
		columns: [
			col('entry_id', 'id'),
			col('collector_id', 'collector_id'),
			nested('collector', 'collectors', 'display_name'),
			col('occurred_at', 'occurred_at'),
			col('entry_type', 'entry_type'),
			col('direction', 'direction'),
			col('amount', 'amount'),
			col('affects_balance', 'affects_balance'),
			col('status', 'status'),
			col('settlement_id', 'settlement_id'),
			col('payment_id', 'payment_id'),
			col('corrects_sale_id', 'corrects_sale_id'),
			col('original_entry_id', 'original_entry_id'),
			col('reason', 'reason', true),
			col('annulled_at', 'annulled_at'),
			col('annul_reason', 'annul_reason', true)
		]
	},
	'frozen-rosters': {
		kind: 'frozen-rosters',
		label: 'Padrones congelados',
		table: 'draw_roster_entries',
		// Only frozen rosters (never generated/superseded). The campaign hangs off the draw.
		select:
			'id, draw_roster_id, bond_id, bond_number_id, number_value, eligible, ineligibility_reason, buyer_snapshot, collector_snapshot, bond_numbers!inner(number_kind, source_base_number_id), draw_rosters!inner(id, status, frozen_at, draws!inner(id, campaign_id, name, draw_type, draw_date))',
		// (draw_roster_id, number_value) is unique, so the order is total.
		order: ['draw_roster_id', 'number_value'],
		permissions: ['draw.view'],
		campaignColumn: 'draw_rosters.draws.campaign_id',
		filters: { 'draw_rosters.status': 'frozen' },
		columns: [
			{ header: 'draw_id', value: (r) => r.draw_rosters?.draws?.id },
			{ header: 'draw_name', text: true, value: (r) => r.draw_rosters?.draws?.name },
			{ header: 'draw_type', value: (r) => r.draw_rosters?.draws?.draw_type },
			{ header: 'draw_date', value: (r) => r.draw_rosters?.draws?.draw_date },
			col('roster_id', 'draw_roster_id'),
			{ header: 'frozen_at', value: (r) => buenosAiresDateTime(r.draw_rosters?.frozen_at) },
			col('number', 'number_value'),
			col('bond_id', 'bond_id'),
			col('bond_number_id', 'bond_number_id'),
			{ header: 'number_kind', value: (r) => r.bond_numbers?.number_kind },
			{ header: 'source_base_number_id', value: (r) => r.bond_numbers?.source_base_number_id },
			col('eligible', 'eligible'),
			col('ineligibility_reason', 'ineligibility_reason', true),
			{ header: 'buyer_id', value: (r) => r.buyer_snapshot?.id },
			{ header: 'buyer', text: true, value: (r) => snapshotBuyerName(r.buyer_snapshot) },
			{ header: 'buyer_document', text: true, value: (r) => r.buyer_snapshot?.document_number },
			{ header: 'buyer_tax_id', text: true, value: (r) => r.buyer_snapshot?.tax_id },
			{ header: 'collector_id', value: (r) => r.collector_snapshot?.id },
			{ header: 'collector', text: true, value: (r) => r.collector_snapshot?.display_name }
		]
	},
	'winners-prizes': {
		kind: 'winners-prizes',
		label: 'Ganadores y premios',
		table: 'prizes',
		// One row per prize of the campaign (annulled ones too), with its winning number and the award
		// it resolved to. The campaign hangs off the draw.
		select:
			'id, draw_id, position, name, description, status, excludes_from_consolation, annulled_at, annul_reason, created_at, draws!inner(id, campaign_id, name, draw_type, draw_date, status), winning_numbers(number_value, result_status, matched_roster_entry_id, loaded_at, notes), prize_awards(id, status, bond_id, buyer_id, collector_id, awarded_at, delivered_at, notes, annulled_at, annul_reason), prize_delivery_reversals(id)',
		// (draw_id, position, id): id makes it total even if two prizes ever share a position.
		order: ['draw_id', 'position', 'id'],
		permissions: ['draw.view'],
		campaignColumn: 'draws.campaign_id',
		columns: [
			{ header: 'draw_id', value: (r) => r.draws?.id },
			{ header: 'draw_name', text: true, value: (r) => r.draws?.name },
			{ header: 'draw_type', value: (r) => r.draws?.draw_type },
			{ header: 'draw_date', value: (r) => r.draws?.draw_date },
			{ header: 'draw_status', value: (r) => r.draws?.status },
			col('prize_id', 'id'),
			col('position', 'position'),
			col('prize', 'name', true),
			col('description', 'description', true),
			col('prize_status', 'status'),
			col('excludes_from_consolation', 'excludes_from_consolation'),
			{ header: 'prize_annulled_at', value: (r) => buenosAiresDateTime(r.annulled_at) },
			col('prize_annul_reason', 'annul_reason', true),
			{ header: 'winning_number', value: (r) => one(r.winning_numbers)?.number_value },
			{ header: 'result_status', value: (r) => one(r.winning_numbers)?.result_status },
			{
				header: 'matched_roster_entry_id',
				value: (r) => one(r.winning_numbers)?.matched_roster_entry_id
			},
			{
				header: 'winner_loaded_at',
				value: (r) => buenosAiresDateTime(one(r.winning_numbers)?.loaded_at)
			},
			{ header: 'winner_notes', text: true, value: (r) => one(r.winning_numbers)?.notes },
			{ header: 'award_id', value: (r) => currentAward(r.prize_awards)?.id },
			{ header: 'award_status', value: (r) => currentAward(r.prize_awards)?.status },
			{ header: 'bond_id', value: (r) => currentAward(r.prize_awards)?.bond_id },
			{ header: 'buyer_id', value: (r) => currentAward(r.prize_awards)?.buyer_id },
			{ header: 'collector_id', value: (r) => currentAward(r.prize_awards)?.collector_id },
			{
				header: 'awarded_at',
				value: (r) => buenosAiresDateTime(currentAward(r.prize_awards)?.awarded_at)
			},
			{
				header: 'delivered_at',
				value: (r) => buenosAiresDateTime(currentAward(r.prize_awards)?.delivered_at)
			},
			{ header: 'delivery_notes', text: true, value: (r) => currentAward(r.prize_awards)?.notes },
			{
				header: 'award_annul_reason',
				text: true,
				value: (r) => currentAward(r.prize_awards)?.annul_reason
			},
			{
				header: 'awards_count',
				value: (r) =>
					Array.isArray(r.prize_awards) ? r.prize_awards.length : r.prize_awards ? 1 : 0
			},
			{
				header: 'delivery_reversals_count',
				value: (r) =>
					Array.isArray(r.prize_delivery_reversals) ? r.prize_delivery_reversals.length : 0
			}
		]
	},
	'settlement-corrections': {
		kind: 'settlement-corrections',
		label: 'Correcciones de rendiciones cerradas',
		table: 'settlement_corrections',
		// The table has no campaign_id: it is filtered through the inner-joined settlement.
		campaignColumn: 'settlements.campaign_id',
		select:
			'id, settlement_id, commission_delta::text, cash_retained_delta::text, reason, created_by, created_at, settlements!inner(campaign_id, settlement_number, collector_id)',
		order: ['created_at', 'id'],
		permissions: ['settlement.view'],
		columns: [
			col('correction_id', 'id'),
			col('settlement_id', 'settlement_id'),
			nested('settlement_number', 'settlements', 'settlement_number', false),
			nested('collector_id', 'settlements', 'collector_id', false),
			col('commission_delta', 'commission_delta'),
			col('cash_retained_delta', 'cash_retained_delta'),
			col('reason', 'reason', true),
			col('created_by', 'created_by'),
			col('created_at', 'created_at')
		]
	},
	'received-movements': {
		kind: 'received-movements',
		label: 'Movimientos recibidos',
		table: 'received_movements',
		select: MOVEMENT_SELECT,
		order: ['created_at', 'id'],
		permissions: ['movement.view'],
		columns: MOVEMENT_COLUMNS
	},
	'received-movements-unassigned': {
		kind: 'received-movements-unassigned',
		label: 'Movimientos recibidos sin campaña (sin identificar)',
		table: 'received_movements',
		select: MOVEMENT_SELECT,
		order: ['created_at', 'id'],
		permissions: ['movement.view'],
		scope: 'unassigned',
		columns: MOVEMENT_COLUMNS
	},
	'movement-allocations': {
		kind: 'movement-allocations',
		label: 'Asignaciones de movimientos',
		table: 'movement_allocations',
		select: ALLOCATION_SELECT,
		order: ['created_at', 'id'],
		permissions: ['movement.view'],
		campaignColumn: 'received_movements.campaign_id',
		columns: ALLOCATION_COLUMNS
	},
	'movement-allocations-unassigned': {
		kind: 'movement-allocations-unassigned',
		label: 'Asignaciones de movimientos sin campaña',
		table: 'movement_allocations',
		select: ALLOCATION_SELECT,
		order: ['created_at', 'id'],
		permissions: ['movement.view'],
		campaignColumn: 'received_movements.campaign_id',
		scope: 'unassigned',
		columns: ALLOCATION_COLUMNS
	},
	'movement-claims': {
		kind: 'movement-claims',
		label: 'Avisos de transferencia',
		table: 'movement_claims',
		// The table has no campaign_id: it hangs off the claimed sale (read through its RLS, hence sale.view).
		select:
			'id, claimed_by, collector_id, operation_number, claimed_amount::text, claimed_paid_at, sale_id, installments, status, match_kind, movement_id, ambiguous, match_note, matched_at, request_id, status_reason, closed_by, closed_at, created_at, updated_at, sales!inner(campaign_id)',
		order: ['created_at', 'id'],
		permissions: ['movement.view', 'sale.view'],
		campaignColumn: 'sales.campaign_id',
		columns: [
			col('claim_id', 'id'),
			nested('campaign_id', 'sales', 'campaign_id', false),
			col('sale_id', 'sale_id'),
			col('collector_id', 'collector_id'),
			col('claimed_by', 'claimed_by'),
			col('operation_number', 'operation_number', true),
			col('claimed_amount', 'claimed_amount'),
			col('claimed_paid_at', 'claimed_paid_at'),
			{ header: 'installments', text: true, value: (r) => JSON.stringify(r.installments ?? []) },
			col('status', 'status'),
			col('match_kind', 'match_kind'),
			col('movement_id', 'movement_id'),
			col('ambiguous', 'ambiguous'),
			col('match_note', 'match_note'),
			col('matched_at', 'matched_at'),
			col('request_id', 'request_id', true),
			col('status_reason', 'status_reason', true),
			col('closed_by', 'closed_by'),
			col('closed_at', 'closed_at'),
			col('created_at', 'created_at'),
			col('updated_at', 'updated_at')
		]
	},
	'movement-settings': {
		kind: 'movement-settings',
		label: 'Configuración de movimientos',
		table: 'movement_settings',
		// One global row (not per campaign): every campaign's backup carries the same row.
		select:
			'id, claim_expiry_days, cash_max_days_without_settlement, match_window_hours, amount_tolerance::text, legacy_payments_enabled, legacy_cutover_at, legacy_cutover_by, updated_by, created_at, updated_at',
		order: ['id'],
		permissions: ['movement.view'],
		scope: 'global',
		columns: [
			col('id', 'id'),
			col('claim_expiry_days', 'claim_expiry_days'),
			col('cash_max_days_without_settlement', 'cash_max_days_without_settlement'),
			col('match_window_hours', 'match_window_hours'),
			col('amount_tolerance', 'amount_tolerance'),
			col('legacy_payments_enabled', 'legacy_payments_enabled'),
			col('legacy_cutover_at', 'legacy_cutover_at'),
			col('legacy_cutover_by', 'legacy_cutover_by'),
			col('updated_by', 'updated_by'),
			col('created_at', 'created_at'),
			col('updated_at', 'updated_at')
		]
	}
};

const DATE = /^\d{4}-\d{2}-\d{2}$/;

/** `from`/`to` are inclusive `YYYY-MM-DD` dates (Argentina local dates). Null when malformed. */
export function parseExportPeriod(
	from: string | null,
	to: string | null
): { from: string | null; to: string | null } | null {
	// Date.parse normalizes overflow dates (2027-02-30 -> 2027-03-02), so require a round trip.
	const ok = (v: string | null) => {
		if (v === null || v === '') return true;
		if (!DATE.test(v)) return false;
		const d = new Date(`${v}T00:00:00Z`);
		return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === v;
	};
	if (!ok(from) || !ok(to)) return null;
	const f = from || null;
	const t = to || null;
	if (f && t && f > t) return null;
	return { from: f, to: t };
}

/** Buenos Aires calendar date (YYYY-MM-DD) of `now`, for export file names (not the UTC date). */
export function exportDateInBuenosAires(now: Date = new Date()): string {
	return new Intl.DateTimeFormat('en-CA', {
		timeZone: 'America/Argentina/Buenos_Aires',
		year: 'numeric',
		month: '2-digit',
		day: '2-digit'
	}).format(now);
}

export function exportFileName(kind: BackupExportKind, campaignId: string, today: string): string {
	return `${kind}-${campaignId}-${today}.csv`;
}

/** Procedure before risky operations (docs/backup-operations.md). */
export const RISKY_OPERATION_STEPS = [
	'Exportar los datos críticos (exportaciones de respaldo).',
	'Registrar el motivo de la operación.',
	'Ejecutarla en un entorno de prueba, si es posible.',
	'Ejecutarla en producción.',
	'Validar los reportes principales.',
	'Registrar el resultado.'
] as const;
