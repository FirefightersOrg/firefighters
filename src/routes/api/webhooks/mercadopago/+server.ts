/**
 * Mercado Pago webhook (SAN-232). Public route: the only authentication is the `x-signature` HMAC.
 *
 * `MP_WEBHOOK_MODE`:
 * - `observe` (default, any value other than `ingest`): verify and log. No database, no API call.
 * - `ingest`: fetch each signed ref with the server token and write it through `ingestFromSource`.
 *
 * Every outcome is ONE JSON log line with `event: 'mp_webhook'`. Never log the body, payer data,
 * headers other than the ones picked here, or any secret (docs/mercadopago-probe.md).
 */
import { json, type RequestHandler } from '@sveltejs/kit';
import { env } from '$env/dynamic/private';
import { createMercadoPagoClient } from '$lib/server/movement-sources/mercadopago/client';
import {
	IngestError,
	ingestFromSource,
	type IngestOutcome
} from '$lib/server/movement-sources/ingest';
import { createMovementSource } from '$lib/server/movement-sources/registry';
import { createSupabaseAdminClient } from '$lib/server/supabase/admin';

const MAX_BODY_BYTES = 64 * 1024;
/** Database errors that a redelivery cannot fix (same reference with other content). */
const PERMANENT_DB_CODES = new Set(['22023']);
/** `authenticateNotification` reasons that come AFTER a valid signature. */
const IGNORED_REASONS = new Set(['unsupported_topic', 'invalid_data_id']);

/** `null` when the body is larger than the cap. */
async function readBody(request: Request): Promise<string | null> {
	if (Number(request.headers.get('content-length')) > MAX_BODY_BYTES) return null;
	if (!request.body) return '';
	const reader = request.body.getReader();
	const chunks: Uint8Array[] = [];
	let size = 0;
	for (;;) {
		const { done, value } = await reader.read();
		if (done) break;
		size += value.byteLength;
		if (size > MAX_BODY_BYTES) {
			await reader.cancel();
			return null;
		}
		chunks.push(value);
	}
	return Buffer.concat(chunks).toString('utf8');
}

function parseBody(text: string): Record<string, unknown> {
	try {
		const parsed: unknown = JSON.parse(text);
		return parsed && typeof parsed === 'object' ? (parsed as Record<string, unknown>) : {};
	} catch {
		return {};
	}
}

/** Log value from an untrusted input: scalars only, truncated. */
function field(v: unknown): string | undefined {
	if (typeof v !== 'string' && typeof v !== 'number') return undefined;
	return String(v).slice(0, 200) || undefined;
}

/** What the live test needs to know about a delivery. */
function describeDelivery(request: Request, url: URL, body: Record<string, unknown>) {
	const receivedAt = new Date();
	const ts = /(?:^|,)\s*ts\s*=\s*(\d+)/.exec(request.headers.get('x-signature') ?? '')?.[1];
	// `ts` is epoch seconds; milliseconds are tolerated, as in signature.ts.
	const tsMs = ts ? (ts.length >= 13 ? Number(ts) : Number(ts) * 1000) : undefined;
	// Unsigned requests are logged too: names and values are truncated like every other input.
	const attemptHeaders = [...request.headers]
		.filter(([name]) => /retry|attempt/i.test(name))
		.slice(0, 5)
		.map(([name, value]) => [name.slice(0, 50), field(value)]);
	return {
		topic: field(url.searchParams.get('type') ?? url.searchParams.get('topic') ?? body.type),
		action: field(body.action),
		dataId: field(
			url.searchParams.get('data.id') ?? (body.data as { id?: unknown } | undefined)?.id
		),
		requestId: field(request.headers.get('x-request-id')),
		signatureTs: field(ts),
		receivedAt: receivedAt.toISOString(),
		lagSeconds:
			tsMs === undefined ? undefined : Math.round((receivedAt.getTime() - tsMs) / 100) / 10,
		dateCreated: field(body.date_created),
		userAgent: field(request.headers.get('user-agent')),
		attempts: field(body.attempts),
		attemptHeaders: attemptHeaders.length > 0 ? Object.fromEntries(attemptHeaders) : undefined
	};
}

