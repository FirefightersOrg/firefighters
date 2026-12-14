import { describe, expect, it } from 'vitest';
import { buildCsv } from './csv-export';
import {
	buenosAiresDateTime,
	MOVEMENT_REPORT_EXPORTS,
	MOVEMENT_VIEW_EXPORT_KEYS,
	reconciliationExportRows,
	RECONCILIATION_EXPORT_LIMIT
} from './movement-report-exports';
import { excelCellValue, isReportExportKey, REPORT_EXPORTS } from './report-exports';
import { MOVEMENT_REPORT_VIEWS } from '../report-views';
import type { ReconciliationReport } from './received-money-reports';

const KEYS = Object.keys(MOVEMENT_REPORT_EXPORTS) as (keyof typeof MOVEMENT_REPORT_EXPORTS)[];

// Payer privacy: a header must never name any of these, in Spanish or English.
const FORBIDDEN = [
	/payer/i,
	/pagador/i,
	/quien pag/i,
	/concept/i,
	/payload/i,
	/collector[_ ]?note/i,
	/nota del cobrador/i,
	/cuenta de (origen|quien)/i,
	/titular/i,
	/cuit|cuil|dni/i,
	/cbu|cvu|alias/i,
	/operaci[oó]n/i,
	/operation/i
];

describe('movement report export definitions', () => {
	it('registers one key per tab of the page, all valid report export keys', () => {
		expect(KEYS).toHaveLength(5);
		expect(Object.values(MOVEMENT_VIEW_EXPORT_KEYS).sort()).toEqual([...KEYS].sort());
		expect(Object.keys(MOVEMENT_VIEW_EXPORT_KEYS).sort()).toEqual(
			MOVEMENT_REPORT_VIEWS.map((v) => v.id).sort()
		);
		for (const key of KEYS) {
			expect(isReportExportKey(key)).toBe(true);
			expect(REPORT_EXPORTS[key]).toBe(MOVEMENT_REPORT_EXPORTS[key]);
		}
	});

	it('requires BOTH movement.view and report.view_financial', () => {
		for (const key of KEYS) {
			const def = MOVEMENT_REPORT_EXPORTS[key];
			expect(def.permission).toBe('report.view_financial');
			expect(def.alsoRequires).toEqual(['movement.view']);
		}
	});

	it('has unique Spanish headers and never a payer, concept, payload or note column (privacy guard)', () => {
		for (const key of KEYS) {
			const headers = MOVEMENT_REPORT_EXPORTS[key].columns.map((c) => c.header);
			expect(headers.length).toBeGreaterThan(0);
			expect(new Set(headers).size).toBe(headers.length);
			for (const header of headers) {
				for (const pattern of FORBIDDEN) expect(header, `${key}: ${header}`).not.toMatch(pattern);
			}
		}
	});

	it('exposes no payer data in any cell either, whatever the row carries', () => {
		const leaky = {
			ageBucket: '0_1',
			status: 'identified',
			movementCount: 1,
			remainderTotal: '1.00',
			withoutCampaignCount: 0,
			collectorName: 'Ana',
			paymentCount: 1,
			totalAmount: '1.00',
			concept: 'PAYER-SECRET',
			payerAccountId: 'PAYER-SECRET',
			collectorNote: 'PAYER-SECRET'
		};
		for (const key of KEYS) {
			if (key === 'movement-reconciliation') continue;
			const csv = buildCsv(MOVEMENT_REPORT_EXPORTS[key].columns as never, [leaky]);
			expect(csv).not.toContain('PAYER-SECRET');
		}
	});

	it('says the commission is an estimate', () => {
		const headers = MOVEMENT_REPORT_EXPORTS['movement-confirmed-unsettled'].columns.map(
			(c) => c.header
		);
		expect(headers.find((h) => h.startsWith('Comisión estimada'))).toMatch(/estimaci/);
	});
});

