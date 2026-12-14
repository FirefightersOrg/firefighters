import { describe, expect, it } from 'vitest';
import { REPORT_EXPORTS } from './report-exports';
import { buildCsv } from './csv-export';
import { parseCsv } from './csv';
import {
	BACKUP_EXPORTS,
	BACKUP_EXPORT_KINDS,
	exportDateInBuenosAires,
	exportFileName,
	isBackupExportKind,
	buenosAiresDateTime,
	currentAward,
	parseExportPeriod,
	snapshotBuyerName
} from './backup-exports';

describe('parseExportPeriod', () => {
	it('rejects impossible calendar dates', () => {
		for (const d of ['2027-02-29', '2027-02-30', '2027-04-31', '2027-13-01']) {
			expect(parseExportPeriod(d, null)).toBeNull();
			expect(parseExportPeriod(null, d)).toBeNull();
		}
		expect(parseExportPeriod('2028-02-29', null)).toEqual({ from: '2028-02-29', to: null });
	});

	it('accepts empty, partial and full periods', () => {
		expect(parseExportPeriod(null, null)).toEqual({ from: null, to: null });
		expect(parseExportPeriod('2027-01-01', '')).toEqual({ from: '2027-01-01', to: null });
		expect(parseExportPeriod('2027-01-01', '2027-01-31')).toEqual({
			from: '2027-01-01',
			to: '2027-01-31'
		});
	});
	it('rejects malformed, impossible and inverted dates', () => {
		expect(parseExportPeriod('01/01/2027', null)).toBeNull();
		expect(parseExportPeriod('2027-13-40', null)).toBeNull();
		expect(parseExportPeriod('2027-02-01', '2027-01-01')).toBeNull();
	});
});

describe('exports', () => {
	it('knows its kinds and the stable orders end in a unique key', () => {
		expect(isBackupExportKind('bonds')).toBe(true);
		expect(isBackupExportKind('frozen-rosters')).toBe(true);
		expect(isBackupExportKind('winners-prizes')).toBe(true);
		expect(isBackupExportKind('prizes')).toBe(false);
		for (const kind of BACKUP_EXPORT_KINDS) {
			expect(BACKUP_EXPORTS[kind].order.at(-1)).toMatch(/^(id|settlement_number|number_value)$/);
		}
	});
	it('builds a CSV from a bond row, keeping exact amounts and neutralizing text', () => {
		const csv = buildCsv(BACKUP_EXPORTS.bonds.columns, [
			{
				id: 'b1',
				kind: 'simple',
				internal_code: '=cmd',
				total_value: '60000.00',
				bond_numbers: [
					{ number_kind: 'base', number_value: 7, released_at: null },
					{ number_kind: 'associated', number_value: 4878, released_at: '2027-01-01' }
				]
			}
		]);
		const [header, line] = csv.replace('﻿', '').split('\r\n');
		expect(header).toContain('total_value');
		expect(line).toContain("'=cmd");
		expect(line).toContain('60000.00');
		expect(line).toContain('base:7');
		expect(line).not.toContain('4878');
	});
	it('exports the correction links and settlement corrections', () => {
		const header = (kind: (typeof BACKUP_EXPORT_KINDS)[number]) =>
			BACKUP_EXPORTS[kind].columns.map((c) => c.header);
		expect(header('payments')).toContain('replaces_payment_id');
		expect(BACKUP_EXPORTS.payments.select).toContain('replaces_payment_id');
		expect(header('collector-ledger')).toContain('corrects_sale_id');
		expect(BACKUP_EXPORTS['collector-ledger'].select).toContain('corrects_sale_id');
		// SAN-107/108: reference entries and compensation links survive a backup.
		expect(header('collector-ledger')).toEqual(
			expect.arrayContaining(['affects_balance', 'original_entry_id'])
		);
		const def = BACKUP_EXPORTS['settlement-corrections'];
		expect(def.order).toEqual(['created_at', 'id']);
		expect(def.campaignColumn).toBe('settlements.campaign_id');
		const csv = buildCsv(def.columns, [
			{
				id: 'k1',
				settlement_id: 's1',
				commission_delta: '-150.00',
				cash_retained_delta: '25.50',
				reason: '=HYPERLINK("x")',
				created_by: 'u1',
				created_at: '2027-05-01T00:00:00Z',
				settlements: { settlement_number: 7, collector_id: 'c1' }
			}
		]);
		const [head, line] = csv.replace('﻿', '').split('\r\n');
		expect(head).toContain('cash_retained_delta');
		expect(line).toContain('-150.00');
		expect(line).toContain('25.50');
		expect(line).toContain("'=HYPERLINK");
	});
	it('names files by kind, campaign and day', () => {
		expect(exportFileName('payments', 'c1', '2027-05-01')).toBe('payments-c1-2027-05-01.csv');
	});
});

