import { createHmac } from 'node:crypto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { POST } from './+server';

const { env, rpc, createAdmin } = vi.hoisted(() => ({
	env: {} as Record<string, string | undefined>,
	rpc: vi.fn(),
	createAdmin: vi.fn()
}));
vi.mock('$env/dynamic/private', () => ({ env }));
vi.mock('$lib/server/supabase/admin', () => ({ createSupabaseAdminClient: createAdmin }));

const SECRET = 'test-webhook-secret';
const REQUEST_ID = 'req-1';
const ACCOUNT = '1000';
const fetchMock = vi.fn();
let logs: Record<string, unknown>[] = [];

const nowTs = () => String(Math.floor(Date.now() / 1000));

function sign(dataId: string, ts: string, secret = SECRET) {
	const manifest = `id:${dataId};request-id:${REQUEST_ID};ts:${ts};`;
	return `ts=${ts},v1=${createHmac('sha256', secret).update(manifest).digest('hex')}`;
}

function event({
	dataId = '123',
	type = 'payment',
	ts = nowTs(),
	signature = sign(dataId, ts) as string | null,
	body = JSON.stringify({ type, action: 'payment.created', data: { id: dataId } })
} = {}) {
	const url = new URL(`http://localhost/api/webhooks/mercadopago?data.id=${dataId}&type=${type}`);
	const headers: Record<string, string> = {
		'content-type': 'application/json',
		'x-request-id': REQUEST_ID,
		'user-agent': 'MercadoPago WebHook',
		authorization: 'Bearer must-not-be-logged'
	};
	if (signature !== null) headers['x-signature'] = signature;
	return {
		url,
		request: new Request(url, { method: 'POST', headers, body })
	} as unknown as Parameters<typeof POST>[0];
}

function payment(overrides: Record<string, unknown> = {}) {
	return {
		id: 123,
		status: 'approved',
		operation_type: 'money_transfer',
		transaction_amount: 10,
		currency_id: 'ARS',
		date_approved: '2026-12-22T10:00:00.000-03:00',
		collector_id: Number(ACCOUNT),
		...overrides
	};
}

function ingestMode() {
	Object.assign(env, {
		MP_WEBHOOK_MODE: 'ingest',
		MP_ACCESS_TOKEN: 'test-token',
		MP_ACCOUNT_USER_ID: ACCOUNT
	});
}

beforeEach(() => {
	for (const key of Object.keys(env)) delete env[key];
	env.MP_WEBHOOK_SECRET = SECRET;
	logs = [];
	const capture = (line: string) => void logs.push(JSON.parse(line));
	vi.spyOn(console, 'log').mockImplementation(capture);
	vi.spyOn(console, 'warn').mockImplementation(capture);
	vi.spyOn(console, 'error').mockImplementation(capture);
	createAdmin.mockReset().mockReturnValue({ rpc });
	rpc.mockReset().mockResolvedValue({
		data: { movement_id: 'm', event_id: 'e', created: true, replay: false },
		error: null
	});
	fetchMock.mockReset().mockImplementation(async () => Response.json(payment()));
	vi.stubGlobal('fetch', fetchMock);
});
afterEach(() => {
	vi.restoreAllMocks();
	vi.unstubAllGlobals();
});

