/**
 * Receipt reader contract (docs/receipt-reader.md). Provider-neutral and entry-point neutral: it
 * knows nothing about who uploaded the file (a collector one at a time, staff in bulk).
 */
import type { ReceiptExtraction } from './schema';

export const RECEIPT_MEDIA_TYPES = [
	'image/jpeg',
	'image/png',
	'image/webp',
	'application/pdf'
] as const;
export type ReceiptMediaType = (typeof RECEIPT_MEDIA_TYPES)[number];

export interface ReceiptFile {
	bytes: Uint8Array;
	mediaType: ReceiptMediaType;
}

export interface ReceiptUsage {
	inputTokens?: number;
	outputTokens?: number;
}

export interface ReceiptReadResult {
	extraction: ReceiptExtraction;
	/** Field-level or adapter warnings. They never carry extracted values. */
	warnings: string[];
	usage?: ReceiptUsage;
}

export interface ReceiptReader {
	readonly id: string;
	/**
	 * Unreadable or malformed model output is a result with nulls and warnings, not an exception
	 * (adapters use `normalizeExtraction`). It may reject on transport or configuration errors.
	 */
	read(file: ReceiptFile): Promise<ReceiptReadResult>;
}
