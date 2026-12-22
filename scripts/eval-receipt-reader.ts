/**
 * Scores a receipt reader against a labelled folder (docs/receipt-reader.md).
 *
 *   pnpm exec tsx scripts/eval-receipt-reader.ts --dir <folder with receipts + expected.json>
 *   [--reader <name>]  default: RECEIPT_READER, else `null`.
 *
 * PRIVACY: prints file names, field names and ✓/✗. Never an extracted or expected value, nor the
 * message of an error (it may quote one).
 */
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import { readReceipts } from '../src/lib/server/receipt-reader/batch';
import {
	expectedSetSchema,
	formatReport,
	scoreReceipt
} from '../src/lib/server/receipt-reader/eval';
import { createReceiptReader } from '../src/lib/server/receipt-reader/registry';

function fail(message: string): never {
	console.error(message);
	process.exit(1);
}

const { values } = parseArgs({
	options: { dir: { type: 'string' }, reader: { type: 'string' } }
});
const dir = values.dir ?? fail('Usage: eval-receipt-reader.ts --dir <folder> [--reader <name>]');
const reader = createReceiptReader(values.reader ?? process.env.RECEIPT_READER);

function loadSet() {
	try {
		return expectedSetSchema.parse(JSON.parse(readFileSync(join(dir, 'expected.json'), 'utf8')));
	} catch {
		return fail('Could not read expected.json: missing, not JSON or not the expected shape.');
	}
}

const rows = [];
// One at a time, so each latency is that of a single read.
for (const receipt of loadSet().receipts) {
	let bytes: Uint8Array | null = null;
	try {
		bytes = readFileSync(join(dir, receipt.file));
	} catch {
		// reported as file_not_found
	}
	const started = performance.now();
	const [item] = bytes
		? await readReceipts(reader, [{ bytes, mediaType: receipt.mediaType }])
		: [{ ok: false as const, error: 'file_not_found' }];
	rows.push(scoreReceipt(receipt, item, performance.now() - started));
}

console.log(`Reader: ${reader.id}\n${formatReport(rows)}`);
