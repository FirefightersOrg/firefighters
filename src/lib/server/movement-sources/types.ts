/**
 * Movement source contract (Strategy pattern). Design: docs/received-money-design.md §7 and
 * docs/movement-sources.md.
 *
 * The received-money core is provider-agnostic: every external source (Mercado Pago, a bank statement
 * import, a bank-notification email inbox) implements the SAME `MovementSource` interface and produces
 * the SAME `NormalizedMovement`. A source NEVER decides the buyer, sale, collector, campaign or status
 * of a movement (7.1), and nothing it produces confirms anything by itself.
 *
 * This module is pure types: no I/O, no env, no `$lib` aliases (scripts import it through tsx).
 */

/** The values of the `source` enum that are external, i.e. implemented by a Strategy. */
export type ExternalSourceId = 'mercadopago' | 'bank_statement' | 'email';

/** The `verification` levels of 7.3. A source declares the highest one it can produce. */
export type VerificationLevel =
	'unverified' | 'declared' | 'authenticated' | 'provider_confirmed' | 'statement_confirmed';

/** Third-party payer data (6.3). Always optional, never required to create a movement. */
export interface NormalizedPayer {
	holderName: string | null;
	/** CUIT/CUIL, digits as the provider gave them (the DB normalises). */
	taxId: string | null;
	cbu: string | null;
	alias: string | null;
}

/** One incoming movement, 1:1 with the source contract (7.1). */
export interface NormalizedMovement {
	/** Stable, unique per source (7.2). */
	sourceRef: string;
	/** Decimal string with at most 2 decimals ("1234.50"). Never a float. */
	grossAmount: string;
	/** ISO 4217. The DB records anything but ARS as a `failed` ingestion event. */
	currency: string;
	/** ISO 8601 WITH offset. */
	paidAt: string;
	paidAtPrecision: 'instant' | 'date_only';
	/** `in` is a movement; anything else is stored by the DB as an `ignored` event. */
	direction: 'in' | 'out';
	/** Needed for cross-source dedup together with `receivingAccount`. */
	operationNumber?: string;
	receivingAccount?: string;
	/** Informational only. Decimal string. */
	providerFee?: string;
	/** Raw text of what the payer wrote. */
	concept?: string;
	payer?: NormalizedPayer;
	/**
	 * The raw event as stored in `ingestion_events.payload`. It must NOT contain a top-level `payer` key
	 * (the DB reads `payload.payer` as the redaction/payer-account object): put payer data in `payer`.
	 */
	raw: Record<string, unknown>;
	/** Level this source reached for THIS record (e.g. fetched by id with our token vs. a bare webhook body). */
	verification: VerificationLevel;
	/** What was checked, stored in `ingestion_events.verification_result`. */
	verificationResult: Record<string, unknown>;
}

export type NormalizeResult<Raw = unknown> =
	{ ok: true; movement: NormalizedMovement } | { ok: false; reason: string; raw: Raw };

/**
 * A movement source. `normalize` is PURE: same input, same output, no I/O, no clock, no env. Everything
 * that can fail for external reasons (network, signature, parsing a file) lives in the capability
 * interfaces or in the code that produces `Raw`.
 */
export interface MovementSource<Raw = unknown> {
	readonly id: ExternalSourceId;
	/** Highest verification level this source can produce (7.3). */
	readonly maxVerification: VerificationLevel;
	normalize(raw: Raw): NormalizeResult<Raw>;
}

/** Sources that can be queried by our own credentials: polling and reconciliation (7.4). */
export interface FetchableSource<Raw = unknown> {
	/** `null` when the provider has no such record. */
	fetchByRef(ref: string): Promise<Raw | null>;
	/** Records in `[from, to]`, oldest first. Pagination and rate limits are the source's business. */
	list(range: { from: Date; to: Date }): AsyncIterable<Raw>;
}

export interface NotificationRequest {
	/** Lower-cased header names. */
	headers: Readonly<Record<string, string | undefined>>;
	url: URL;
	/** Parsed body. NEVER trusted: at most it says which ref to fetch (7.4). */
	body: unknown;
}

export type NotificationAuthResult = { ok: true; refs: string[] } | { ok: false; reason: string };

/** Sources that are pushed notifications (webhook). The result is "go fetch these refs", never a movement. */
export interface NotifiedSource {
	authenticateNotification(request: NotificationRequest): NotificationAuthResult;
}

/**
 * How the planned sources plug in (none implemented yet):
 *
 * - `bank_statement`: a file source. Implements only `MovementSource<StatementLine>` where `StatementLine`
 *   is one parsed row (a parser turns the uploaded CSV/xlsx into lines and records the file checksum).
 *   `normalize` builds the sourceRef from the bank operation number or, when absent, a hash of
 *   (account, date, amount, description, sequence) (7.2). It produces `statement_confirmed`. It is neither
 *   fetchable nor notified: the upload action calls `ingestFromSource` once per line.
 * - `email`: a mailbox source. `MovementSource<ParsedEmail>` where the raw is the message plus the
 *   DKIM/SPF/DMARC results read from the receiving server; the per-sender parser (versioned) runs before
 *   `normalize`, which returns `{ ok: false }` for non-allow-listed senders or failed authentication. It
 *   produces `authenticated`. sourceRef = Message-ID. It may implement `FetchableSource.list` to poll the
 *   mailbox, but not `fetchByRef`.
 */
