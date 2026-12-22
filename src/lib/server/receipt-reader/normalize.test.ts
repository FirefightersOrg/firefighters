import { describe, expect, it } from 'vitest';
import { extraction, FAKE_CBU, FAKE_CUIT } from './fixtures';
import {
	INVALID_OUTPUT_WARNING,
	normalizeAmount,
	normalizeExtraction,
	normalizeOccurredAt
} from './normalize';
import { emptyExtraction, receiptExtractionJsonSchema, RECEIPT_FIELDS } from './schema';

describe('normalizeAmount', () => {
	it.each([
		['$ 1.234,56', '1234.56'],
		['1234.56', '1234.56'],
		['100', '100.00'],
		['1.234', '1234.00']
	])('%s', (input, output) => expect(normalizeAmount(input)).toBe(output));

	it.each(['0', '-5', '1,234.56', 'cien', ''])('refuses %j', (input) =>
		expect(normalizeAmount(input)).toBeNull()
	);
});

describe('normalizeOccurredAt', () => {
	it.each([
		['2026-03-10', '2026-03-10'],
		['2026-03-10T09:05', '2026-03-10T09:05:00-03:00'],
		['2026-03-10 09:05:07', '2026-03-10T09:05:07-03:00'],
		['2026-03-10T12:05:00Z', '2026-03-10T09:05:00-03:00'],
		['2026-03-11T01:00:00+0000', '2026-03-10T22:00:00-03:00']
	])('%s', (input, output) => expect(normalizeOccurredAt(input)).toBe(output));

	it.each(['10/03/2026', '2026-02-30', '2026-02-30T10:00', '2026-03-10T25:00'])(
		'refuses %s',
		(input) => expect(normalizeOccurredAt(input)).toBeNull()
	);
});

describe('normalizeExtraction', () => {
	it('normalizes every field and is idempotent', () => {
		const first = normalizeExtraction({
			amount: '$ 2.500,5',
			occurredAt: '2026-03-10T09:05',
			coelsaId: 'abc-123 xyz',
			providerOperationId: '900.000.000.001',
			bankReference: '  ',
			originBank: '  Banco   Inventado ',
			payerName: 'Persona De Prueba',
			payerDocument: { type: 'CUIT', number: '20-11111111-2' },
			destinationAccount: '00000001 00000000000017',
			destinationTaxId: '30-22222222-9',
			concept: 'x'.repeat(300)
		});
		expect(first.warnings).toEqual([]);
		expect(first.extraction).toMatchObject({
			amount: '2500.50',
			coelsaId: 'ABC123XYZ',
			providerOperationId: '900000000001',
			bankReference: null,
			originBank: 'Banco Inventado',
			payerDocument: { type: 'CUIT', number: FAKE_CUIT },
			destinationAccount: FAKE_CBU,
			destinationTaxId: '30222222229'
		});
		expect(first.extraction.concept).toHaveLength(200);
		expect(normalizeExtraction(first.extraction)).toEqual(first);
	});

	it('nulls invalid values with a warning that carries no value', () => {
		const result = normalizeExtraction(
			extraction({
				payerDocument: { type: 'CUIL', number: '20-11111111-3' },
				destinationTaxId: '123',
				destinationAccount: '123456'
			})
		);
		expect(result.extraction).toEqual(emptyExtraction());
		expect(result.warnings).toEqual([
			'invalid_destinationAccount',
			'invalid_destinationTaxId',
			'invalid_payerDocument'
		]);
	});

	it('takes a DNI with dots', () => {
		const { extraction: out } = normalizeExtraction(
			extraction({ payerDocument: { type: 'DNI', number: '11.222.333' } })
		);
		expect(out.payerDocument).toEqual({ type: 'DNI', number: '11222333' });
	});

	it.each([null, 'texto', [], {}, { ...emptyExtraction(), amount: 100 }])(
		'returns all null for malformed output %j',
		(raw) => {
			expect(normalizeExtraction(raw)).toEqual({
				extraction: emptyExtraction(),
				warnings: [INVALID_OUTPUT_WARNING]
			});
		}
	);
});

describe('JSON schema', () => {
	it('matches the Zod schema: every field required, nullable, nothing else', () => {
		const schema = receiptExtractionJsonSchema as unknown as {
			required: string[];
			additionalProperties: boolean;
			properties: Record<string, { type?: string[]; anyOf?: { type: string }[] }>;
		};
		expect(schema.required).toEqual(RECEIPT_FIELDS);
		expect(Object.keys(schema.properties)).toEqual(RECEIPT_FIELDS);
		expect(schema.additionalProperties).toBe(false);
		for (const property of Object.values(schema.properties)) {
			expect(property.type ?? property.anyOf?.map((o) => o.type)).toContain('null');
		}
	});
});
