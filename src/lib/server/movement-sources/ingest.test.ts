import { describe, expect, it, vi } from 'vitest';
import { IngestError, ingestFromSource, toIngestArgs, type RpcClient } from './ingest';
import { createMovementSource, isRegisteredSource } from './registry';
import type { MovementSource, NormalizedMovement } from './types';

const movement: NormalizedMovement = {
	sourceRef: '42',
	grossAmount: '100.00',
	currency: 'ARS',
	paidAt: '2026-12-01T10:00:00-03:00',
	paidAtPrecision: 'instant',
	direction: 'in',
	operationNumber: 'OP1',
	receivingAccount: 'ACC',
	providerFee: '1.00',
	concept: 'hola',
	payer: { holderName: 'Ana', taxId: '27222222223', cbu: null, alias: 'ana.mp' },
	raw: { id: 42 },
	verification: 'provider_confirmed',
	verificationResult: { check: 'x' }
};
const source: MovementSource<number> = {
	id: 'mercadopago',
	maxVerification: 'provider_confirmed',
	normalize: (n) => (n > 0 ? { ok: true, movement } : { ok: false, reason: 'nope', raw: n })
};
const fakeClient = (
	data: unknown = {
		movement_id: 'm',
		event_id: 'e',
		created: true,
		replay: false,
		needs_review: false
	},
	error: { message: string } | null = null
) => {
	const rpc = vi.fn(async () => ({ data, error }));
	return { rpc, client: { rpc } as unknown as RpcClient };
};

describe('ingestFromSource', () => {
	it('maps the movement to movement_ingest args, payer inside the payload', async () => {
		const { rpc, client } = fakeClient();
		const out = await ingestFromSource(source, 1, { client, requestId: 'req-1' });
		expect(out.status).toBe('ingested');
		expect(rpc).toHaveBeenCalledWith('movement_ingest', {
			p_source: 'mercadopago',
			p_source_ref: '42',
			p_gross_amount: '100.00',
			p_currency: 'ARS',
			p_paid_at: '2026-12-01T10:00:00-03:00',
			p_paid_at_precision: 'instant',
			p_direction: 'in',
			p_operation_number: 'OP1',
			p_receiving_account: 'ACC',
			p_provider_fee: '1.00',
			p_concept: 'hola',
			p_payload: {
				id: 42,
				payer: { tax_id: '27222222223', cbu: null, alias: 'ana.mp', holder_name: 'Ana' }
			},
			p_verification_result: { check: 'x' },
			p_verification: 'provider_confirmed',
			p_method: 'transfer',
			p_collector_id: null,
			p_created_by: null,
			p_request_id: 'req-1'
		});
	});

	it('never sends buyer/sale/collector/campaign data and drops a stray raw payer without payer data', () => {
		const args = toIngestArgs(
			{ ...movement, payer: undefined, raw: { payer: { x: 1 } } },
			{ requestId: 'r' },
			'mercadopago'
		);
		expect(args.p_payload).toEqual({});
		expect(args.p_collector_id).toBeNull();
		expect(Object.keys(args).some((k) => /sale|campaign|buyer|status/.test(k))).toBe(false);
	});

	it('does not call the DB when normalize fails', async () => {
		const { rpc, client } = fakeClient();
		expect(await ingestFromSource(source, 0, { client, requestId: 'r' })).toEqual({
			status: 'skipped',
			reason: 'nope'
		});
		expect(rpc).not.toHaveBeenCalled();
	});

	it('throws IngestError on a database error', async () => {
		const { client } = fakeClient(null, { message: 'boom' });
		await expect(ingestFromSource(source, 1, { client, requestId: 'r' })).rejects.toBeInstanceOf(
			IngestError
		);
	});
});

describe('registry', () => {
	it('creates the registered source and rejects unknown ids', () => {
		const s = createMovementSource('mercadopago', {
			client: {
				getPayment: async () => null,
				searchPayments: async () => ({ results: [], paging: { total: 0, offset: 0, limit: 1 } })
			},
			webhookSecret: 's',
			accountUserId: '777'
		});
		expect(s.id).toBe('mercadopago');
		expect(isRegisteredSource('email')).toBe(false);
		expect(() => createMovementSource('email' as never, {} as never)).toThrow(
			'Unknown movement source'
		);
	});
});
