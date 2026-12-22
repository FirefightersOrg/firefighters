import { describe, expect, it } from 'vitest';
import { compareReceipt, formatReport, scoreReceipt } from './eval';
import { extraction, FAKE_CUIT } from './fixtures';
import { RECEIPT_FIELDS } from './schema';

describe('compareReceipt', () => {
	it('compares after normalization, to the precision of the expected time', () => {
		const { fields } = compareReceipt(
			{
				amount: '$ 100,00',
				occurredAt: '2026-03-10T12:00-03:00',
				payerName: 'Persona Pruébez',
				payerDocument: { type: 'CUIT', number: '20-11111111-2' }
			},
			extraction({
				amount: '100.00',
				occurredAt: '2026-03-10T12:00:45-03:00',
				payerName: 'PERSONA PRUEBEZ',
				payerDocument: { type: 'CUIT', number: FAKE_CUIT }
			})
		);
		expect(Object.values(fields).every(Boolean)).toBe(true);
	});

	it('takes a date-only expectation and catches differences', () => {
		const { fields } = compareReceipt(
			{ occurredAt: '2026-03-10', payerDocument: { type: 'CUIL', number: FAKE_CUIT } },
			extraction({
				occurredAt: '2026-03-10T12:00:00-03:00',
				payerDocument: { type: 'CUIT', number: FAKE_CUIT },
				amount: '1.00'
			})
		);
		expect(fields.occurredAt).toBe(true);
		expect(fields.payerDocument).toBe(false);
		expect(fields.amount).toBe(false);
		expect(fields.concept).toBe(true);
	});

	it('never counts an invalid expected value as a hit', () => {
		const result = compareReceipt({ destinationTaxId: '123' }, extraction());
		expect(result.rejected).toEqual(['destinationTaxId']);
		expect(result.fields.destinationTaxId).toBe(false);
	});
});

describe('scoreReceipt', () => {
	it('scores nothing when the read failed', () => {
		const row = scoreReceipt(
			{ file: '01.png', expected: {} },
			{ ok: false, error: 'read_failed' },
			1
		);
		expect(Object.values(row.fields).some(Boolean)).toBe(false);
		expect(row.error).toBe('read_failed');
	});
});

describe('formatReport', () => {
	it('prints field names and marks, never values', () => {
		const expected = { payerName: 'Nombre Secreto', amount: '4321.00' };
		const report = formatReport([
			{
				file: '01.png',
				...compareReceipt(expected, extraction({ payerName: 'Otro Secreto' })),
				latencyMs: 12,
				warnings: 0,
				usage: { inputTokens: 10, outputTokens: 2 }
			}
		]);
		expect(report).not.toMatch(/secreto|4321/i);
		expect(report).toContain(`Accuracy: ${RECEIPT_FIELDS.length - 2}/${RECEIPT_FIELDS.length}`);
		expect(report).toContain('Tokens: 10 in, 2 out');
	});
});
