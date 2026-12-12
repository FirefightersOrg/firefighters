import { formatPaddedNumber } from '$lib/format';

/** Bond label of a sale: its base numbers, zero-padded with the campaign's digits ("0068, 0069"). */
export function bondLabel(numbers: readonly number[], digits: number): string {
	return numbers.length ? numbers.map((n) => formatPaddedNumber(n, digits)).join(', ') : '—';
}

export type SubmissionTone = 'info' | 'warning' | 'success' | 'danger';

/** Normalized movement/payment states keep the collector's existing labels.
 * Confirmed cash counts before settlement; attaching it displays En rendición until close.
 * Color is never the only signal. Adjusted payments retain their confirmation history.
 */
export const SUBMISSION_STATUS: Record<string, { label: string; tone: SubmissionTone }> = {
	draft: { label: 'Enviado', tone: 'info' },
	pending_in_settlement: { label: 'En rendición', tone: 'warning' },
	confirmed: { label: 'Confirmado', tone: 'success' },
	adjusted: { label: 'Confirmado', tone: 'success' },
	annulled: { label: 'Rechazado', tone: 'danger' }
};

const SUBMISSION_FALLBACK = SUBMISSION_STATUS.draft;

export function submissionStatusLabel(status: string): string {
	return (SUBMISSION_STATUS[status] ?? SUBMISSION_FALLBACK).label;
}

export function submissionStatusTone(status: string): SubmissionTone {
	return (SUBMISSION_STATUS[status] ?? SUBMISSION_FALLBACK).tone;
}

/** Today in Buenos Aires as `YYYY-MM-DD` (the default and the upper bound of the collection date). */
export function buenosAiresToday(now: Date = new Date()): string {
	return new Intl.DateTimeFormat('en-CA', {
		timeZone: 'America/Argentina/Buenos_Aires',
		year: 'numeric',
		month: '2-digit',
		day: '2-digit'
	}).format(now);
}

/**
 * States of a transfer notice as the collector reads them (S1-13), each with what happens next.
 * Color is never the only signal: the label says it.
 */
export const CLAIM_STATUS: Record<
	string,
	{ label: string; tone: SubmissionTone | 'neutral'; next: string }
> = {
	open: {
		label: 'Esperando la transferencia',
		tone: 'info',
		next: 'Todavía no llegó una transferencia con esos datos. Se busca sola cada vez que llega una.'
	},
	matched: {
		label: 'Encontrada',
		tone: 'info',
		next: 'La transferencia llegó. Falta que administración la confirme.'
	},
	in_review: {
		label: 'En revisión',
		tone: 'warning',
		next: 'Administración revisa la transferencia antes de asignarla.'
	},
	confirmed: {
		label: 'Confirmada',
		tone: 'success',
		next: 'El pago ya cuenta en la cuota.'
	},
	withdrawn: {
		label: 'Retirado',
		tone: 'neutral',
		next: 'El aviso se retiró y no reserva la cuota.'
	},
	expired: {
		label: 'Vencido',
		tone: 'danger',
		next: 'No llegó ninguna transferencia con esos datos. Si se pagó, avisar de nuevo o consultar a administración.'
	}
};
export const CLAIM_STATUS_ORDER = [
	'open',
	'matched',
	'in_review',
	'confirmed',
	'withdrawn',
	'expired'
] as const;

export function claimStatus(status: string) {
	return CLAIM_STATUS[status] ?? CLAIM_STATUS.open;
}
