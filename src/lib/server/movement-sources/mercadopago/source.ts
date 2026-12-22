import type {
	FetchableSource,
	MovementSource,
	NormalizedMovement,
	NormalizedPayer,
	NormalizeResult,
	NotificationAuthResult,
	NotificationRequest,
	NotifiedSource
} from '../types';
import type { MercadoPagoClient, MpPayment } from './client';
import { verifyMercadoPagoSignature } from './signature';

/**
 * Where a payment object came from. Only a payment that WE fetched from the API with our own token is
 * trusted (7.4); a webhook body or any pasted JSON is `untrusted` and never becomes a movement.
 */
export type MercadoPagoProvenance = 'fetched' | 'untrusted';

export interface MercadoPagoRaw {
	payment: MpPayment;
	provenance: MercadoPagoProvenance;
}

export interface MercadoPagoSourceConfig {
	client: MercadoPagoClient;
	/** Webhook secret of the Mercado Pago application. */
	webhookSecret: string;
	/**
	 * Identifier of the receiving account (our CVU/CBU or MP account id). The DB requires it whenever an
	 * operation number is stored (cross-source dedup keys on `(receiving_account, operation_number)`), so
	 * without it no operation number is sent.
	 */
	receivingAccount?: string;
	/**
	 * Mercado Pago user id of the receiving account. REQUIRED: the payment search also returns payments the
	 * account MADE (e.g. its owner's purchase in a store), so only `collector_id === accountUserId` is money
	 * in. Another collector gets `direction: 'out'` (the DB stores it as `ignored`). When empty, `normalize`
	 * refuses every payment (`account_user_id_not_configured`) rather than assume money in.
	 */
	accountUserId: string;
	toleranceSeconds?: number;
	now?: () => number;
	/** Page size of `list` (default 50). */
	pageSize?: number;
	/** `list` splits its range into windows of this length (default one day): search caps `offset`. */
	windowMs?: number;
}

export type NormalizeOptions = Partial<
	Pick<MercadoPagoSourceConfig, 'receivingAccount' | 'accountUserId'>
>;

export type MercadoPagoSource = MovementSource<MercadoPagoRaw> &
	FetchableSource<MercadoPagoRaw> &
	NotifiedSource;

/** `12.5` -> "12.50". `null` when not a finite number or with more than 2 decimals (never round money). */
export function toDecimalString(n: unknown): string | null {
	if (typeof n !== 'number' || !Number.isFinite(n)) return null;
	const cents = Math.round(n * 100);
	if (Math.abs(n * 100 - cents) > 1e-6) return null;
	const sign = cents < 0 ? '-' : '';
	const abs = Math.abs(cents);
	return `${sign}${Math.floor(abs / 100)}.${String(abs % 100).padStart(2, '0')}`;
}

const ISO_WITH_OFFSET = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})$/;

function validIsoWithOffset(v: unknown): v is string {
	return typeof v === 'string' && ISO_WITH_OFFSET.test(v) && !Number.isNaN(Date.parse(v));
}

function str(v: unknown): string | null {
	if (typeof v === 'string' && v.trim()) return v.trim();
	if (typeof v === 'number' && Number.isFinite(v)) return String(v);
	return null;
}

/** Operation types that are money received by the collector. Anything else (investment, withdrawals...) is refused. */
const INCOMING_OPERATION_TYPES = new Set(['account_fund', 'money_transfer', 'regular_payment']);

/** Descriptions Mercado Pago fills in by default: they say nothing the payer wrote. */
const GENERIC_DESCRIPTIONS = new Set(['bank transfer', 'varios', 'transferencia']);

/**
 * Payer mapping, from the 2026-12-21 probe (docs/mercadopago-probe.md):
 * - Bank -> CVU (`account_fund`, `INTER_PSP`): top-level `payer.*` is the RECEIVING account itself and
 *   `bank_info.payer` is all null. It is never mapped from the top level.
 * - Mercado Pago -> Mercado Pago (`money_transfer`, `INTRA_PSP`): top-level `payer` is the sender; only
 *   its CUIT/CUIL is taken (no names arrive).
 * - `bank_info.payer` is kept as a future-proof fallback, used only when it carries non-null values.
 * Defensive guard: a payer whose id equals `collector_id` is the receiving account and is dropped.
 */
