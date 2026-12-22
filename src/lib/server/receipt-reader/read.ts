/** Reads one uploaded receipt: guard, reader, normalization. It never throws. */
import { checkReceiptFile, type ReceiptFileError } from './file-guard';
import { normalizeExtraction } from './normalize';
import type { ReceiptReader, ReceiptReadResult } from './types';

export type ReceiptReadError = ReceiptFileError | 'read_failed';

export type ReceiptReadOutcome =
	{ ok: true; result: ReceiptReadResult } | { ok: false; error: ReceiptReadError };

export async function readReceipt(
	reader: ReceiptReader,
	input: { bytes: Uint8Array; mediaType: string }
): Promise<ReceiptReadOutcome> {
	const checked = checkReceiptFile(input);
	if (!checked.ok) return { ok: false, error: checked.error };
	try {
		const { extraction, warnings, usage } = await reader.read(checked.file);
		// Normalized again (idempotent), so an adapter that forgets cannot leak raw values.
		const clean = normalizeExtraction(extraction);
		return {
			ok: true,
			result: {
				extraction: clean.extraction,
				warnings: [...new Set([...warnings, ...clean.warnings])],
				...(usage ? { usage } : {})
			}
		};
	} catch {
		// The provider's message is dropped on purpose: it may quote the receipt.
		return { ok: false, error: 'read_failed' };
	}
}
