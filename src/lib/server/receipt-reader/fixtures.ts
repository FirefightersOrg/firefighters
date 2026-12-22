/** Synthetic data for the tests of this folder: every value is made up. */
import type { MatchableMovement } from './match';
import { emptyExtraction, type ReceiptExtraction } from './schema';

export const FAKE_CUIT = '20111111112';
export const FAKE_TAX_ID_DESTINATION = '30222222229';
export const FAKE_CBU = '0000000100000000000017';

export const extraction = (patch: Partial<ReceiptExtraction> = {}): ReceiptExtraction => ({
	...emptyExtraction(),
	...patch
});

export const movement = (patch: Partial<MatchableMovement> = {}): MatchableMovement => ({
	id: 'mov-1',
	source: 'mercadopago',
	sourceRef: '900000000001',
	operationNumber: null,
	grossAmount: '100.00',
	paidAt: '2026-03-10T12:00:00-03:00',
	paidAtPrecision: 'instant',
	...patch
});