function mapPayer(p: MpPayment): NormalizedPayer | undefined {
	const poi = p.point_of_interaction;
	const intra = poi?.sub_type === 'INTRA_PSP' || p.operation_type === 'money_transfer';
	const top = p.payer;
	if (intra && top && typeof top === 'object') {
		const isCollector = str(top.id) !== null && str(top.id) === str(p.collector_id);
		const ident = top.identification as Record<string, unknown> | null | undefined;
		const type = str(ident?.type)?.toUpperCase();
		const digits = str(ident?.number)?.replace(/\D/g, '') || null;
		if (!isCollector && digits && (type === 'CUIT' || type === 'CUIL')) {
			return { holderName: null, taxId: digits, cbu: null, alias: null };
		}
	}
	const bp = poi?.transaction_data?.bank_info?.payer;
	if (!bp || typeof bp !== 'object') return undefined;
	const rec = bp as Record<string, unknown>;
	const ident = rec.identification as Record<string, unknown> | string | number | undefined;
	const payer: NormalizedPayer = {
		holderName: str(rec.long_name) ?? str(rec.name),
		taxId:
			str(typeof ident === 'object' && ident ? ident.number : ident) ??
			str(rec.identification_number),
		cbu: str(rec.account_id) ?? str(rec.cbu),
		alias: str(rec.alias)
	};
	return Object.values(payer).some((v) => v !== null) ? payer : undefined;
}

/** Drops `null`, `undefined` and empty objects, so "missing" and "null" give the same stored payload. */
function compact(o: Record<string, unknown>): Record<string, unknown> | undefined {
	const entries = Object.entries(o).filter(([, v]) => v !== null && v !== undefined);
	return entries.length > 0 ? Object.fromEntries(entries) : undefined;
}

/**
 * The stored raw copy: an ALLOW-LIST of the fields that define the movement. Two reasons:
 * - `movement_ingest` hashes the payload, and the same payment changes over time (`date_last_updated`,
 *   `money_release_status`, `status_detail`...). With the whole object, a webhook followed by a poll would
 *   fail with "source reference reused with different content".
 * - Third-party personal data (`payer`, `card.cardholder`, card digits, `additional_info`, `bank_info`)
 *   never reaches `ingestion_events`, where the payer purge (6.3) could not reach it.
 * Adding a field here changes the hash of payments already ingested: their next fetch would be refused.
 */
function stableRaw(p: MpPayment): Record<string, unknown> {
	const fees = (p.fee_details ?? [])
		.map((f) => compact({ type: f?.type, amount: f?.amount, fee_payer: f?.fee_payer }) ?? {})
		.sort((x, y) => JSON.stringify(x).localeCompare(JSON.stringify(y)));
	const poi = p.point_of_interaction;
	return compact({
		id: str(p.id),
		operation_type: p.operation_type,
		payment_type_id: p.payment_type_id,
		payment_method_id: p.payment_method_id,
		status: p.status,
		transaction_amount: p.transaction_amount,
		currency_id: p.currency_id,
		date_approved: p.date_approved,
		date_created: p.date_created,
		description: p.description,
		external_reference: p.external_reference,
		collector_id: str(p.collector_id),
		fee_details: fees.length > 0 ? fees : undefined,
		point_of_interaction: compact({
			type: poi?.type,
			sub_type: poi?.sub_type,
			transaction_data: compact({ e2e_id: str(poi?.transaction_data?.e2e_id) })
		}),
		transaction_details: compact({
			bank_transfer_id: str(p.transaction_details?.bank_transfer_id)
		})
	})!;
}

