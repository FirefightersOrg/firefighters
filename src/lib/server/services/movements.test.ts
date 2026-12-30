import { describe, expect, it, vi } from 'vitest';
import {
	allocateMovement,
	buenosAiresInstant,
	clearReview,
	confirmMovement,
	createManualMovement,
	dismissFailedIngestionEvent,
	disposeMovement,
	lookupSale,
	mapMovementError,
	readDrawAlerts,
	readFailedIngestionEvents,
	readInbox,
	readMovement,
	releaseAllocation,
	resolveClaims,
	setReportedCollector
} from './movements';

const id = '00000000-0000-4000-8000-000000000001';
const other = '00000000-0000-4000-8000-000000000002';
const all = [
	'movement.view',
	'movement.create',
	'movement.identify',
	'movement.confirm',
	'movement.reject'
];
const ctx = (permissions: readonly string[] | null = all) => ({
	requestId: 'req-213',
	permissions
});
const client = (data: unknown = null, error: unknown = null) =>
	({ rpc: vi.fn().mockResolvedValue({ data, error }) }) as never as {
		rpc: ReturnType<typeof vi.fn>;
	};

describe('movement services: permissions fail closed before any RPC', () => {
	it.each([
		[
			'readInbox',
			(c: never, x: ReturnType<typeof ctx>) => readInbox(c, id, 'pending', 1, x),
			'movement.view'
		],
		[
			'readMovement',
			(c: never, x: ReturnType<typeof ctx>) => readMovement(c, id, x),
			'movement.view'
		],
		[
			'lookupSale',
			(c: never, x: ReturnType<typeof ctx>) => lookupSale(c, id, '7', x),
			'movement.identify'
		],
		[
			'createManualMovement',
			(c: never, x: ReturnType<typeof ctx>) =>
				createManualMovement(c, { amount: '10', paidDate: '2026-12-01' }, x),
			'movement.create'
		],
		[
			'confirmMovement',
			(c: never, x: ReturnType<typeof ctx>) => confirmMovement(c, id, x),
			'movement.confirm'
		],
		[
			'disposeMovement',
			(c: never, x: ReturnType<typeof ctx>) =>
				disposeMovement(c, { movementId: id, kind: 'not_applicable', amount: '5', reason: 'x' }, x),
			'movement.reject'
		]
	])('%s needs %s', async (_name, run, permission) => {
		const c = client();
		await expect(run(c as never, ctx(all.filter((p) => p !== permission)))).rejects.toMatchObject({
			kind: 'permission'
		});
		await expect(run(c as never, ctx(null))).rejects.toMatchObject({ kind: 'internal' });
		expect(c.rpc).not.toHaveBeenCalled();
	});
});

