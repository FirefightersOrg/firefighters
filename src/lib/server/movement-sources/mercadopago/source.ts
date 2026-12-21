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
	toleranceSeconds?: number;
	now?: () => number;
	/** Page size of `list` (default 50). */
	pageSize?: number;
}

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

/** The stored raw copy: the payer sections are removed (they go to `payer`, never to the payload). */
function redactedRaw(p: MpPayment): Record<string, unknown> {
	const raw = structuredClone(p) as Record<string, unknown>;
	delete raw.payer;
	const add = raw.additional_info as Record<string, unknown> | null | undefined;
	if (add && typeof add === 'object') delete add.payer;
	const bank = (raw.point_of_interaction as MpPayment['point_of_interaction'])?.transaction_data
		?.bank_info;
	if (bank && typeof bank === 'object') delete bank.payer;
	return raw;
}

export function normalizeMercadoPago(
	input: MercadoPagoRaw,
	receivingAccount?: string
): NormalizeResult<MercadoPagoRaw> {
	const fail = (reason: string): NormalizeResult<MercadoPagoRaw> => ({
		ok: false,
		reason,
		raw: input
	});
	const p = input?.payment;
	if (!p || typeof p !== 'object') return fail('invalid_payment');
	if (input.provenance !== 'fetched') return fail('not_fetched_from_provider');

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
		for (const f of p.fee_details) {
			const d = toDecimalString(f?.amount);
			if (d === null) return fail('invalid_fee');
			cents += Math.round(Number(d) * 100);
		}
		providerFee = toDecimalString(cents / 100)!;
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
	const payer = mapPayer(p);

	const movement: NormalizedMovement = {
		sourceRef,
		grossAmount,
		currency,
		paidAt,
		paidAtPrecision: 'instant',
		// A payment in a collector's search results is money received. TODO: confirm with the probe how
		// outgoing money looks (operation_type) before relying on this for a payout-heavy account.
		direction: 'in',
		...(operationNumber && receivingAccount ? { operationNumber, receivingAccount } : {}),
		...(providerFee !== undefined ? { providerFee } : {}),
		...(concept ? { concept } : {}),
		...(payer ? { payer } : {}),
		raw: redactedRaw(p),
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
	return {
		id: 'mercadopago',
		maxVerification: 'provider_confirmed',

		normalize: (raw) => normalizeMercadoPago(raw, config.receivingAccount),

		async fetchByRef(ref) {
			const payment = await config.client.getPayment(ref);
			return payment ? { payment, provenance: 'fetched' } : null;
		},

		async *list({ from, to }) {
			let offset = 0;
			for (;;) {
				const page = await config.client.searchPayments({ from, to, offset, limit: pageSize });
				for (const payment of page.results) yield { payment, provenance: 'fetched' as const };
				offset = page.paging.offset + page.results.length;
				if (page.results.length === 0 || offset >= page.paging.total) return;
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