describe('POST /api/webhooks/mercadopago', () => {
	it('observe (default): logs one line and touches neither the database nor the API', async () => {
		const ts = nowTs();
		const response = await POST(event({ ts }));
		expect(response.status).toBe(200);
		expect(logs).toEqual([
			expect.objectContaining({
				event: 'mp_webhook',
				outcome: 'observed',
				topic: 'payment',
				action: 'payment.created',
				dataId: '123',
				requestId: REQUEST_ID,
				signatureTs: ts,
				userAgent: 'MercadoPago WebHook'
			})
		]);
		expect(logs[0].lagSeconds).toEqual(expect.any(Number));
		expect(JSON.stringify(logs)).not.toContain('must-not-be-logged');
		expect(fetchMock).not.toHaveBeenCalled();
		expect(createAdmin).not.toHaveBeenCalled();
	});

	it('treats an unknown mode as observe', async () => {
		ingestMode();
		env.MP_WEBHOOK_MODE = 'Ingest ';
		expect((await POST(event())).status).toBe(200);
		expect(logs[0].outcome).toBe('observed');
		expect(createAdmin).not.toHaveBeenCalled();
	});

	it('observe: also records signed notifications of other topics', async () => {
		expect((await POST(event({ type: 'merchant_order' }))).status).toBe(200);
		expect(logs[0]).toMatchObject({ outcome: 'observed', topic: 'merchant_order' });
	});

	it.each([
		['missing_signature', null],
		['signature_mismatch', sign('123', nowTs(), 'other-secret')],
		['malformed_signature', 'v1=abc'],
		['stale_timestamp', sign('123', '1000000000')]
	])('answers 401 on %s', async (reason, signature) => {
		ingestMode();
		const response = await POST(event({ signature }));
		expect(response.status).toBe(401);
		expect(logs[0]).toMatchObject({ outcome: 'bad_signature', reason });
		expect(JSON.stringify(logs)).not.toContain(SECRET);
		expect(fetchMock).not.toHaveBeenCalled();
		expect(createAdmin).not.toHaveBeenCalled();
	});

	it('truncates retry headers of unsigned requests before logging them', async () => {
		const unsigned = async (extra: Record<string, string>) => {
			const { url } = event() as unknown as { url: URL };
			const headers = { 'content-type': 'application/json', ...extra };
			const response = await POST({
				url,
				request: new Request(url, { method: 'POST', headers, body: '{}' })
			} as unknown as Parameters<typeof POST>[0]);
			expect(response.status).toBe(401);
			return logs.at(-1)?.attemptHeaders as Record<string, string>;
		};
		expect((await unsigned({ 'x-retry': 'r'.repeat(5000) }))['x-retry']).toHaveLength(200);
		const many = Object.fromEntries(
			Array.from({ length: 10 }, (_, i) => [`x-attempt-${i}`, String(i)])
		);
		expect(Object.keys(await unsigned(many))).toHaveLength(5);
	});

	it('answers 503 without the webhook secret', async () => {
		delete env.MP_WEBHOOK_SECRET;
		expect((await POST(event())).status).toBe(503);
		expect(logs[0]).toMatchObject({ outcome: 'not_configured', dataId: '123' });
	});

	it('answers 503 in ingest mode without the token or the account id', async () => {
		env.MP_WEBHOOK_MODE = 'ingest';
		expect((await POST(event())).status).toBe(503);
		expect(logs[0].missing).toEqual(['MP_ACCESS_TOKEN', 'MP_ACCOUNT_USER_ID']);
		expect(fetchMock).not.toHaveBeenCalled();
	});

	it('answers 413 to an oversize body', async () => {
		const response = await POST(event({ body: 'x'.repeat(64 * 1024 + 1) }));
		expect(response.status).toBe(413);
		expect(logs[0].outcome).toBe('too_large');
	});

	it('ingest: fetches the signed id and ingests it as provider confirmed', async () => {
		ingestMode();
		const response = await POST(event());
		expect(response.status).toBe(200);
		expect(fetchMock).toHaveBeenCalledExactlyOnceWith(
			'https://api.mercadopago.com/v1/payments/123',
			expect.anything()
		);
		expect(rpc).toHaveBeenCalledExactlyOnceWith(
			'movement_ingest',
			expect.objectContaining({
				p_source: 'mercadopago',
				p_source_ref: '123',
				p_verification: 'provider_confirmed'
			})
		);
		expect(logs[0]).toMatchObject({ outcome: 'inserted', dataId: '123' });
	});

	it('ingest: a duplicate is a success', async () => {
		ingestMode();
		rpc.mockResolvedValue({
			data: { movement_id: 'm', event_id: 'e', created: false, replay: true },
			error: null
		});
		expect((await POST(event())).status).toBe(200);
		expect(logs[0].outcome).toBe('duplicate');
	});

	it.each([
		['status_pending', () => Response.json(payment({ status: 'pending' }))],
		['not_found', () => new Response(null, { status: 404 })]
	])('ingest: skips %s with a 200', async (reason, answer) => {
		ingestMode();
		fetchMock.mockImplementation(async () => answer());
		expect((await POST(event())).status).toBe(200);
		expect(logs[0]).toMatchObject({ outcome: 'skipped', reason });
		expect(rpc).not.toHaveBeenCalled();
	});

	it('ingest: answers 500 on a transient fetch error so Mercado Pago retries', async () => {
		ingestMode();
		fetchMock.mockImplementation(async () => new Response(null, { status: 502 }));
		expect((await POST(event())).status).toBe(500);
		expect(logs[0]).toMatchObject({ outcome: 'error', status: 502 });
		expect(rpc).not.toHaveBeenCalled();
	});

	it.each([
		['08006', 500],
		['22023', 200]
	])('ingest: answers database error %s with %i', async (code, status) => {
		ingestMode();
		rpc.mockResolvedValue({ data: null, error: { message: 'boom', code } });
		expect((await POST(event())).status).toBe(status);
	});

	it('ingest: ignores other topics', async () => {
		ingestMode();
		expect((await POST(event({ type: 'merchant_order' }))).status).toBe(200);
		expect(logs[0]).toMatchObject({ outcome: 'ignored', reason: 'unsupported_topic' });
		expect(fetchMock).not.toHaveBeenCalled();
		expect(createAdmin).not.toHaveBeenCalled();
	});
});