describe('frozen roster export mapping', () => {
	const row = {
		id: 'e1',
		draw_roster_id: 'r1',
		bond_id: 'b1',
		bond_number_id: 'n2',
		bond_numbers: { number_kind: 'associated', source_base_number_id: 'n1' },
		number_value: 42,
		eligible: false,
		ineligibility_reason: '=not_sold',
		buyer_snapshot: {
			id: 'by1',
			first_name: 'Ana',
			last_name: '-Perez',
			business_name: null,
			document_number: '30111222',
			tax_id: null
		},
		collector_snapshot: { id: 'c1', display_name: '@Cobrador' },
		draw_rosters: {
			id: 'r1',
			status: 'frozen',
			// 2027-03-01 01:30 UTC is still 28 February in Buenos Aires.
			frozen_at: '2027-03-01T01:30:00+00:00',
			draws: { id: 'd1', name: '+Sorteo 1', draw_type: 'monthly', draw_date: '2027-03-05' }
		}
	};
	it('maps draw, roster, number, snapshots and neutralizes text', () => {
		const rows = parseCsv(buildCsv(BACKUP_EXPORTS['frozen-rosters'].columns, [row])).map(
			(r) => r.cells
		);
		const get = (h: string) => rows[1]![rows[0]!.indexOf(h)];
		expect(get('draw_id')).toBe('d1');
		expect(get('roster_id')).toBe('r1');
		expect(get('draw_name')).toBe("'+Sorteo 1");
		expect(get('draw_date')).toBe('2027-03-05');
		expect(get('frozen_at')).toBe('2027-02-28 22:30:00');
		expect(get('number')).toBe('42');
		expect(get('bond_number_id')).toBe('n2');
		expect(get('number_kind')).toBe('associated');
		expect(get('source_base_number_id')).toBe('n1');
		expect(get('ineligibility_reason')).toBe("'=not_sold");
		expect(get('buyer')).toBe("'-Perez, Ana");
		expect(get('buyer_document')).toBe('30111222');
		expect(get('collector')).toBe("'@Cobrador");
	});
	it('tolerates empty snapshots and bad timestamps', () => {
		const rows = parseCsv(
			buildCsv(BACKUP_EXPORTS['frozen-rosters'].columns, [
				{ ...row, buyer_snapshot: {}, collector_snapshot: {} }
			])
		).map((r) => r.cells);
		expect(rows[1]![rows[0]!.indexOf('buyer')]).toBe('');
		expect(snapshotBuyerName({})).toBeNull();
		expect(snapshotBuyerName({ business_name: 'ACME', first_name: 'x' })).toBe('ACME');
		expect(buenosAiresDateTime(null)).toBeNull();
		expect(buenosAiresDateTime('garbage')).toBeNull();
	});
});