export function normalizeMercadoPago(
	input: MercadoPagoRaw,
	{ receivingAccount, accountUserId }: NormalizeOptions = {}
): NormalizeResult<MercadoPagoRaw> {
	const fail = (reason: string): NormalizeResult<MercadoPagoRaw> => ({
		ok: false,
		reason,
		raw: input
	});
	const p = input?.payment;
	if (!p || typeof p !== 'object') return fail('invalid_payment');
	if (input.provenance !== 'fetched') return fail('not_fetched_from_provider');
	if (!accountUserId) return fail('account_user_id_not_configured');

	const sourceRef = str(p.id);
	if (!sourceRef || !/^\d+$/.test(sourceRef)) return fail('missing_id');
	if (!INCOMING_OPERATION_TYPES.has(p.operation_type ?? ''))
		return fail(`operation_type_${p.operation_type ?? 'missing'}`);
	if (p.status !== 'approved') return fail(`status_${p.status ?? 'missing'}`);
	if ((p.transaction_amount_refunded ?? 0) > 0) return fail('refunded');

	const grossAmount = toDecimalString(p.transaction_amount);
	if (grossAmount === null || Number(grossAmount) <= 0) return fail('invalid_amount');
	const currency = str(p.currency_id);
	if (!currency) return fail('missing_currency');

	const paidAt = [p.date_approved, p.date_created].find(validIsoWithOffset);
	if (!paidAt) return fail('missing_date');

	let providerFee: string | undefined;
	if (Array.isArray(p.fee_details) && p.fee_details.length > 0) {
		let cents = 0;
		// Only what the receiving account pays is discounted: a fee paid by the payer (e.g. financing) is not.
		const own = p.fee_details.filter((f) => !f?.fee_payer || f.fee_payer === 'collector');
		for (const f of own) {
			const d = toDecimalString(f?.amount);
			if (d === null) return fail('invalid_fee');
			cents += Math.round(Number(d) * 100);
		}
		if (own.length > 0) providerFee = toDecimalString(cents / 100)!;
	}

	// Operation number: `transaction_data.e2e_id` (interbank end-to-end id, the one most likely to match a
	// statement or email) first, then `transaction_details.bank_transfer_id`. Both are kept in
	// verificationResult for later reconciliation. Only sent with a receiving account (see config).
	const td = p.point_of_interaction?.transaction_data;
	const e2eId = str(td?.e2e_id);
	const bankTransferId = str(p.transaction_details?.bank_transfer_id);
	const operationNumber = e2eId ?? bankTransferId ?? undefined;
	const description = str(p.description);
	const concept =
		description && !GENERIC_DESCRIPTIONS.has(description.toLowerCase()) ? description : undefined;
	const collectorId = str(p.collector_id);
	// Without a collector we cannot tell whether the money came in.
	if (!collectorId) return fail('missing_collector_id');
	const direction = collectorId === accountUserId ? 'in' : 'out';
	// On money out the top-level payer is our own account: no payer data at all.
	const payer = direction === 'in' ? mapPayer(p) : undefined;

	const movement: NormalizedMovement = {
		sourceRef,
		grossAmount,
		currency,
		paidAt,
		paidAtPrecision: 'instant',
		direction,
		...(operationNumber && receivingAccount ? { operationNumber, receivingAccount } : {}),
		...(providerFee !== undefined ? { providerFee } : {}),
		...(concept ? { concept } : {}),
		...(payer ? { payer } : {}),
		raw: stableRaw(p),
		verification: 'provider_confirmed',
		verificationResult: {
			check: 'fetched_from_provider_by_id',
			provider: 'mercadopago',
			status: p.status,
			operation_type: p.operation_type ?? null,
			sub_type: p.point_of_interaction?.sub_type ?? null,
			bank_transfer_id: bankTransferId,
			e2e_id: e2eId
		}
	};
	return { ok: true, movement };
}

export function createMercadoPagoSource(config: MercadoPagoSourceConfig): MercadoPagoSource {
	const pageSize = config.pageSize ?? 50;
	const windowMs = config.windowMs ?? 86_400_000;
	return {
		id: 'mercadopago',
		maxVerification: 'provider_confirmed',

		normalize: (raw) => normalizeMercadoPago(raw, config),

		async fetchByRef(ref) {
			const payment = await config.client.getPayment(ref);
			return payment ? { payment, provenance: 'fetched' } : null;
		},

		async *list({ from, to }) {
			// Both ends are inclusive, so each window ends 1 ms before the next one starts.
			for (let start = from.getTime(); start <= to.getTime(); start += windowMs) {
				const window = {
					from: new Date(start),
					to: new Date(Math.min(start + windowMs - 1, to.getTime()))
				};
				let offset = 0;
				for (;;) {
					const page = await config.client.searchPayments({ ...window, offset, limit: pageSize });
					for (const payment of page.results) yield { payment, provenance: 'fetched' as const };
					offset = page.paging.offset + page.results.length;
					if (page.results.length === 0 || offset >= page.paging.total) break;
				}
			}
		},

		authenticateNotification({ headers, url, body }: NotificationRequest): NotificationAuthResult {
			const dataId = url.searchParams.get('data.id') ?? undefined;
			const sig = verifyMercadoPagoSignature({
				xSignature: headers['x-signature'],
				xRequestId: headers['x-request-id'],
				dataId,
				secret: config.webhookSecret,
				toleranceSeconds: config.toleranceSeconds,
				now: config.now
			});
			if (!sig.ok) return { ok: false, reason: sig.reason };
			// The signature covers the id from the query string. The body is not trusted: it is only read
			// to see the topic, and the id we fetch is the signed one.
			const topic =
				url.searchParams.get('type') ??
				url.searchParams.get('topic') ??
				(body as { type?: unknown } | null)?.type;
			if (topic !== 'payment') return { ok: false, reason: 'unsupported_topic' };
			if (!dataId || !/^\d+$/.test(dataId)) return { ok: false, reason: 'invalid_data_id' };
			return { ok: true, refs: [dataId] };
		}
	};
}