describe('movement readers', () => {
	it('reads one inbox page with counts and the total', async () => {
		const rpc = vi
			.fn()
			.mockResolvedValueOnce({
				data: [{ movement_id: id, gross_amount: '1500.50', remainder: '0', total_count: 26 }],
				error: null
			})
			.mockResolvedValueOnce({ data: { pending: 26 }, error: null });
		const result = await readInbox({ rpc } as never, id, 'unidentified', 2, ctx());
		expect(rpc).toHaveBeenNthCalledWith(1, 'movement_inbox', {
			p_campaign_id: id,
			p_filter: 'unidentified',
			p_limit: 25,
			p_offset: 25,
			p_collector_id: null,
			p_bond_number: null,
			p_search: null,
			p_search_amount: null
		});
		expect(result.total).toBe(26);
		expect(result.items[0]).toMatchObject({ gross_amount: 1500.5, remainder: 0 });
		expect(result.counts).toEqual({ pending: 26 });
	});

	it('never hands the raw review reason to the page: Spanish, and generic when it reveals a payer link', async () => {
		const weak = 'Weak claim match: the payer is linked to a buyer of another collector';
		const rows = [
			{ movement_id: id, gross_amount: 1, remainder: 1, needs_review: true, review_reason: weak },
			{
				movement_id: other,
				gross_amount: 1,
				remainder: 1,
				needs_review: true,
				review_reason: 'Two claims for the same movement'
			}
		];
		const read = (permissions: string[]) =>
			readInbox(
				{
					rpc: vi
						.fn()
						.mockResolvedValueOnce({ data: rows.map((r) => ({ ...r })), error: null })
						.mockResolvedValueOnce({ data: {}, error: null })
				} as never,
				id,
				'review',
				1,
				ctx(permissions)
			);
		const operator = await read(['movement.view']);
		expect(operator.items.map((r) => r.review_reason)).toEqual([
			'Hay que revisarlo antes de confirmarlo.',
			'Dos cobradores avisaron esta misma transferencia.'
		]);
		const treasurer = await read(['movement.view', 'payer.view']);
		expect(treasurer.items[0].review_reason).toBe(
			'Coincidencia débil: la cuenta de quien paga está vinculada a un comprador de otro cobrador.'
		);
	});

	it('maps the detail review reason and the automatic release reasons the same way', async () => {
		const detail = () => ({
			movement: {
				gross_amount: '10',
				remainder: '0',
				needs_review: true,
				review_reason: 'Weak claim match: the payer is linked to a buyer of another collector'
			},
			allocations: [
				{ amount: '5', release_reason: 'Payer changed' },
				{ amount: '5', release_reason: 'Claim conflict' },
				{ amount: '5', release_reason: 'El cobrador se equivocó de bono' }
			],
			claims: []
		});
		const operator = await readMovement(client(detail()) as never, id, ctx(['movement.view']));
		expect(operator.movement.review_reason).toBe('Hay que revisarlo antes de confirmarlo.');
		expect(operator.allocations.map((a) => a.release_reason)).toEqual([
			'Liberada automáticamente para revisarla.',
			'Liberada porque otro aviso apunta a esta transferencia.',
			'El cobrador se equivocó de bono'
		]);
		const treasurer = await readMovement(
			client(detail()) as never,
			id,
			ctx(['movement.view', 'payer.view'])
		);
		expect(treasurer.allocations[0].release_reason).toBe(
			'Liberada porque cambió la cuenta de quien paga.'
		);
		expect(treasurer.movement.review_reason).toMatch(/^Coincidencia débil/);
	});

	it('looks a sale up by bond number and returns null when no sale covers it', async () => {
		const c = client(null);
		await expect(lookupSale(c as never, id, ' 77 ', ctx())).resolves.toBeNull();
		expect(c.rpc).toHaveBeenCalledWith('movement_sale_lookup', {
			p_campaign_id: id,
			p_bond_number: 77
		});
		await expect(lookupSale(c as never, id, 'abc', ctx())).rejects.toMatchObject({
			kind: 'validation'
		});
	});
});

