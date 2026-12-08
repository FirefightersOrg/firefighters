import { describe, expect, it } from 'vitest';
import {
	buyerDisplayName,
	buyerIdentification,
	isCuitCheckDigitWrong,
	normalizeIdentification,
	normalizeIdentificationFragment,
	partySearchTerm
} from './parties';

describe('parties', () => {
	it('names buyers by type', () => {
		expect(
			buyerDisplayName({
				type: 'business',
				firstName: null,
				lastName: null,
				businessName: 'Sur SRL'
			})
		).toBe('Sur SRL');
		expect(
			buyerDisplayName({
				type: 'individual',
				firstName: 'Juan',
				lastName: 'Gómez',
				businessName: null
			})
		).toBe('Gómez, Juan');
		expect(
			buyerDisplayName({
				type: 'individual',
				firstName: 'Juan',
				lastName: null,
				businessName: null
			})
		).toBe('Juan');
	});

	it('shows the identification that matches the type', () => {
		expect(buyerIdentification({ type: 'business', documentNumber: '1', taxId: '30-1-9' })).toBe(
			'30-1-9'
		);
		expect(buyerIdentification({ type: 'individual', documentNumber: '301', taxId: null })).toBe(
			'301'
		);
		expect(
			buyerIdentification({ type: 'individual', documentNumber: null, taxId: null })
		).toBeNull();
	});

	it('cleans search terms for PostgREST filters', () => {
		expect(partySearchTerm('  Gómez, Juan ')).toBe('Gómez Juan');
		expect(partySearchTerm('a%b_c(d)*e')).toBe('a b c d e');
		expect(partySearchTerm('   ')).toBeNull();
		expect(partySearchTerm(undefined)).toBeNull();
		expect(partySearchTerm('x'.repeat(150))).toHaveLength(100);
	});
});

describe('normalizeIdentification', () => {
	it.each([
		['30.111.222', '30111222'],
		['30111222', '30111222'],
		[' 30 111 222 ', '30111222'],
		['30-11122233-4', '30111222334'],
		['aaa 123.456', 'AAA123456'],
		['DNI 30.111.222', 'DNI30111222'],
		['AB123456', 'AB123456'],
		['José 12', 'JOS12'],
		['ß1', '1']
	])('stores %j as %j', (input, expected) => {
		expect(normalizeIdentification(input)).toBe(expected);
	});

	it.each([
		[null],
		[undefined],
		[''],
		['  '],
		[' - . /'],
		['S/N'],
		['s/n'],
		['N/A'],
		['SD'],
		['-']
	])('returns null for %j', (input) => {
		expect(normalizeIdentification(input)).toBeNull();
	});
});

describe('isCuitCheckDigitWrong', () => {
	it('accepts a CUIT with a valid check digit, with or without dashes', () => {
		expect(isCuitCheckDigitWrong('20-12345678-6')).toBe(false);
		expect(isCuitCheckDigitWrong('20123456786')).toBe(false);
		expect(isCuitCheckDigitWrong('30-71234567-1')).toBe(false);
	});

	it('flags a wrong check digit', () => {
		expect(isCuitCheckDigitWrong('20-12345678-5')).toBe(true);
		expect(isCuitCheckDigitWrong('30111222334')).toBe(true);
	});

	it('flags a remainder of 1, which has no valid digit', () => {
		// 20-00000001-x: the weighted sum leaves remainder 1, so no digit is valid.
		for (const digit of '0123456789') {
			expect(isCuitCheckDigitWrong(`2000000001${digit}`)).toBe(true);
		}
	});

	it('only checks values of 11 digits', () => {
		expect(isCuitCheckDigitWrong('30111222')).toBe(false);
		expect(isCuitCheckDigitWrong('AAA123456')).toBe(false);
		expect(isCuitCheckDigitWrong('')).toBe(false);
		expect(isCuitCheckDigitWrong(null)).toBe(false);
	});
});

describe('normalizeIdentificationFragment', () => {
	it.each([
		['AAB', 'AAB'],
		['aab', 'AAB'],
		['30.111', '30111'],
		['S/N', 'SN'],
		['José', 'JOS']
	])('searches %j as %j', (input, expected) => {
		expect(normalizeIdentificationFragment(input)).toBe(expected);
	});

	it.each([[null], [''], [' - . ']])('returns null for %j', (input) => {
		expect(normalizeIdentificationFragment(input)).toBeNull();
	});
});
