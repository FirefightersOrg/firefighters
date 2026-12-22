/**
 * id -> factory. Adding a provider = one adapter implementing `ReceiptReader` plus one line here.
 * The id comes from `RECEIPT_READER`, read by the caller; this module never reads the environment.
 */
import { emptyExtraction } from './schema';
import type { ReceiptReader } from './types';

export class NullReceiptReader implements ReceiptReader {
	readonly id = 'null';

	async read() {
		return { extraction: emptyExtraction(), warnings: [] };
	}
}

export const receiptReaderFactories: Record<string, () => ReceiptReader> = {
	null: () => new NullReceiptReader()
};

/** Empty or missing means the null reader; an unknown id is a configuration error. */
export function createReceiptReader(id?: string): ReceiptReader {
	const key = id?.trim() || 'null';
	if (!Object.hasOwn(receiptReaderFactories, key)) {
		throw new Error(`Unknown receipt reader: ${key}`);
	}
	return receiptReaderFactories[key]();
}
