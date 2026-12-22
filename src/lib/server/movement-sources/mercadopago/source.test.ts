import { createHmac } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import { createMercadoPagoClient, MercadoPagoApiError, type MpPayment } from './client';
import { toIngestArgs } from '../ingest';
import {
	createMercadoPagoSource,
	normalizeMercadoPago,
	toDecimalString,
	type MercadoPagoRaw,
	type NormalizeOptions
} from './source';
import { buildManifest, verifyMercadoPagoSignature } from './signature';

const payment = (over: Partial<MpPayment> = {}): MpPayment => ({
	id: 1234567890,
	status: 'approved',
	collector_id: 777,
	operation_type: 'money_transfer',
	currency_id: 'ARS',
	transaction_amount: 15000.5,
	date_created: '2026-12-01T10:00:00.000-03:00',
	date_approved: '2026-12-01T10:00:05.000-03:00',
	description: 'Bono 123',
	fee_details: [
		{ type: 'mercadopago_fee', amount: 10.1 },
		{ type: 'financing_fee', amount: 0.2 }
	],
	transaction_details: { bank_transfer_id: 987654321 },
	payer: { id: 1, identification: { number: '20111111112' }, email: 'x@example.test' },
	point_of_interaction: {
		type: 'CVU_TRANSFER',
		transaction_data: {
			e2e_id: 'E0000000000000000000000000000000',
			bank_info: {
				payer: {
					long_name: 'Ana Perez',
					identification: { number: '27222222223' },
					account_id: '0000003100000000000001'
				}
			}
		}
	},
	...over
});
const fetched = (p: MpPayment) => ({ payment: p, provenance: 'fetched' as const });

const normalize = (input: MercadoPagoRaw, opts: NormalizeOptions = {}) =>
	normalizeMercadoPago(input, { accountUserId: '777', ...opts });

describe('toDecimalString', () => {
	it('formats and refuses sub-cent amounts', () => {
		expect(toDecimalString(12.5)).toBe('12.50');
		expect(toDecimalString(0.07)).toBe('0.07');
		expect(toDecimalString(1.005)).toBeNull();
		expect(toDecimalString('1')).toBeNull();
	});
});

describe('normalizeMercadoPago', () => {
	it('turns an approved CVU transfer into a movement', () => {
		const r = normalize(fetched(payment()), { receivingAccount: 'CVU-TEST-1' });
		expect(r.ok).toBe(true);
		if (!r.ok) return;
		const m = r.movement;
		expect(m).toMatchObject({
			sourceRef: '1234567890',
			grossAmount: '15000.50',
			currency: 'ARS',
			paidAt: '2026-12-01T10:00:05.000-03:00',
			paidAtPrecision: 'instant',
			direction: 'in',
			providerFee: '10.30',
			operationNumber: 'E0000000000000000000000000000000',
			receivingAccount: 'CVU-TEST-1',
			concept: 'Bono 123',
			verification: 'provider_confirmed',
			payer: {
				holderName: 'Ana Perez',
				taxId: '27222222223',
				cbu: '0000003100000000000001',
				alias: null
			}
		});
	});

	it('keeps payer data out of the raw copy and never uses top-level payer', () => {
		const r = normalize(fetched(payment()), { receivingAccount: 'A' });
		if (!r.ok) throw new Error('expected ok');
		expect(JSON.stringify(r.movement.raw)).not.toContain('Ana Perez');
		expect(JSON.stringify(r.movement.raw)).not.toContain('20111111112');
		expect(r.movement.raw).not.toHaveProperty('payer');
		expect(r.movement.payer?.taxId).not.toBe('20111111112');
	});

	it('falls back to date_created and to bank_transfer_id, and omits the operation number without receiving account', () => {
		const p = payment({
			date_approved: null,
			point_of_interaction: { type: 'PSP_TRANSFER', transaction_data: {} }
		});
		const r = normalize(fetched(p), { receivingAccount: 'A' });
		if (!r.ok) throw new Error('expected ok');
		expect(r.movement.paidAt).toBe('2026-12-01T10:00:00.000-03:00');
		expect(r.movement.operationNumber).toBe('987654321');
		const noAcc = normalize(fetched(payment()));
		if (!noAcc.ok) throw new Error('expected ok');
		expect(noAcc.movement.operationNumber).toBeUndefined();
		expect(noAcc.movement.receivingAccount).toBeUndefined();
	});

	it('has no fee when fee_details is absent', () => {
		const r = normalize(fetched(payment({ fee_details: undefined })));
		if (!r.ok) throw new Error('expected ok');
		expect(r.movement.providerFee).toBeUndefined();
	});

	it.each([
		['pending', { status: 'pending' }, 'status_pending'],
		['refunded', { status: 'refunded' }, 'status_refunded'],
		['partially refunded', { transaction_amount_refunded: 100 }, 'refunded'],
		['no id', { id: undefined }, 'missing_id'],
		['no amount', { transaction_amount: undefined }, 'invalid_amount'],
		['zero amount', { transaction_amount: 0 }, 'invalid_amount'],
		['no currency', { currency_id: undefined }, 'missing_currency'],
		['no date', { date_approved: null, date_created: 'nonsense' }, 'missing_date'],
		[
			'date without offset',
			{ date_approved: '2026-12-01T10:00:00', date_created: undefined },
			'missing_date'
		]
	])('skips: %s', (_n, over, reason) => {
		const r = normalize(fetched(payment(over as Partial<MpPayment>)));
		expect(r).toMatchObject({ ok: false, reason });
	});

	it('refuses a payment that was not fetched with our token', () => {
		expect(normalize({ payment: payment(), provenance: 'untrusted' })).toMatchObject({
			ok: false,
			reason: 'not_fetched_from_provider'
		});
	});

	it('passes a non-ARS payment through so the DB records it as failed', () => {
		const r = normalize(fetched(payment({ currency_id: 'USD' })));
		expect(r.ok && r.movement.currency).toBe('USD');
	});
});