describe('movement report rendering', () => {
	it('writes the inbox aging with Spanish labels and exact amounts', () => {
		const csv = buildCsv(MOVEMENT_REPORT_EXPORTS['movement-inbox-aging'].columns, [
			{
				ageBucket: '8_15',
				status: 'partially_applied',
				movementCount: 2,
				remainderTotal: '1234.50',
				withoutCampaignCount: 1
			}
		]);
		expect(csv).toContain('Antigüedad,Estado,Movimientos,Saldo sin asignar,Sin campaña todavía');
		expect(csv).toContain('8 a 15 días,Aplicado en parte,2,1234.50,1');
	});

	it('neutralizes a collector name that looks like a formula, in CSV and Excel', () => {
		const def = MOVEMENT_REPORT_EXPORTS['movement-cash-in-custody'];
		const row = {
			collectorId: 'c',
			collectorName: '=HYPERLINK("x")',
			movementCount: 2,
			totalAmount: '70.10',
			oldestDaysHeld: 45,
			overdueCount: 1
		};
		expect(buildCsv(def.columns, [row])).toContain('"\'=HYPERLINK(""x"")",2,70.10,45,1');
		const [name, , amount, days] = def.columns;
		expect(excelCellValue(name!, row)).toBe('\'=HYPERLINK("x")');
		expect(excelCellValue(amount!, row)).toBe(70.1);
		expect(excelCellValue(days!, row)).toBe(45);
	});
});

describe('reconciliation export rows', () => {
	const amounts = {
		grossAmount: '100.00',
		appliedInstallments: '60.00',
		proposedInstallments: '0.00',
		returnedAmount: '0.00',
		notApplicableAmount: '0.00',
		remainder: '40.00',
		livePayments: '50.00',
		allocationDifference: '40.00',
		paymentDifference: '-10.00'
	};
	const report = (n: number): ReconciliationReport => ({
		rows: Array.from({ length: n }, (_, i) => ({
			movementId: `m${i}`,
			status: 'confirmed' as const,
			method: 'cash' as const,
			paidAt: '2027-03-01T01:30:00+00:00',
			collectorName: i === 0 ? '+Ana' : null,
			bondNumbers: i === 0 ? [12, 15] : [],
			...amounts
		})),
		totals: { movementCount: 7, ...amounts }
	});

	it('lists the differing movements and ends with the campaign total', () => {
		const rows = reconciliationExportRows(report(2));
		expect(rows).toHaveLength(3);
		expect(rows[0]).toMatchObject({
			label: 'N.º 12, N.º 15',
			status: 'Confirmado',
			method: 'Efectivo',
			paidAt: '2027-02-28 22:30',
			collectorName: '+Ana'
		});
		expect(rows[1]).toMatchObject({ label: 'Sin bonos', collectorName: 'Sin cobrador' });
		expect(rows[2]!.label).toBe('Total de la campaña (7 movimientos)');
	});

	it('says so in the total row when the list is capped at the reader maximum', () => {
		const rows = reconciliationExportRows(report(RECONCILIATION_EXPORT_LIMIT));
		expect(rows.at(-1)!.label).toContain(`solo se listan los ${RECONCILIATION_EXPORT_LIMIT}`);
	});

	it('renders exact money in CSV, numbers in Excel and neutralizes the collector', () => {
		const def = MOVEMENT_REPORT_EXPORTS['movement-reconciliation'];
		const rows = reconciliationExportRows(report(1));
		const csv = buildCsv(def.columns, rows);
		expect(csv).toContain('Bonos,Estado,Medio,Fecha de pago (Buenos Aires),Cobrador,');
		expect(csv).toContain(
			'"N.º 12, N.º 15",Confirmado,Efectivo,2027-02-28 22:30,\'+Ana,40.00,-10.00,100.00,60.00'
		);
		const header = def.columns.map((c) => c.header);
		const cell = (h: string) => excelCellValue(def.columns[header.indexOf(h)]!, rows[0]!);
		expect(cell('Diferencia de pagos')).toBe(-10);
		expect(cell('Monto recibido')).toBe(100);
		expect(cell('Cobrador')).toBe("'+Ana");
	});
});

describe('buenosAiresDateTime', () => {
	it('converts to Buenos Aires time', () => {
		expect(buenosAiresDateTime('2027-03-01T13:05:00Z')).toBe('2027-03-01 10:05');
		expect(buenosAiresDateTime('2027-03-01T02:59:00+00:00')).toBe('2027-02-28 23:59');
		expect(buenosAiresDateTime('nope')).toBe('nope');
	});
});