describe('movement actions', () => {
	it('enters a manual transfer with its Buenos Aires instant, or date only without a time', async () => {
		const c = client({ movement_id: id, created: true, replay: false });
		await expect(
			createManualMovement(
				c as never,
				{ amount: '1500', paidDate: '2026-12-01', paidTime: '14:30', operationNumber: 'op-12 34' },
				ctx()
			)
		).resolves.toEqual({ movementId: id, created: true });
		expect(c.rpc).toHaveBeenCalledWith(
			'movement_create_manual',
			expect.objectContaining({
				p_gross_amount: 1500,
				p_paid_at: '2026-12-01T14:30:00-03:00',
				p_paid_at_precision: 'instant',
				p_method: 'transfer',
				p_operation_number: 'OP1234',
				p_request_id: 'req-213'
			})
		);
		await createManualMovement(c as never, { amount: '10', paidDate: '2026-12-01' }, ctx());
		expect(c.rpc).toHaveBeenLastCalledWith(
			'movement_create_manual',
			expect.objectContaining({
				p_paid_at: buenosAiresInstant('2026-12-01'),
				p_paid_at_precision: 'date_only',
				p_operation_number: null
			})
		);
	});

	it('reads amounts in Argentine format, in exact cents', async () => {
		const c = client({ movement_id: id, created: true, replay: false });
		for (const [typed, sent] of [
			['60.000', 60000],
			['19,99', 19.99],
			['1.234,50', 1234.5],
			['19.99', 19.99],
			['$ 1.10', 1.1]
		] as const) {
			await createManualMovement(c as never, { amount: typed, paidDate: '2026-12-01' }, ctx());
			expect(c.rpc).toHaveBeenLastCalledWith(
				'movement_create_manual',
				expect.objectContaining({ p_gross_amount: sent })
			);
		}
	});

	it('says when the operation number already existed instead of creating another', async () => {
		const c = client({ movement_id: id, created: false, replay: false });
		await expect(
			createManualMovement(c as never, { amount: '10', paidDate: '2026-12-01' }, ctx())
		).resolves.toEqual({ movementId: id, created: false });
	});

	it('refuses a future payment, a zero amount and three decimals without a write', async () => {
		const c = client();
		for (const input of [
			{ amount: '10', paidDate: '2999-01-01' },
			{ amount: '0', paidDate: '2026-12-01' },
			{ amount: '1,005', paidDate: '2026-12-01' },
			{ amount: '1,234.56', paidDate: '2026-12-01' },
			{ amount: '10000000000', paidDate: '2026-12-01' }
		])
			await expect(createManualMovement(c as never, input, ctx())).rejects.toMatchObject({
				kind: 'validation'
			});
		expect(c.rpc).not.toHaveBeenCalled();
	});

	it('serializes allocations, confirmation, release, review and conflict resolution', async () => {
		const c = client({ status: 'confirmed', payment_ids: [other] });
		await allocateMovement(
			c as never,
			{ movementId: id, saleId: other, items: [{ installmentId: other, amount: '20.5' }] },
			ctx()
		);
		expect(c.rpc).toHaveBeenLastCalledWith('movement_allocate', {
			p_movement_id: id,
			p_sale_id: other,
			p_items: [{ installment_id: other, amount: 20.5 }],
			p_request_id: 'req-213'
		});
		await expect(confirmMovement(c as never, id, ctx())).resolves.toEqual({
			status: 'confirmed',
			paymentIds: [other]
		});
		await releaseAllocation(c as never, { allocationId: other, reason: ' Otro bono ' }, ctx());
		expect(c.rpc).toHaveBeenLastCalledWith('movement_allocation_release', {
			p_allocation_id: other,
			p_reason: 'Otro bono',
			p_request_id: 'req-213'
		});
		await clearReview(c as never, { movementId: id, reason: 'Revisado' }, ctx());
		await resolveClaims(c as never, { movementId: id, claimId: null, reason: 'Ninguno' }, ctx());
		expect(c.rpc).toHaveBeenLastCalledWith('movement_claim_resolve', {
			p_movement_id: id,
			p_claim_id: null,
			p_reason: 'Ninguno',
			p_request_id: 'req-213'
		});
	});

	it('rejects duplicate installments and a return without its reference', async () => {
		const c = client();
		await expect(
			allocateMovement(
				c as never,
				{
					movementId: id,
					saleId: other,
					items: [
						{ installmentId: other, amount: '1' },
						{ installmentId: other, amount: '2' }
					]
				},
				ctx()
			)
		).rejects.toMatchObject({ kind: 'validation' });
		await expect(
			disposeMovement(
				c as never,
				{ movementId: id, kind: 'return', amount: '5', reason: 'x' },
				ctx()
			)
		).rejects.toMatchObject({ kind: 'validation' });
		expect(c.rpc).not.toHaveBeenCalled();
	});
});

describe('mapMovementError', () => {
	it.each([
		['42501', 'permission denied', 'permission', /permiso/],
		['P0002', 'movement not found', 'not_found', /No se encontró el movimiento/],
		['P0002', 'allocation not found', 'not_found', /No se encontró la asignación/],
		['P0002', 'sale 0000 not found', 'not_found', /No se encontró la venta/],
		['P0002', 'claim not found for this movement', 'not_found', /aviso del cobrador/],
		['P0002', 'campaign not found', 'not_found', /No se encontró la campaña/],
		['22023', 'invalid sale', 'validation', /no admite asignaciones/],
		['22023', 'something new', 'validation', /Algún dato no es válido/],
		['22023', 'movement cannot be confirmed', 'validation', /no se puede confirmar/],
		['22023', 'invalid installment or amount exceeds open balance', 'validation', /supera/],
		['23514', 'allocation exceeds movement', 'validation', /superan el importe/],
		// SAN-221
		['22023', 'invalid operation number', 'validation', /hasta 60 caracteres/],
		[
			'22023',
			'source reference reused with different content',
			'validation',
			/ya se hizo con otros datos/
		],
		['22023', 'disposition exceeds the remainder', 'validation', /queda sin asignar/],
		['55000', 'movement campaign is in use', 'conflict', /no se puede quitar/],
		['55000', 'movement has open claims', 'conflict', /reclamos de cobradores/],
		[
			'55000',
			'confirmed cash requires an audited correction',
			'conflict',
			/se corrige desde el pago/
		],
		['40P01', 'deadlock detected', 'conflict', /Volver a cargar/],
		['XX000', 'boom', 'internal', /.+/]
	])('%s %s', (code, message, kind, text) => {
		expect(mapMovementError({ code, message })).toMatchObject({
			kind,
			message: expect.stringMatching(text)
		});
	});
});

