import type { NormalizedMovement, MovementSource } from './types';

/** The slice of the service-role Supabase client that ingestion needs. Injected so it is unit-testable. */
export interface RpcClient {
	rpc(
		fn: string,
		args: Record<string, unknown>
	): PromiseLike<{ data: unknown; error: { message: string; code?: string } | null }>;
}

export interface IngestDeps {
	/** Service-role client: `movement_ingest` is granted to service_role only. */
	client: RpcClient;
	/**
	 * Audit/idempotency key of THIS run. Must be fresh per attempt (e.g. a uuid): the DB treats a failed
	 * event resent with the same request id and same content as a replay and would never reprocess it.
	 */
	requestId: string;
}

export interface IngestRpcResult {
	movement_id: string | null;
	event_id: string;
	created: boolean;
	replay: boolean;
	needs_review: boolean;
	failed?: boolean;
	dismissed?: boolean;
}

export type IngestOutcome =
	| { status: 'ingested'; result: IngestRpcResult }
	/** `normalize` refused the record (refund, pending, malformed...). Nothing was written. */
	| { status: 'skipped'; reason: string };

export class IngestError extends Error {
	constructor(
		message: string,
		readonly code?: string
	) {
		super(message);
		this.name = 'IngestError';
	}
}

/**
 * Maps a normalized movement to the arguments of `movement_ingest`. Payer data goes inside
 * `p_payload.payer` so the DB redaction (design 6.3, SAN-221) applies and the payer account is created
 * from there; the stored payload never keeps it.
 */
export function toIngestArgs(
	m: NormalizedMovement,
	deps: Pick<IngestDeps, 'requestId'>,
	source: string
) {
	const payload: Record<string, unknown> = { ...m.raw };
	if (m.payer) {
		payload.payer = {
			tax_id: m.payer.taxId,
			cbu: m.payer.cbu,
			alias: m.payer.alias,
			holder_name: m.payer.holderName
		};
	} else {
		delete payload.payer;
	}
	return {
		p_source: source,
		p_source_ref: m.sourceRef,
		p_gross_amount: m.grossAmount,
		p_currency: m.currency,
		p_paid_at: m.paidAt,
		p_paid_at_precision: m.paidAtPrecision,
		p_direction: m.direction,
		p_operation_number: m.operationNumber ?? null,
		p_receiving_account: m.receivingAccount ?? null,
		p_provider_fee: m.providerFee ?? null,
		p_concept: m.concept ?? null,
		p_payload: payload,
		p_verification_result: m.verificationResult,
		p_verification: m.verification,
		// External sources only produce transfers; cash is the collector flow.
		p_method: 'transfer',
		p_collector_id: null,
		p_created_by: null,
		p_request_id: deps.requestId
	};
}

/**
 * The one generic write path for every external source: normalize, then `movement_ingest`.
 *
 * Failed normalization: the record is NOT written and NO movement is created; the outcome is `skipped`
 * with the reason, for the caller to log. Reason: `movement_ingest` needs a valid amount, date and
 * reference to even store an event, which a record that cannot be normalized does not have. Records that
 * are normalizable but unacceptable (currency other than ARS, direction `out`) DO go through the RPC, so
 * the DB stores them as `failed`/`ignored` events and the admin sees them in the inbox (7.1, 7.4).
 * Database failures throw `IngestError` (retryable by the caller).
 */
export async function ingestFromSource<Raw>(
	source: MovementSource<Raw>,
	raw: Raw,
	deps: IngestDeps
): Promise<IngestOutcome> {
	const normalized = source.normalize(raw);
	if (!normalized.ok) return { status: 'skipped', reason: normalized.reason };
	const { data, error } = await deps.client.rpc(
		'movement_ingest',
		toIngestArgs(normalized.movement, deps, source.id)
	);
	if (error) throw new IngestError(error.message, error.code);
	return { status: 'ingested', result: data as IngestRpcResult };
}
