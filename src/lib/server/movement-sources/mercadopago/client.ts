/**
 * Minimal Mercado Pago REST client (fetch only, no `mercadopago` SDK). The access token is injected by
 * the caller; this module never reads the environment.
 */

export const MP_API_BASE = 'https://api.mercadopago.com';

/** The subset of a payment object the app reads. Everything is optional: the API is not under our control. */
export interface MpPayment {
	id?: number | string;
	status?: string;
	status_detail?: string;
	operation_type?: string;
	payment_type_id?: string;
	payment_method_id?: string;
	currency_id?: string;
	description?: string | null;
	transaction_amount?: number;
	transaction_amount_refunded?: number;
	net_received_amount?: number;
	date_created?: string;
	date_approved?: string | null;
	money_release_date?: string | null;
	fee_details?: { type?: string; amount?: number; fee_payer?: string }[];
	transaction_details?: { bank_transfer_id?: number | string | null; [k: string]: unknown };
	collector_id?: number | string | null;
	external_reference?: string | null;
	point_of_interaction?: {
		type?: string;
		sub_type?: string;
		transaction_data?: {
			e2e_id?: string | null;
			bank_info?: {
				payer?: Record<string, unknown> | null;
				collector?: Record<string, unknown> | null;
				[k: string]: unknown;
			} | null;
			[k: string]: unknown;
		} | null;
		[k: string]: unknown;
	};
	payer?: Record<string, unknown> | null;
	additional_info?: Record<string, unknown> | null;
	[k: string]: unknown;
}

export interface SearchParams {
	from: Date;
	to: Date;
	offset?: number;
	limit?: number;
}

export interface SearchPage {
	results: MpPayment[];
	paging: { total: number; offset: number; limit: number };
}

export class MercadoPagoApiError extends Error {
	constructor(
		message: string,
		readonly status: number,
		/** First `cause[].code` of the error body, when present (e.g. 2001). */
		readonly causeCode?: number
	) {
		super(message);
		this.name = 'MercadoPagoApiError';
	}
}

export interface MercadoPagoClientOptions {
	accessToken: string;
	fetch?: typeof fetch;
	sleep?: (ms: number) => Promise<void>;
	/** Attempts for HTTP 429 (default 5), with exponential backoff from `backoffMs`. */
	maxRetries?: number;
	backoffMs?: number;
	/** Wait before retrying a search rejected with error 2001 (default 61s). */
	duplicateSearchWaitMs?: number;
}

export interface MercadoPagoClient {
	getPayment(id: string): Promise<MpPayment | null>;
	searchPayments(params: SearchParams): Promise<SearchPage>;
}

const defaultSleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

export function createMercadoPagoClient(opts: MercadoPagoClientOptions): MercadoPagoClient {
	const doFetch = opts.fetch ?? fetch;
	const sleep = opts.sleep ?? defaultSleep;
	const maxRetries = opts.maxRetries ?? 5;
	const backoffMs = opts.backoffMs ?? 1000;
	const dupWait = opts.duplicateSearchWaitMs ?? 61_000;

	async function request(path: string): Promise<{ status: number; body: unknown }> {
		for (let attempt = 0; ; attempt++) {
			const res = await doFetch(`${MP_API_BASE}${path}`, {
				headers: { Authorization: `Bearer ${opts.accessToken}`, Accept: 'application/json' }
			});
			if (res.status === 429 && attempt < maxRetries) {
				const retryAfter = Number(res.headers.get('retry-after'));
				await sleep(
					Number.isFinite(retryAfter) && retryAfter > 0
						? retryAfter * 1000
						: backoffMs * 2 ** attempt
				);
				continue;
			}
			const text = await res.text();
			let body: unknown;
			try {
				body = text ? JSON.parse(text) : null;
			} catch {
				body = null;
			}
			return { status: res.status, body };
		}
	}

	function fail(status: number, body: unknown): never {
		const b = (body ?? {}) as { message?: unknown; cause?: { code?: unknown }[] };
		const code = Number(b.cause?.[0]?.code);
		// Never include the request (token) or the full body: only the API's own message.
		throw new MercadoPagoApiError(
			`Mercado Pago API error ${status}${typeof b.message === 'string' ? `: ${b.message}` : ''}`,
			status,
			Number.isFinite(code) ? code : undefined
		);
	}

	return {
		async getPayment(id) {
			if (!/^\d+$/.test(id)) throw new Error('Invalid payment id');
			const { status, body } = await request(`/v1/payments/${id}`);
			if (status === 404) return null;
			if (status !== 200) fail(status, body);
			return body as MpPayment;
		},

		async searchPayments({ from, to, offset = 0, limit = 50 }) {
			const qs = new URLSearchParams({
				sort: 'date_created',
				criteria: 'asc',
				range: 'date_created',
				begin_date: from.toISOString(),
				end_date: to.toISOString(),
				offset: String(offset),
				limit: String(limit)
			});
			const path = `/v1/payments/search?${qs}`;
			let { status, body } = await request(path);
			// Repeating the same search within about a minute has been reported to fail with 2001: wait once and retry.
			if (
				status !== 200 &&
				(body as { cause?: { code?: unknown }[] } | null)?.cause?.[0]?.code === 2001
			) {
				await sleep(dupWait);
				({ status, body } = await request(path));
			}
			if (status !== 200) fail(status, body);
			const b = body as { results?: MpPayment[]; paging?: Partial<SearchPage['paging']> };
			return {
				results: b.results ?? [],
				paging: {
					total: b.paging?.total ?? 0,
					offset: b.paging?.offset ?? offset,
					limit: b.paging?.limit ?? limit
				}
			};
		}
	};
}