function log(outcome: string, data: Record<string, unknown> = {}) {
	const line = JSON.stringify({ event: 'mp_webhook', outcome, ...data });
	if (outcome === 'error' || outcome === 'not_configured') console.error(line);
	else if (outcome === 'bad_signature') console.warn(line);
	else console.log(line);
}

const reply = (status: number, outcome: string) => json({ outcome }, { status });

/** Maps the `movement_ingest` answer to what gets logged. */
function summarize(outcome: IngestOutcome): { outcome: string; reason?: string } {
	if (outcome.status === 'skipped') return { outcome: 'skipped', reason: outcome.reason };
	const { created, replay, failed, dismissed, movement_id } = outcome.result;
	if (created) return { outcome: 'inserted' };
	if (dismissed) return { outcome: 'skipped', reason: 'dismissed_event' };
	if (failed) return { outcome: 'skipped', reason: 'failed_event' };
	if (replay || movement_id) return { outcome: 'duplicate' };
	return { outcome: 'skipped', reason: 'event_without_movement' };
}

export const POST: RequestHandler = async ({ request, url }) => {
	const text = await readBody(request);
	if (text === null) {
		log('too_large');
		return reply(413, 'too_large');
	}
	const body = parseBody(text);
	const delivery = describeDelivery(request, url, body);

	const mode = env.MP_WEBHOOK_MODE?.trim() === 'ingest' ? 'ingest' : 'observe';
	const webhookSecret = env.MP_WEBHOOK_SECRET?.trim();
	const accessToken = mode === 'ingest' ? (env.MP_ACCESS_TOKEN?.trim() ?? '') : '';
	const accountUserId = mode === 'ingest' ? (env.MP_ACCOUNT_USER_ID?.trim() ?? '') : '';
	const missing = [
		!webhookSecret && 'MP_WEBHOOK_SECRET',
		mode === 'ingest' && !accessToken && 'MP_ACCESS_TOKEN',
		mode === 'ingest' && !accountUserId && 'MP_ACCOUNT_USER_ID'
	].filter(Boolean);
	if (!webhookSecret || missing.length > 0) {
		log('not_configured', { missing, ...delivery });
		return reply(503, 'not_configured');
	}

	const source = createMovementSource('mercadopago', {
		// One retry on 429: the default backoff outlasts Mercado Pago's delivery timeout.
		client: createMercadoPagoClient({ accessToken, maxRetries: 1 }),
		webhookSecret,
		accountUserId,
		receivingAccount: env.MP_RECEIVING_ACCOUNT?.trim() || undefined
	});
	const auth = source.authenticateNotification({
		headers: Object.fromEntries(request.headers),
		url,
		body
	});
	if (!auth.ok && !IGNORED_REASONS.has(auth.reason)) {
		log('bad_signature', { reason: auth.reason, ...delivery });
		return reply(401, 'bad_signature');
	}

	if (mode === 'observe') {
		log('observed', delivery);
		return reply(200, 'observed');
	}
	if (!auth.ok) {
		log('ignored', { reason: auth.reason, ...delivery });
		return reply(200, 'ignored');
	}

	for (const ref of auth.refs) {
		try {
			const raw = await source.fetchByRef(ref);
			const result = raw
				? summarize(
						await ingestFromSource(source, raw, {
							client: createSupabaseAdminClient(),
							requestId: crypto.randomUUID()
						})
					)
				: { outcome: 'skipped', reason: 'not_found' };
			log(result.outcome, { ...delivery, dataId: ref, reason: result.reason });
		} catch (e) {
			const code = e instanceof IngestError ? e.code : undefined;
			if (code && PERMANENT_DB_CODES.has(code)) {
				log('skipped', { ...delivery, dataId: ref, reason: `db_${code}` });
				continue;
			}
			// Only the error class, status and code: messages may carry data.
			log('error', {
				...delivery,
				dataId: ref,
				error: e instanceof Error ? e.name : 'unknown',
				status: (e as { status?: number }).status,
				code
			});
			return reply(500, 'error');
		}
	}
	return reply(200, 'processed');
};