describe('readDrawAlerts (S1-14)', () => {
	it('reads with movement.view or report.view_operational, and maps the numbers', async () => {
		const c = client({
			before_cutoff: [
				{
					draw_id: other,
					name: 'Diciembre',
					draw_date: '2026-12-20',
					payment_cutoff_at: '2026-12-18T23:59:59-03:00',
					movements: 3,
					amount: '175000.00',
					cash_movements: 1,
					cash_amount: '10000.00'
				}
			],
			pending_sale: { movements: 1, sales: 1, amount: '25.50', oldest_registered_at: null }
		});
		const result = await readDrawAlerts(c as never, id, {
			permissions: ['report.view_operational']
		});
		expect(c.rpc).toHaveBeenCalledWith('movement_draw_alerts', { p_campaign_id: id });
		expect(result).toEqual({
			beforeCutoff: [
				{
					drawId: other,
					name: 'Diciembre',
					drawDate: '2026-12-20',
					paymentCutoffAt: '2026-12-18T23:59:59-03:00',
					movements: 3,
					amount: 175000,
					cashMovements: 1,
					cashAmount: 10000
				}
			],
			pendingSale: { movements: 1, sales: 1, amount: 25.5, oldestRegisteredAt: null }
		});
		await expect(
			readDrawAlerts(client() as never, id, { permissions: ['movement.view'] })
		).resolves.toEqual({
			beforeCutoff: [],
			pendingSale: { movements: 0, sales: 0, amount: 0, oldestRegisteredAt: null }
		});
	});
	it('fails closed before any RPC', async () => {
		const c = client();
		await expect(
			readDrawAlerts(c as never, id, { permissions: ['draw.view'] })
		).rejects.toMatchObject({
			kind: 'permission'
		});
		await expect(readDrawAlerts(c as never, id, { permissions: null })).rejects.toMatchObject({
			kind: 'internal'
		});
		await expect(
			readDrawAlerts(c as never, 'x', { permissions: ['movement.view'] })
		).rejects.toMatchObject({
			kind: 'validation'
		});
		expect(c.rpc).not.toHaveBeenCalled();
	});
});

describe('SAN-229: failed ingestion events', () => {
	const admin = ['ingestion.view', 'movement.identify'];
	const uuidReq = '00000000-0000-4000-8000-0000000000aa';
	it('the reader returns the events and the total of failed ones', async () => {
		const c = client([
			{
				event_id: id,
				source: 'email',
				received_at: '2026-12-10T15:00:00Z',
				error: 'unsupported currency',
				gross_amount: '100.50',
				operation_number: null,
				total_count: 61
			}
		]);
		const r = await readFailedIngestionEvents(c as never, { permissions: admin });
		expect(r.total).toBe(61);
		expect(r.events).toHaveLength(1);
		expect(r.events[0].grossAmount).toBe(100.5);
		expect(c.rpc).toHaveBeenCalledWith('ingestion_events_failed', { p_limit: 50 });
		expect(await readFailedIngestionEvents(client([]) as never, { permissions: admin })).toEqual({
			events: [],
			total: 0
		});
	});
	it('the dismissal calls the RPC with the trimmed reason and the request id', async () => {
		const c = client({ dismissed: true });
		await dismissFailedIngestionEvent(
			c as never,
			{ eventId: id, reason: '  no se arregla  ' },
			{ permissions: admin, requestId: uuidReq }
		);
		expect(c.rpc).toHaveBeenCalledWith('ingestion_event_dismiss', {
			p_event_id: id,
			p_reason: 'no se arregla',
			p_request_id: uuidReq
		});
	});
	it.each([
		['no permission', ['ingestion.view'], uuidReq, 'x', 'No hay permiso para esta acción.'],
		['null permissions', null, uuidReq, 'x', 'Algo salió mal'],
		['no request id', admin, '  ', 'x', 'Falta identificar la solicitud.'],
		['blank reason', admin, uuidReq, '   ', 'Escribir el motivo.'],
		['long reason', admin, uuidReq, 'x'.repeat(501), 'Escribir el motivo.']
	])('refuses before the RPC: %s', async (_n, permissions, requestId, reason, message) => {
		const c = client({});
		await expect(
			dismissFailedIngestionEvent(c as never, { eventId: id, reason }, { permissions, requestId })
		).rejects.toThrow(message);
		expect(c.rpc).not.toHaveBeenCalled();
	});
	it('maps the database refusals to Spanish', () => {
		expect(
			mapMovementError({ code: '55000', message: 'only a failed ingestion event can be dismissed' })
				.message
		).toMatch(/ya no figura como fallido/);
		expect(mapMovementError({ code: 'P0002', message: 'ingestion event not found' }).message).toBe(
			'No se encontró el ingreso.'
		);
	});
});