const accountFund = (over: Partial<MpPayment> = {}): MpPayment => ({
	id: 2000000001,
	status: 'approved',
	operation_type: 'account_fund',
	payment_type_id: 'bank_transfer',
	payment_method_id: 'cvu',
	currency_id: 'ARS',
	transaction_amount: 5000,
	date_created: '2026-12-02T09:00:00.000-03:00',
	date_approved: '2026-12-02T09:00:02.000-03:00',
	description: 'Bank Transfer',
	collector_id: 777,
	// The top-level payer is the RECEIVING account itself.
	payer: {
		id: 777,
		email: 'owner@example.test',
		identification: { type: 'CUIT', number: '30111111119' }
	},
	transaction_details: { bank_transfer_id: 123456789012 },
	point_of_interaction: {
		type: 'PSP_TRANSFER',
		sub_type: 'INTER_PSP',
		transaction_data: {
			e2e_id: '1234567890123456789',
			bank_info: { payer: { identification: {}, long_name: null }, collector: {} }
		}
	},
	...over
});
const mpToMp = (over: Partial<MpPayment> = {}): MpPayment => ({
	id: 2000000002,
	status: 'approved',
	operation_type: 'money_transfer',
	payment_type_id: 'account_money',
	payment_method_id: 'account_money',
	currency_id: 'ARS',
	transaction_amount: 700,
	date_approved: '2026-12-02T11:00:00.000-03:00',
	description: 'Varios',
	collector_id: 777,
	payer: {
		id: 888,
		email: 'sender@example.test',
		identification: { type: 'CUIT', number: '20-22222222-2' }
	},
	point_of_interaction: {
		type: 'PSP_TRANSFER',
		sub_type: 'INTRA_PSP',
		transaction_data: { e2e_id: '00000000-0000-4000-8000-000000000abc' }
	},
	...over
});

