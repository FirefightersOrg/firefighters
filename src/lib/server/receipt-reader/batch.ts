/**
 * Reads a list of receipts (one upload or many at once). A failing file never aborts the batch.
 */
import { checkReceiptFile, type ReceiptFileError } from './file-guard';
import { normalizeExtraction } from './normalize';
import type { ReceiptReader, ReceiptReadResult } from './types';

export const DEFAULT_READ_CONCURRENCY = 4;

export type ReceiptBatchError = ReceiptFileError | 'read_failed';

export type ReceiptBatchItem =
	{ ok: true; result: ReceiptReadResult } | { ok: false; error: ReceiptBatchError };

async function readOne(
	reader: ReceiptReader,
	input: { bytes: Uint8Array; mediaType: string }
): Promise<ReceiptBatchItem> {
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

/** Results in input order, with at most `concurrency` reads in flight. */
export async function readReceipts(
	reader: ReceiptReader,
	files: readonly { bytes: Uint8Array; mediaType: string }[],
	{ concurrency = DEFAULT_READ_CONCURRENCY }: { concurrency?: number } = {}
): Promise<ReceiptBatchItem[]> {
	const results = new Array<ReceiptBatchItem>(files.length);
	let next = 0;
	const worker = async () => {
		while (next < files.length) {
			const index = next++;
			results[index] = await readOne(reader, files[index]);
		}
	};
	const workers = Math.min(Math.max(1, Math.floor(concurrency) || 1), files.length);
	await Promise.all(Array.from({ length: workers }, worker));
	return results;
}
