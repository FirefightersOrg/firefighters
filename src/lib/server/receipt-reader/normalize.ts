/**
 * Normalization of a reader's output. Pure and idempotent. The input is UNTRUSTED (a model read it
 * from a file anyone can craft): nothing here throws, and a value that does not pass its check
 * becomes null with a warning. Warnings name the field and never carry its value (personal data).
 */
import { centsToDecimalString, parseMoneyInput } from '../../domain/money';
import { isCuitCheckDigitWrong } from '../../domain/parties';
import {
	emptyExtraction,
	receiptExtractionSchema,
	type ReceiptExtraction,
	type ReceiptField
} from './schema';

export const INVALID_OUTPUT_WARNING = 'invalid_output';

/** Argentina has had no daylight saving since 2009. */
const BA_OFFSET_MS = 3 * 60 * 60 * 1000;

const MAX_TEXT = 200;
const MAX_ID = 64;

/** Trimmed, single spaces, at most 200 code points; null when empty. */
function text(value: string): string | null {
	const clean = value.replace(/\s+/g, ' ').trim();
	return clean ? [...clean].slice(0, MAX_TEXT).join('') : null;
}

/** Same rule as the database (`movement_ingest`): upper case, letters and digits only. */
export function normalizeOperationId(value: string): string | null {
	const clean = value.toUpperCase().replace(/[^A-Z0-9]/g, '');
	return clean && clean.length <= MAX_ID ? clean : null;
}

export function normalizeAmount(value: string): string | null {
	const cents = parseMoneyInput(value);
	return cents !== null && cents > 0 ? centsToDecimalString(cents) : null;
}

const digitsOfLength = (value: string, length: RegExp): string | null => {
	const clean = value.replace(/[\s.\-/]/g, '');
	return length.test(clean) ? clean : null;
};

/** CUIT/CUIL: 11 digits with a correct check digit. */
export function normalizeTaxId(value: string): string | null {
	const digits = digitsOfLength(value, /^\d{11}$/);
	return digits && !isCuitCheckDigitWrong(digits) ? digits : null;
}

export function normalizeDni(value: string): string | null {
	return digitsOfLength(value, /^\d{7,8}$/);
}

/** CBU/CVU: 22 digits. Check digits are not verified. */
export function normalizeBankAccount(value: string): string | null {
	return digitsOfLength(value, /^\d{22}$/);
}

/** An instant as Buenos Aires wall time: "YYYY-MM-DDTHH:mm:ss-03:00". */
export function toBuenosAiresIso(epochMs: number): string {
	return `${new Date(epochMs - BA_OFFSET_MS).toISOString().slice(0, 19)}-03:00`;
}

const DATE_TIME =
	/^(\d{4})-(\d{2})-(\d{2})(?:[T ]([01]\d|2[0-3]):([0-5]\d)(?::([0-5]\d)(?:\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?)?$/;

/**
 * "YYYY-MM-DD" stays a date. A date-time is converted to the Buenos Aires offset; without an offset
 * it is read as Buenos Aires wall time (what a receipt prints).
 */
export function normalizeOccurredAt(value: string): string | null {
	const match = DATE_TIME.exec(value.trim());
	if (!match) return null;
	const [, year, month, day, hour, minute, second = '00', offset = '-03:00'] = match;
	const date = `${year}-${month}-${day}`;
	const utc = new Date(Date.UTC(Number(year), Number(month) - 1, Number(day)));
	if (utc.toISOString().slice(0, 10) !== date) return null;
	if (hour === undefined) return date;
	const zone = offset.length === 5 ? `${offset.slice(0, 3)}:${offset.slice(3)}` : offset;
	const epoch = Date.parse(`${date}T${hour}:${minute}:${second}${zone}`);
	return Number.isNaN(epoch) ? null : toBuenosAiresIso(epoch);
}

type TextField = Exclude<ReceiptField, 'payerDocument'>;

const NORMALIZERS: Record<TextField, (value: string) => string | null> = {
	amount: normalizeAmount,
	occurredAt: normalizeOccurredAt,
	coelsaId: normalizeOperationId,
	providerOperationId: normalizeOperationId,
	bankReference: normalizeOperationId,
	originBank: text,
	payerName: text,
	destinationAccount: normalizeBankAccount,
	destinationTaxId: normalizeTaxId,
	concept: text
};

export function normalizeExtraction(raw: unknown): {
	extraction: ReceiptExtraction;
	warnings: string[];
} {
	const extraction = emptyExtraction();
	const parsed = receiptExtractionSchema.safeParse(raw);
	if (!parsed.success) return { extraction, warnings: [INVALID_OUTPUT_WARNING] };

	const warnings: string[] = [];
	for (const [name, normalize] of Object.entries(NORMALIZERS) as [
		TextField,
		(value: string) => string | null
	][]) {
		const value = parsed.data[name];
		if (value === null || !value.trim()) continue;
		extraction[name] = normalize(value);
		if (extraction[name] === null) warnings.push(`invalid_${name}`);
	}

	const document = parsed.data.payerDocument;
	if (document) {
		const normalize = document.type === 'DNI' ? normalizeDni : normalizeTaxId;
		const number = normalize(document.number);
		if (number) extraction.payerDocument = { type: document.type, number };
		else warnings.push('invalid_payerDocument');
	}
	return { extraction, warnings };
}
