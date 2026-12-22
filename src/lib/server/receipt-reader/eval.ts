/**
 * Scoring of a reader against a labelled set. PRIVACY: the sets hold third-party personal data, so
 * nothing here returns or prints a value, only file names, field names and hits.
 */
import { z } from 'zod';
import { normalizeExtraction } from './normalize';
import {
	emptyExtraction,
	RECEIPT_FIELDS,
	type ReceiptExtraction,
	type ReceiptField
} from './schema';
import type { ReceiptReadResult, ReceiptUsage } from './types';

export const expectedSetSchema = z.object({
	receipts: z.array(
		z.object({
			file: z.string().min(1),
			mediaType: z.string(),
			expected: z.record(z.string(), z.unknown())
		})
	)
});

export type FieldResults = Record<ReceiptField, boolean>;

/** Case, accent and spacing are not reading errors in free text. */
const FREE_TEXT: readonly ReceiptField[] = ['originBank', 'payerName', 'concept'];

const fold = (value: string) =>
	value
		.normalize('NFD')
		.replace(/\p{Diacritic}/gu, '')
		.toLowerCase();

/** `occurredAt` is compared to the precision the expected value was written with. */
function sameInstant(expected: string, actual: string, written: string): boolean {
	if (!expected.includes('T')) return actual.slice(0, 10) === expected;
	const length = /T\d{2}:\d{2}:\d{2}/.test(written) ? 19 : 16;
	return actual.includes('T') && actual.slice(0, length) === expected.slice(0, length);
}

/**
 * Compares both sides after normalization. A missing expected key means null. `rejected` lists the
 * expected fields that normalization refused: the set is wrong there, so they never count as a hit.
 */
export function compareReceipt(
	expected: Record<string, unknown>,
	actual: ReceiptExtraction
): { fields: FieldResults; rejected: ReceiptField[] } {
	const raw = Object.fromEntries(RECEIPT_FIELDS.map((f) => [f, expected[f] ?? null]));
	const want = normalizeExtraction(raw);
	const got = normalizeExtraction(actual).extraction;
	const rejected = RECEIPT_FIELDS.filter((f) => raw[f] !== null && want.extraction[f] === null);

	const fields = {} as FieldResults;
	for (const name of RECEIPT_FIELDS) {
		const a = want.extraction[name];
		const b = got[name];
		if (rejected.includes(name)) fields[name] = false;
		else if (a === null || b === null) fields[name] = a === b;
		else if (typeof a === 'object' || typeof b === 'object') {
			fields[name] =
				typeof a === 'object' &&
				typeof b === 'object' &&
				a.type === b.type &&
				a.number === b.number;
		} else if (name === 'occurredAt') {
			fields[name] = sameInstant(a, b, String(raw[name]));
		} else {
			fields[name] = FREE_TEXT.includes(name) ? fold(a) === fold(b) : a === b;
		}
	}
	return { fields, rejected };
}

export interface EvalRow {
	file: string;
	fields: FieldResults;
	rejected: ReceiptField[];
	latencyMs: number;
	warnings: number;
	usage?: ReceiptUsage;
	error?: string;
}

/** One receipt of the report. A failed read is not a row of correct nulls: it scores nothing. */
export function scoreReceipt(
	receipt: { file: string; expected: Record<string, unknown> },
	item: { ok: true; result: ReceiptReadResult } | { ok: false; error: string },
	latencyMs: number
): EvalRow {
	const { fields, rejected } = compareReceipt(
		receipt.expected,
		item.ok ? item.result.extraction : emptyExtraction()
	);
	const row = { file: receipt.file, fields, rejected, latencyMs };
	if (item.ok) {
		return { ...row, warnings: item.result.warnings.length, usage: item.result.usage };
	}
	for (const name of RECEIPT_FIELDS) fields[name] = false;
	return { ...row, warnings: 0, error: item.error };
}

export function formatReport(rows: EvalRow[]): string {
	const lines: string[] = [];
	const width = Math.max(...RECEIPT_FIELDS.map((f) => f.length), 'field'.length);
	lines.push('Receipts:');
	rows.forEach((row, i) => {
		const usage = row.usage
			? `, tokens in/out ${row.usage.inputTokens ?? '?'}/${row.usage.outputTokens ?? '?'}`
			: '';
		const error = row.error ? `, ERROR ${row.error}` : '';
		const rejected = row.rejected.length
			? `, invalid in expected.json: ${row.rejected.join(' ')}`
			: '';
		lines.push(
			`  #${i + 1} ${row.file}: ${Math.round(row.latencyMs)} ms, ${row.warnings} warnings${usage}${error}${rejected}`
		);
	});

	const hits = (field: ReceiptField) => rows.filter((r) => r.fields[field]).length;
	lines.push(
		'',
		`${'field'.padEnd(width)} ${rows.map((_, i) => `#${i + 1}`.padEnd(3)).join(' ')} total`
	);
	for (const field of RECEIPT_FIELDS) {
		const marks = rows.map((r) => (r.fields[field] ? '✓' : '✗').padEnd(3)).join(' ');
		lines.push(`${field.padEnd(width)} ${marks} ${hits(field)}/${rows.length}`);
	}

	const total = RECEIPT_FIELDS.reduce((sum, f) => sum + hits(f), 0);
	const possible = rows.length * RECEIPT_FIELDS.length;
	const percent = possible ? ((100 * total) / possible).toFixed(1) : '0.0';
	const latency = rows.reduce((sum, r) => sum + r.latencyMs, 0) / (rows.length || 1);
	lines.push('', `Accuracy: ${total}/${possible} (${percent}%)`);
	lines.push(`Mean latency: ${Math.round(latency)} ms`);
	if (rows.some((r) => r.usage)) {
		const sum = (key: keyof ReceiptUsage) => rows.reduce((n, r) => n + (r.usage?.[key] ?? 0), 0);
		lines.push(`Tokens: ${sum('inputTokens')} in, ${sum('outputTokens')} out`);
	}
	return lines.join('\n');
}