describe('exportDateInBuenosAires', () => {
	it('uses the Buenos Aires date, not the UTC date', () => {
		// 2027-05-02T01:30Z is still 2027-05-01 22:30 in Buenos Aires (UTC-3).
		expect(exportDateInBuenosAires(new Date('2027-05-02T01:30:00Z'))).toBe('2027-05-01');
		expect(exportDateInBuenosAires(new Date('2027-05-02T03:00:00Z'))).toBe('2027-05-02');
	});

	it('exports winners and prizes: winning number, current award and counts (SAN-92)', () => {
		const row = {
			id: 'p1',
			draw_id: 'd1',
			position: 1,
			name: '=Auto',
			description: null,
			status: 'delivered',
			excludes_from_consolation: true,
			annulled_at: null,
			annul_reason: null,
			draws: {
				id: 'd1',
				campaign_id: 'c',
				name: 'Final',
				draw_type: 'final',
				draw_date: '2027-12-20',
				status: 'completed'
			},
			winning_numbers: {
				number_value: 68,
				result_status: 'eligible_winner',
				matched_roster_entry_id: 'e1',
				loaded_at: '2027-12-20T15:00:00Z',
				notes: null
			},
			prize_awards: [
				{
					id: 'a0',
					status: 'annulled',
					bond_id: 'b0',
					buyer_id: 'u0',
					collector_id: 'k0',
					awarded_at: '2027-12-20T15:01:00Z',
					delivered_at: null,
					notes: null,
					annul_reason: 'Error'
				},
				{
					id: 'a1',
					status: 'delivered',
					bond_id: 'b1',
					buyer_id: 'u1',
					collector_id: 'k1',
					awarded_at: '2027-12-20T15:05:00Z',
					delivered_at: '2027-12-21T13:00:00Z',
					notes: 'Entregado',
					annul_reason: null
				}
			],
			prize_delivery_reversals: [{ id: 'r1' }]
		};
		const [header, line] = parseCsv(buildCsv(BACKUP_EXPORTS['winners-prizes'].columns, [row])).map(
			(r) => r.cells
		);
		const cells = Object.fromEntries(header!.map((h, i) => [h.replace(/^\uFEFF/, ''), line![i]]));
		expect(cells).toMatchObject({
			draw_id: 'd1',
			draw_status: 'completed',
			prize: "'=Auto",
			prize_status: 'delivered',
			winning_number: '68',
			result_status: 'eligible_winner',
			winner_loaded_at: '2027-12-20 12:00:00',
			award_id: 'a1',
			award_status: 'delivered',
			bond_id: 'b1',
			delivered_at: '2027-12-21 10:00:00',
			awards_count: '2',
			delivery_reversals_count: '1'
		});
		expect(BACKUP_EXPORTS['winners-prizes'].permissions).toEqual(['draw.view']);
	});
	it('picks the live award, else the latest annulled one, else none', () => {
		expect(currentAward(null)).toBeNull();
		expect(currentAward([])).toBeNull();
		expect(
			currentAward([
				{ id: 'old', status: 'annulled', awarded_at: '2027-01-01T00:00:00Z' },
				{ id: 'new', status: 'annulled', awarded_at: '2027-02-01T00:00:00Z' }
			])?.id
		).toBe('new');
		expect(currentAward({ id: 'only', status: 'awarded' })?.id).toBe('only');
	});
});