describe('real-probe cases (synthetic values)', () => {
	it('bank -> CVU: no payer, no generic concept, e2e id preferred, both ids kept', () => {
		const r = normalize(fetched(accountFund()), { receivingAccount: 'ACC' });
		if (!r.ok) throw new Error('expected ok');
		expect(r.movement.payer).toBeUndefined();
		expect(r.movement.concept).toBeUndefined();
		expect(r.movement.providerFee).toBeUndefined();
		expect(r.movement.operationNumber).toBe('1234567890123456789');
		expect(r.movement.verificationResult).toMatchObject({
			bank_transfer_id: '123456789012',
			e2e_id: '1234567890123456789',
			sub_type: 'INTER_PSP'
		});
	});

	it('MP -> MP: sender CUIT only, digits only, no name', () => {
		const r = normalize(fetched(mpToMp()), { receivingAccount: 'ACC' });
		if (!r.ok) throw new Error('expected ok');
		expect(r.movement.payer).toEqual({
			holderName: null,
			taxId: '20222222222',
			cbu: null,
			alias: null
		});
		expect(r.movement.concept).toBeUndefined();
		expect(r.movement.operationNumber).toBe('00000000-0000-4000-8000-000000000abc');
	});

	it('drops a payer that is the collector itself, even for money_transfer', () => {
		const r = normalize(
			fetched(
				mpToMp({ payer: { id: 777, identification: { type: 'CUIT', number: '30111111119' } } })
			)
		);
		if (!r.ok) throw new Error('expected ok');
		expect(r.movement.payer).toBeUndefined();
	});

	it('keeps a real concept and maps bank_info.payer only when it has values', () => {
		const p = accountFund({ description: 'Cuota bono 7' });
		p.point_of_interaction!.transaction_data!.bank_info = {
			payer: { long_name: 'Ana Perez', identification: { number: '27222222223' } }
		};
		const r = normalize(fetched(p));
		if (!r.ok) throw new Error('expected ok');
		expect(r.movement.concept).toBe('Cuota bono 7');
		expect(r.movement.payer).toMatchObject({ holderName: 'Ana Perez', taxId: '27222222223' });
	});

	it.each(['investment', 'cellphone_recharge', 'money_exchange', undefined])(
		'refuses operation_type %s',
		(t) => {
			const r = normalize(fetched(accountFund({ operation_type: t, status: 'approved' })));
			expect(r).toMatchObject({ ok: false, reason: `operation_type_${t ?? 'missing'}` });
		}
	);

	it('an authorized investment is never a movement', () => {
		expect(
			normalize(fetched(accountFund({ operation_type: 'investment', status: 'authorized' }))).ok
		).toBe(false);
	});
});

const payloadOf = (p: MpPayment) => {
	const r = normalize(fetched(p), { receivingAccount: 'ACC' });
	if (!r.ok) throw new Error(r.reason);
	return toIngestArgs(r.movement, { requestId: 'r' }, 'mercadopago').p_payload;
};

describe('stored payload', () => {
	it('is identical when the same payment is fetched again after it changed', () => {
		const first = payment({
			date_last_updated: '2026-12-01T10:00:05.000-03:00',
			money_release_status: 'pending',
			status_detail: 'accredited',
			money_release_date: null
		});
		const later = payment({
			date_last_updated: '2026-12-09T03:00:00.000-03:00',
			money_release_status: 'released',
			status_detail: 'other',
			money_release_date: '2026-12-09T00:00:00.000-03:00',
			fee_details: [...first.fee_details!].reverse(),
			external_reference: null
		});
		expect(payloadOf(later)).toEqual(payloadOf(first));
	});

	it('keeps no card, additional_info or third-party payer data', () => {
		const payload = payloadOf(
			accountFund({
				operation_type: 'regular_payment',
				card: {
					first_six_digits: '450799',
					last_four_digits: '4905',
					cardholder: { name: 'Carlos Gomez', identification: { number: '33333333' } }
				},
				additional_info: { payer: { first_name: 'Carlos' }, ip_address: '10.0.0.1' }
			})
		);
		expect(payload).not.toHaveProperty('card');
		expect(payload).not.toHaveProperty('payer');
		expect(payload).not.toHaveProperty('additional_info');
		expect(JSON.stringify(payload)).not.toMatch(/Carlos|33333333|450799|4905|30111111119|example/);
	});
});

describe('fee payer', () => {
	it('sums only what the receiving account pays', () => {
		const r = normalize(
			fetched(
				payment({
					fee_details: [
						{ type: 'mercadopago_fee', amount: 10, fee_payer: 'collector' },
						{ type: 'financing_fee', amount: 99, fee_payer: 'payer' },
						{ type: 'other', amount: 0.5 }
					]
				})
			)
		);
		expect(r.ok && r.movement.providerFee).toBe('10.50');
		const onlyPayer = normalize(
			fetched(payment({ fee_details: [{ type: 'financing_fee', amount: 99, fee_payer: 'payer' }] }))
		);
		expect(onlyPayer.ok && onlyPayer.movement.providerFee).toBeUndefined();
	});
});

describe('direction', () => {
	const purchase = (collector_id: number) =>
		accountFund({
			operation_type: 'regular_payment',
			payment_type_id: 'credit_card',
			collector_id,
			payer: { id: 777, identification: { type: 'CUIT', number: '30111111119' } }
		});

	it('is out when another user collected, with no payer', () => {
		for (const p of [purchase(999), mpToMp({ collector_id: 999 })]) {
			const r = normalize(fetched(p), { accountUserId: '777' });
			if (!r.ok) throw new Error(r.reason);
			expect(r.movement.direction).toBe('out');
			expect(r.movement.payer).toBeUndefined();
		}
	});

	it('is in for our own collection', () => {
		const r = normalize(fetched(purchase(777)));
		expect(r.ok && r.movement.direction).toBe('in');
	});

	it('refuses to guess without accountUserId or collector_id', () => {
		for (const accountUserId of [undefined, '']) {
			expect(normalizeMercadoPago(fetched(purchase(777)), { accountUserId })).toMatchObject({
				ok: false,
				reason: 'account_user_id_not_configured'
			});
		}
		expect(normalize(fetched(accountFund({ collector_id: undefined })))).toMatchObject({
			ok: false,
			reason: 'missing_collector_id'
		});
	});
});

