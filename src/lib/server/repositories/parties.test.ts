import { describe, expect, it, vi } from 'vitest';
import type { SupabaseClient } from '@supabase/supabase-js';
import { findBuyersByIdentification, listBuyers, mapBuyerRow, type BuyerRow } from './parties';

function mockClient(rows: unknown[] = []) {
	const builder = {
		select: vi.fn(),
		or: vi.fn(),
		neq: vi.fn(),
		limit: vi.fn(),
		overrideTypes: vi.fn()
	};
	builder.select.mockReturnValue(builder);
	builder.or.mockReturnValue(builder);
	builder.neq.mockReturnValue(builder);
	builder.limit.mockReturnValue(builder);
	builder.overrideTypes.mockResolvedValue({ data: rows, error: null });
	const from = vi.fn().mockReturnValue(builder);
	return { client: { from } as unknown as SupabaseClient, from, builder };
}

describe('findBuyersByIdentification', () => {
	it('compares the stored columns with the normalised values', async () => {
		const { client, from, builder } = mockClient();
		await findBuyersByIdentification(client, {
			documentNumber: '30.111.222',
			taxId: '30-11122233-4'
		});
		expect(from).toHaveBeenCalledWith('buyers');
		expect(builder.or).toHaveBeenCalledWith('document_number.eq.30111222,tax_id.eq.30111222334');
	});

	it('excludes the buyer being edited', async () => {
		const { client, builder } = mockClient();
		await findBuyersByIdentification(client, { documentNumber: '1.234', excludeId: 'buyer-1' });
		expect(builder.neq).toHaveBeenCalledWith('id', 'buyer-1');
	});

	it('does not query when there is nothing to compare', async () => {
		const { client, from } = mockClient();
		const result = await findBuyersByIdentification(client, {
			documentNumber: 'S/N',
			taxId: null
		});
		expect(result).toEqual({ data: [], error: null });
		expect(from).not.toHaveBeenCalled();
	});
});

describe('findBuyersByIdentification with letters', () => {
	it('keeps upper-case letters, so a passport is compared as stored', async () => {
		const { client, builder } = mockClient();
		await findBuyersByIdentification(client, { documentNumber: 'aaa 123-456' });
		expect(builder.or).toHaveBeenCalledWith('document_number.eq.AAA123456');
	});
});

describe('mapBuyerRow', () => {
	const row = {
		id: 'b1',
		type: 'individual',
		first_name: 'A',
		last_name: 'B',
		business_name: null,
		document_number: '30111222',
		tax_id: '30111222334',
		phone: null,
		address: null,
		usual_collector_id: null,
		notes: null,
		created_by: 'u',
		created_at: '2026-01-01T00:00:00Z',
		updated_at: '2026-01-01T00:00:00Z'
	} as BuyerRow;

	it('formats the stored document and tax id when returning the buyer', () => {
		const buyer = mapBuyerRow(row);
		expect(buyer.documentNumber).toBe('30.111.222');
		expect(buyer.taxId).toBe('30-11122233-4');
	});

	it('returns other values as stored and keeps null', () => {
		const buyer = mapBuyerRow({ ...row, document_number: 'AAA123456', tax_id: null });
		expect(buyer.documentNumber).toBe('AAA123456');
		expect(buyer.taxId).toBeNull();
	});
});

describe('listBuyers search', () => {
	it('searches identifications by their normalised word', async () => {
		const builder = {
			select: vi.fn(),
			eq: vi.fn(),
			or: vi.fn(),
			order: vi.fn(),
			range: vi.fn(),
			overrideTypes: vi.fn()
		};
		for (const k of ['select', 'eq', 'or', 'order', 'range'] as const)
			builder[k].mockReturnValue(builder);
		builder.overrideTypes.mockResolvedValue({ data: [], error: null, count: 0 });
		const client = { from: vi.fn().mockReturnValue(builder) } as unknown as SupabaseClient;
		await listBuyers(client, { search: '30.111.222' });
		expect(builder.or).toHaveBeenCalledWith(
			expect.stringContaining('document_number.ilike.*30111222*,tax_id.ilike.*30111222*')
		);
		expect(builder.or).toHaveBeenCalledWith(
			expect.stringContaining('last_name.ilike.*30.111.222*')
		);
	});
});

describe('listBuyers search by letters', () => {
	it('searches a letters-only word in the identification columns', async () => {
		const builder = {
			select: vi.fn(),
			eq: vi.fn(),
			or: vi.fn(),
			order: vi.fn(),
			range: vi.fn(),
			overrideTypes: vi.fn()
		};
		for (const k of ['select', 'eq', 'or', 'order', 'range'] as const)
			builder[k].mockReturnValue(builder);
		builder.overrideTypes.mockResolvedValue({ data: [], error: null, count: 0 });
		const client = { from: vi.fn().mockReturnValue(builder) } as unknown as SupabaseClient;
		await listBuyers(client, { search: 'aab 123456' });
		expect(builder.or).toHaveBeenCalledWith(
			expect.stringContaining('document_number.ilike.*AAB*,tax_id.ilike.*AAB*')
		);
		expect(builder.or).toHaveBeenCalledWith(
			expect.stringContaining('document_number.ilike.*123456*,tax_id.ilike.*123456*')
		);
	});
});