/** Payer privacy (SAN-216, docs/received-money-design.md 8.5): backups never carry payer data. */
const FORBIDDEN_TABLES = ['payer_accounts', 'payer_account_buyers', 'ingestion_events'];
const FORBIDDEN_COLUMNS = [
	'payer_account_id',
	'concept',
	'collector_note',
	'payload',
	'verification_result',
	'payload_hash'
];
const FORBIDDEN_TOKEN = /payer|payload|verification_result|\bconcept\b|collector_note/i;
// A select-list token is a column when it is a bare identifier (optionally `::text`); embeds are `name(...)`.
const selectedNames = (select: string) =>
	select
		.match(/[a-z_]+!?[a-z_]*\(|[a-z_]+(?=::|,|$|\s|\))/gi)
		?.map((t) => t.replace(/[(!].*$/, '')) ?? [];

describe('backup exports never carry payer data (SAN-216)', () => {
	for (const kind of BACKUP_EXPORT_KINDS) {
		const def = BACKUP_EXPORTS[kind];
		it(`${kind}: no payer table, column, payload or free concept`, () => {
			expect(FORBIDDEN_TABLES).not.toContain(def.table);
			expect(def.select).not.toContain('*');
			const names = selectedNames(def.select);
			for (const forbidden of [...FORBIDDEN_COLUMNS, ...FORBIDDEN_TABLES]) {
				expect(names, `select of ${kind}`).not.toContain(forbidden);
			}
			expect(def.select).not.toMatch(FORBIDDEN_TOKEN);
			expect(def.campaignColumn ?? '').not.toMatch(FORBIDDEN_TOKEN);
			for (const c of def.columns)
				expect(c.header, `column of ${kind}`).not.toMatch(FORBIDDEN_TOKEN);
		});
	}
	it('report export columns carry no payer data either', () => {
		for (const [key, def] of Object.entries(REPORT_EXPORTS)) {
			for (const c of def.columns)
				expect(c.header, `column of ${key}`).not.toMatch(FORBIDDEN_TOKEN);
		}
	});
});

describe('received money backups (SAN-216)', () => {
	const headers = (kind: (typeof BACKUP_EXPORT_KINDS)[number]) =>
		BACKUP_EXPORTS[kind].columns.map((c) => c.header);
	it('keeps what a restore needs: operation number, receiving account, amounts as text', () => {
		const def = BACKUP_EXPORTS['received-movements'];
		expect(headers('received-movements')).toEqual(
			expect.arrayContaining(['operation_number', 'receiving_account', 'gross_amount', 'status'])
		);
		expect(def.select).toContain('gross_amount::text');
		expect(def.permissions).toEqual(['movement.view']);
		expect(BACKUP_EXPORTS['received-movements-unassigned'].scope).toBe('unassigned');
		expect(BACKUP_EXPORTS['movement-allocations-unassigned'].scope).toBe('unassigned');
		expect(BACKUP_EXPORTS['movement-settings'].scope).toBe('global');
		expect(BACKUP_EXPORTS['movement-claims'].campaignColumn).toBe('sales.campaign_id');
		expect(BACKUP_EXPORTS['movement-allocations'].campaignColumn).toBe(
			'received_movements.campaign_id'
		);
	});
	it('movement settings carry the legacy cutover flag (SAN-218)', () => {
		for (const c of ['legacy_payments_enabled', 'legacy_cutover_at', 'legacy_cutover_by']) {
			expect(headers('movement-settings')).toContain(c);
			expect(BACKUP_EXPORTS['movement-settings'].select).toContain(c);
		}
	});
	it('payments carry the movement and confirmation columns', () => {
		for (const c of [
			'received_movement_id',
			'paid_at',
			'confirmed_at',
			'confirmed_by',
			'rendered_at',
			'counts_from_date',
			'counts_from_date_overridden'
		]) {
			expect(headers('payments')).toContain(c);
			expect(BACKUP_EXPORTS.payments.select).toContain(c);
		}
	});
	it('every column key comes from the select list', () => {
		for (const kind of ['received-movements', 'movement-allocations', 'movement-claims'] as const) {
			const probe = Object.fromEntries(
				selectedNames(BACKUP_EXPORTS[kind].select).map((n) => [n, `v_${n}`])
			);
			const csv = buildCsv(BACKUP_EXPORTS[kind].columns, [
				{ ...probe, installments: [], received_movements: {}, sales: {} }
			]);
			expect(csv).toContain(`v_`);
		}
	});
	it('serializes claim installments as JSON and neutralizes free text', () => {
		const csv = buildCsv(BACKUP_EXPORTS['movement-claims'].columns, [
			{
				id: 'c1',
				installments: [{ installment_id: 'i1', amount: '100.00' }],
				status_reason: '=x',
				sales: { campaign_id: 'camp' }
			}
		]);
		expect(csv).toContain('installment_id');
		expect(csv).toContain("'=x");
		expect(csv).toContain('camp');
	});
});