describe('SAN-254: inbox filters and the collector who reported a movement', () => {
	const inboxClient = () =>
		vi
			.fn()
			.mockResolvedValueOnce({ data: [], error: null })
			.mockResolvedValueOnce({ data: { pending: 0 }, error: null });

	it('hands the filters to the list and to its counts; a search that reads as an amount also matches it', async () => {
		const rpc = inboxClient();
		await readInbox({ rpc } as never, id, 'pending', 1, ctx(), {
			collectorId: other,
			bondNumber: 12,
			q: ' 1.234,50 '
		});
		const filters = {
			p_collector_id: other,
			p_bond_number: 12,
			p_search: '1.234,50',
			p_search_amount: 1234.5
		};
		expect(rpc).toHaveBeenNthCalledWith(1, 'movement_inbox', expect.objectContaining(filters));
		expect(rpc).toHaveBeenNthCalledWith(2, 'movement_inbox_counts', {
			p_campaign_id: id,
			...filters
		});
	});

	it('searches text that is not an amount only as text', async () => {
		const rpc = inboxClient();
		await readInbox({ rpc } as never, id, 'pending', 1, ctx(), { q: 'OP-884' });
		expect(rpc).toHaveBeenNthCalledWith(
			1,
			'movement_inbox',
			expect.objectContaining({ p_search: 'OP-884', p_search_amount: null })
		);
	});

	it('refuses malformed filters before any RPC', async () => {
		for (const search of [{ collectorId: 'x' }, { bondNumber: -1 }, { q: 'x'.repeat(201) }]) {
			const rpc = vi.fn();
			await expect(
				readInbox({ rpc } as never, id, 'pending', 1, ctx(), search)
			).rejects.toMatchObject({
				kind: 'validation'
			});
			expect(rpc).not.toHaveBeenCalled();
		}
	});

	it('records the collector who reported a manual transfer after creating it', async () => {
		const c = client({ movement_id: id, created: true, replay: false });
		await createManualMovement(
			c as never,
			{ amount: '10', paidDate: '2026-12-01', reportedCollectorId: other },
			ctx()
		);
		expect(c.rpc).toHaveBeenLastCalledWith('movement_set_reported_collector', {
			p_movement_id: id,
			p_collector_id: other,
			p_request_id: 'req-213'
		});
		const plain = client({ movement_id: id, created: true, replay: false });
		await createManualMovement(
			plain as never,
			{ amount: '10', paidDate: '2026-12-01', reportedCollectorId: '' },
			ctx()
		);
		expect(plain.rpc).toHaveBeenCalledTimes(1);
	});

	it('does not overwrite the report of a movement whose operation number already existed', async () => {
		const c = client({ movement_id: id, created: false, replay: false });
		await expect(
			createManualMovement(
				c as never,
				{
					amount: '10',
					paidDate: '2026-12-01',
					operationNumber: 'OP1',
					reportedCollectorId: other
				},
				ctx()
			)
		).resolves.toEqual({ movementId: id, created: false });
		expect(c.rpc).toHaveBeenCalledTimes(1);
		const replay = client({ movement_id: id, created: false, replay: true });
		await createManualMovement(
			replay as never,
			{ amount: '10', paidDate: '2026-12-01', reportedCollectorId: other },
			ctx()
		);
		expect(replay.rpc).toHaveBeenLastCalledWith(
			'movement_set_reported_collector',
			expect.anything()
		);
	});

	it('sets or clears it with movement.create or movement.identify, never with movement.view only', async () => {
		for (const permissions of [['movement.create'], ['movement.identify']]) {
			const c = client(true);
			await expect(
				setReportedCollector(c as never, { movementId: id, collectorId: null }, ctx(permissions))
			).resolves.toBe(true);
			expect(c.rpc).toHaveBeenCalledWith('movement_set_reported_collector', {
				p_movement_id: id,
				p_collector_id: null,
				p_request_id: 'req-213'
			});
		}
		const c = client(true);
		await expect(
			setReportedCollector(
				c as never,
				{ movementId: id, collectorId: other },
				ctx(['movement.view'])
			)
		).rejects.toMatchObject({ kind: 'permission' });
		await expect(
			setReportedCollector(c as never, { movementId: id, collectorId: 'x' }, ctx())
		).rejects.toMatchObject({ kind: 'validation' });
		expect(c.rpc).not.toHaveBeenCalled();
	});

	it('says in Spanish when the collector does not exist', () => {
		expect(mapMovementError({ code: 'P0002', message: 'collector not found' }).message).toBe(
			'Ese cobrador no existe.'
		);
	});
});