describe('list windows', () => {
	it('splits a long range into non-overlapping days, paginating each', async () => {
		const calls: string[] = [];
		const src = createMercadoPagoSource({
			accountUserId: '777',
			webhookSecret: 's',
			pageSize: 1,
			client: {
				getPayment: async () => null,
				searchPayments: async ({ from, to, offset = 0 }) => {
					calls.push(`${from.toISOString()} ${to.toISOString()} ${offset}`);
					return { results: [payment({ id: offset })], paging: { total: 2, offset, limit: 1 } };
				}
			}
		});
		let count = 0;
		const range = { from: new Date('2026-12-01T00:00:00Z'), to: new Date('2026-12-02T12:00:00Z') };
		for await (const item of src.list(range)) count += item ? 1 : 0;
		expect(count).toBe(4);
		expect(calls).toEqual([
			'2026-12-01T00:00:00.000Z 2026-12-01T23:59:59.999Z 0',
			'2026-12-01T00:00:00.000Z 2026-12-01T23:59:59.999Z 1',
			'2026-12-02T00:00:00.000Z 2026-12-02T12:00:00.000Z 0',
			'2026-12-02T00:00:00.000Z 2026-12-02T12:00:00.000Z 1'
		]);
	});
});

describe('signature', () => {
	const secret = 'test-secret';
	const now = Date.UTC(2026, 11, 1, 13, 0, 0);
	const ts = String(Math.floor(now / 1000));
	const sign = (dataId: string, requestId: string, t = ts) =>
		createHmac('sha256', secret)
			.update(buildManifest(dataId, requestId, t))
			.digest('hex');
	const base = { secret, dataId: '1234567890', xRequestId: 'req-1', now: () => now };

	it('builds the documented manifest', () => {
		expect(buildManifest('ABC123', 'r', '1')).toBe('id:abc123;request-id:r;ts:1;');
	});
	it('accepts a valid signature', () => {
		expect(
			verifyMercadoPagoSignature({
				...base,
				xSignature: `ts=${ts},v1=${sign('1234567890', 'req-1')}`
			})
		).toEqual({ ok: true });
	});
	it('rejects a tampered id, request id or hash', () => {
		const h = `ts=${ts},v1=${sign('1234567890', 'req-1')}`;
		expect(verifyMercadoPagoSignature({ ...base, dataId: '999', xSignature: h })).toEqual({
			ok: false,
			reason: 'signature_mismatch'
		});
		expect(verifyMercadoPagoSignature({ ...base, xRequestId: 'other', xSignature: h })).toEqual({
			ok: false,
			reason: 'signature_mismatch'
		});
		expect(
			verifyMercadoPagoSignature({ ...base, xSignature: `ts=${ts},v1=${'0'.repeat(64)}` })
		).toEqual({ ok: false, reason: 'signature_mismatch' });
	});
	it('rejects a wrong secret, a stale timestamp and malformed headers', () => {
		const h = `ts=${ts},v1=${sign('1234567890', 'req-1')}`;
		expect(verifyMercadoPagoSignature({ ...base, secret: 'nope', xSignature: h }).ok).toBe(false);
		expect(
			verifyMercadoPagoSignature({ ...base, now: () => now + 10 * 60_000, xSignature: h })
		).toEqual({ ok: false, reason: 'stale_timestamp' });
		expect(verifyMercadoPagoSignature({ ...base, xSignature: undefined })).toEqual({
			ok: false,
			reason: 'missing_signature'
		});
		expect(verifyMercadoPagoSignature({ ...base, xSignature: 'garbage' })).toEqual({
			ok: false,
			reason: 'malformed_signature'
		});
		expect(verifyMercadoPagoSignature({ ...base, xSignature: `ts=${ts}` })).toEqual({
			ok: false,
			reason: 'missing_hash'
		});
	});
});

