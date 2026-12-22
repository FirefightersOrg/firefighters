/**
 * Pure matching of an extraction against received movements. It only ranks: nothing here confirms,
 * and the database matching stays the source of truth.
 */
import { parseMoneyToCents } from '../../domain/money';
import { normalizeOperationId, toBuenosAiresIso } from './normalize';
import type { ReceiptExtraction } from './schema';

/** The part of a `received_movements` row the matching needs. */
export interface MatchableMovement {
	id: string;
	source: string;
	sourceRef: string;
	operationNumber?: string | null;
	/** Mercado Pago `e2e_id`, when the operation number is not stored or differs. */
	e2eId?: string | null;
	grossAmount: string | number;
	/** ISO 8601 with offset. */
	paidAt: string;
	paidAtPrecision: 'instant' | 'date_only';
}

export type MatchStrength = 'exact' | 'candidate' | 'none';

export interface MatchOptions {
	/** Callers take it from the movement settings (`match_window_hours`). */
	windowMinutes: number;
}

const sameId = (a: string | null, b: string | null | undefined): boolean => {
	if (!a || !b) return false;
	const left = normalizeOperationId(a);
	return left !== null && left === normalizeOperationId(b);
};

const day = (iso: string) => toBuenosAiresIso(Date.parse(iso)).slice(0, 10);

/** Minutes between both, or null when either side only knows the day. */
function minutesApart(extraction: ReceiptExtraction, movement: MatchableMovement): number | null {
	const at = extraction.occurredAt;
	if (!at?.includes('T') || movement.paidAtPrecision === 'date_only') return null;
	return Math.abs(Date.parse(at) - Date.parse(movement.paidAt)) / 60_000;
}

export function matchStrength(
	extraction: ReceiptExtraction,
	movement: MatchableMovement,
	{ windowMinutes }: MatchOptions
): MatchStrength {
	if (
		(movement.source === 'mercadopago' &&
			sameId(extraction.providerOperationId, movement.sourceRef)) ||
		sameId(extraction.coelsaId, movement.operationNumber) ||
		sameId(extraction.coelsaId, movement.e2eId)
	) {
		return 'exact';
	}
	const { amount, occurredAt } = extraction;
	if (!amount || !occurredAt) return 'none';
	const cents = parseMoneyToCents(amount);
	if (cents === null || cents !== parseMoneyToCents(String(movement.grossAmount))) return 'none';
	const minutes = minutesApart(extraction, movement);
	// Without a time on one side, the window becomes "same Buenos Aires day".
	const inTime =
		minutes === null
			? (occurredAt.includes('T') ? day(occurredAt) : occurredAt) === day(movement.paidAt)
			: minutes <= windowMinutes;
	return inTime ? 'candidate' : 'none';
}

export interface RankedMatch<M extends MatchableMovement = MatchableMovement> {
	movement: M;
	strength: Exclude<MatchStrength, 'none'>;
	minutesApart: number | null;
}

/** Matching movements, best first: exact before candidate, then the closest in time. */
export function rankMatches<M extends MatchableMovement>(
	extraction: ReceiptExtraction,
	movements: readonly M[],
	options: MatchOptions
): RankedMatch<M>[] {
	const matches: RankedMatch<M>[] = [];
	for (const movement of movements) {
		const strength = matchStrength(extraction, movement, options);
		if (strength === 'none') continue;
		matches.push({ movement, strength, minutesApart: minutesApart(extraction, movement) });
	}
	const order = (m: RankedMatch<M>) => (m.strength === 'exact' ? 0 : 1);
	const distance = (m: RankedMatch<M>) => m.minutesApart ?? Number.MAX_SAFE_INTEGER;
	return matches.sort((a, b) => order(a) - order(b) || distance(a) - distance(b));
}

export interface BatchMatch<M extends MatchableMovement = MatchableMovement> {
	/** Best first; empty when nothing matches or the receipt could not be read. */
	matches: RankedMatch<M>[];
	/** More than one movement ties for first place: a person has to choose. */
	ambiguous: boolean;
	/** Positions of the other receipts whose best match is the same movement (possible duplicate). */
	sharedWith: number[];
}

/** Ranks every receipt of a batch; `null` stands for a file that could not be read. */
export function rankBatch<M extends MatchableMovement>(
	extractions: readonly (ReceiptExtraction | null)[],
	movements: readonly M[],
	options: MatchOptions
): BatchMatch<M>[] {
	const ranked = extractions.map((e) => (e ? rankMatches(e, movements, options) : []));
	return ranked.map((matches, index) => {
		const [best, second] = matches;
		return {
			matches,
			ambiguous:
				!!second &&
				second.strength === best.strength &&
				(best.strength === 'exact' || second.minutesApart === best.minutesApart),
			sharedWith: best
				? ranked.flatMap((other, i) =>
						i !== index && other[0]?.movement.id === best.movement.id ? [i] : []
					)
				: []
		};
	});
}

/**
 * True when the receipt names a destination that is not our receiving account. Only what both sides
 * know is compared, so false does not prove the destination is right.
 */
export function destinationMismatch(
	extraction: ReceiptExtraction,
	receivingAccount: { account?: string | null; taxId?: string | null }
): boolean {
	const differs = (read: string | null, ours: string | null | undefined) => {
		const expected = ours?.replace(/\D/g, '');
		return !!read && !!expected && read !== expected;
	};
	return (
		differs(extraction.destinationAccount, receivingAccount.account) ||
		differs(extraction.destinationTaxId, receivingAccount.taxId)
	);
}
