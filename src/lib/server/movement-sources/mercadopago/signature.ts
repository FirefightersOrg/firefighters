import { createHmac, timingSafeEqual } from 'node:crypto';

/**
 * Mercado Pago webhook `x-signature` verification.
 *
 * Header: `x-signature: ts=<epoch>,v1=<hex hmac>`. Manifest (the signed template):
 *   `id:<data.id>;request-id:<x-request-id>;ts:<ts>;`
 * HMAC-SHA256 with the application's webhook secret, hex encoded.
 *
 * Verified against (see docs/movement-sources.md): the official `mercadopago` npm package v3.7.0
 * (`dist/utils/webhook/index.js`: `buildManifest`, `parseSignatureHeader`, constant-time compare, optional
 * tolerance, `ts` in epoch seconds) and Mercado Pago's webhook documentation, which says that `data.id`
 * comes from the notification URL query string and, when alphanumeric, must be lower-cased. Numeric payment
 * ids are unaffected. Like the SDK, a part whose value is missing is left out of the manifest.
 * QR-code notifications are not signed by Mercado Pago and never pass this check.
 */

export type SignatureFailure =
	| 'missing_signature'
	| 'malformed_signature'
	| 'missing_hash'
	| 'signature_mismatch'
	| 'stale_timestamp';

export type SignatureResult = { ok: true } | { ok: false; reason: SignatureFailure };

export interface VerifySignatureInput {
	xSignature: string | undefined;
	xRequestId: string | undefined;
	/** The `data.id` query parameter of the notification URL. */
	dataId: string | undefined;
	secret: string;
	/** Maximum clock drift in seconds (default 300). */
	toleranceSeconds?: number;
	/** Injected clock, epoch milliseconds. */
	now?: () => number;
}

export function buildManifest(
	dataId: string | undefined,
	requestId: string | undefined,
	ts: string
): string {
	const parts: string[] = [];
	if (dataId) parts.push(`id:${dataId.toLowerCase()}`);
	if (requestId) parts.push(`request-id:${requestId}`);
	parts.push(`ts:${ts}`);
	return parts.join(';') + ';';
}

function parseHeader(header: string): { ts?: string; v1?: string } {
	const out: { ts?: string; v1?: string } = {};
	for (const part of header.split(',')) {
		const eq = part.indexOf('=');
		if (eq === -1) continue;
		const key = part.slice(0, eq).trim().toLowerCase();
		const value = part.slice(eq + 1).trim();
		if (key === 'ts' && value) out.ts = value;
		else if (key === 'v1' && value) out.v1 = value;
	}
	return out;
}

export function verifyMercadoPagoSignature(input: VerifySignatureInput): SignatureResult {
	const header = input.xSignature?.trim();
	if (!header) return { ok: false, reason: 'missing_signature' };
	const { ts, v1 } = parseHeader(header);
	if (!ts || !/^\d+$/.test(ts)) return { ok: false, reason: 'malformed_signature' };
	if (!v1) return { ok: false, reason: 'missing_hash' };

	const manifest = buildManifest(input.dataId?.trim(), input.xRequestId?.trim(), ts);
	const expected = createHmac('sha256', input.secret).update(manifest).digest();
	const given = /^[0-9a-f]+$/i.test(v1) && v1.length % 2 === 0 ? Buffer.from(v1, 'hex') : null;
	if (!given || given.length !== expected.length || !timingSafeEqual(given, expected)) {
		return { ok: false, reason: 'signature_mismatch' };
	}

	// ts is epoch seconds; tolerate epoch milliseconds defensively.
	const tsMs = ts.length >= 13 ? Number(ts) : Number(ts) * 1000;
	const now = (input.now ?? Date.now)();
	if (Math.abs(now - tsMs) / 1000 > (input.toleranceSeconds ?? 300)) {
		return { ok: false, reason: 'stale_timestamp' };
	}
	return { ok: true };
}