describe('source capabilities', () => {
	const mk = (client: Parameters<typeof createMercadoPagoSource>[0]['client']) =>
		createMercadoPagoSource({
			accountUserId: '777',
			client,
			webhookSecret: 'test-secret',
			receivingAccount: 'A',
			pageSize: 2,
			now: () => Date.UTC(2026, 11, 1, 13)
		});

	it('authenticateNotification returns the signed id, not the body one', () => {
		const ts = String(Math.floor(Date.UTC(2026, 11, 1, 13) / 1000));
		const v1 = createHmac('sha256', 'test-secret')
			.update(buildManifest('555', 'r1', ts))
			.digest('hex');
		const src = mk({
			getPayment: async () => null,
			searchPayments: async () => ({ results: [], paging: { total: 0, offset: 0, limit: 2 } })
		});
		const ok = src.authenticateNotification({
			headers: { 'x-signature': `ts=${ts},v1=${v1}`, 'x-request-id': 'r1' },
			url: new URL('https://app.test/hook?data.id=555&type=payment'),
			body: { data: { id: '666' } }
		});
		expect(ok).toEqual({ ok: true, refs: ['555'] });
		const bad = src.authenticateNotification({
			headers: { 'x-signature': `ts=${ts},v1=${v1}`, 'x-request-id': 'r1' },
			url: new URL('https://app.test/hook?data.id=666&type=payment'),
			body: {}
		});
		expect(bad).toEqual({ ok: false, reason: 'signature_mismatch' });
	});

	it('fetchByRef marks the record as fetched; list paginates', async () => {
		const all = [1, 2, 3].map((id) => payment({ id }));
		const src = mk({
			getPayment: async (id) => (id === '1' ? all[0] : null),
			searchPayments: async ({ offset = 0 }) => ({
				results: all.slice(offset, offset + 2),
				paging: { total: 3, offset, limit: 2 }
			})
		});
		expect(await src.fetchByRef('1')).toEqual({ payment: all[0], provenance: 'fetched' });
		expect(await src.fetchByRef('9')).toBeNull();
		const ids: unknown[] = [];
		for await (const r of src.list({ from: new Date(0), to: new Date(1) })) ids.push(r.payment.id);
		expect(ids).toEqual([1, 2, 3]);
	});
});

describe('client', () => {
	const json = (status: number, body: unknown, headers: Record<string, string> = {}) =>
		new Response(JSON.stringify(body), { status, headers });

	it('sends the bearer token and queries by date_created ascending', async () => {
		const calls: { url: string; auth: string | null }[] = [];
		const client = createMercadoPagoClient({
			accessToken: 'tok',
			fetch: (async (url: string, init: RequestInit) => {
				calls.push({ url, auth: new Headers(init.headers).get('authorization') });
				return json(200, { results: [], paging: { total: 0, offset: 0, limit: 50 } });
			}) as unknown as typeof fetch
		});
		await client.searchPayments({
			from: new Date('2026-12-01T00:00:00Z'),
			to: new Date('2026-12-02T00:00:00Z')
		});
		const u = new URL(calls[0].url);
		expect(u.pathname).toBe('/v1/payments/search');
		expect(Object.fromEntries(u.searchParams)).toMatchObject({
			range: 'date_created',
			sort: 'date_created',
			criteria: 'asc',
			begin_date: '2026-12-01T00:00:00.000Z'
		});
		expect(calls[0].auth).toBe('Bearer tok');
	});

	it('backs off on 429 and waits once on error 2001', async () => {
		const sleeps: number[] = [];
		const responses = [
			json(429, {}),
			json(400, { message: 'dup', cause: [{ code: 2001 }] }),
			json(200, { results: [], paging: { total: 0, offset: 0, limit: 50 } })
		];
		const client = createMercadoPagoClient({
			accessToken: 't',
			sleep: async (ms) => void sleeps.push(ms),
			backoffMs: 10,
			duplicateSearchWaitMs: 99,
			fetch: (async () => responses.shift()!) as unknown as typeof fetch
		});
		await client.searchPayments({ from: new Date(0), to: new Date(1) });
		expect(sleeps).toEqual([10, 99]);
	});

	it('getPayment: 404 is null, other errors throw without leaking the token', async () => {
		const mkc = (res: Response) =>
			createMercadoPagoClient({
				accessToken: 'secret-token',
				fetch: (async () => res) as unknown as typeof fetch
			});
		expect(await mkc(json(404, {})).getPayment('1')).toBeNull();
		await expect(mkc(json(401, { message: 'bad' })).getPayment('1')).rejects.toBeInstanceOf(
			MercadoPagoApiError
		);
		await expect(mkc(json(401, { message: 'bad' })).getPayment('1')).rejects.not.toThrow(
			/secret-token/
		);
		await expect(mkc(json(200, {})).getPayment('1/../x')).rejects.toThrow('Invalid payment id');
	});
});
