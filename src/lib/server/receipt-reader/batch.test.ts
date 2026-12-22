import { describe, expect, it } from 'vitest';
import { readReceipts } from './batch';
import { checkReceiptFile, MAX_RECEIPT_BYTES } from './file-guard';
import { extraction } from './fixtures';
import { createReceiptReader } from './registry';
import { emptyExtraction } from './schema';
import type { ReceiptReader } from './types';

const file = (first = 1, mediaType = 'image/png') => ({
	bytes: new Uint8Array([first]),
	mediaType
});

describe('checkReceiptFile', () => {
	it('accepts an allowed file up to the limit', () => {
		const bytes = new Uint8Array(MAX_RECEIPT_BYTES);
		expect(checkReceiptFile({ bytes, mediaType: 'application/pdf' }).ok).toBe(true);
	});

	it.each([
		['unsupported_media_type', new Uint8Array(1), 'image/gif'],
		['empty_file', new Uint8Array(0), 'image/png'],
		['file_too_large', new Uint8Array(MAX_RECEIPT_BYTES + 1), 'image/png']
	])('%s', (error, bytes, mediaType) => {
		expect(checkReceiptFile({ bytes, mediaType })).toEqual({ ok: false, error });
	});
});

describe('registry', () => {
	it('defaults to the null reader, which returns all null', async () => {
		for (const id of [undefined, '', 'null']) expect(createReceiptReader(id).id).toBe('null');
		const result = await createReceiptReader().read({
			bytes: new Uint8Array(1),
			mediaType: 'image/png'
		});
		expect(result).toEqual({ extraction: emptyExtraction(), warnings: [] });
	});

	it('refuses an unknown id', () => {
		expect(() => createReceiptReader('toString')).toThrow('Unknown receipt reader');
	});
});

describe('readReceipts', () => {
	it('keeps input order, limits concurrency and isolates failures', async () => {
		let running = 0;
		let peak = 0;
		const reader: ReceiptReader = {
			id: 'fake',
			async read({ bytes }) {
				peak = Math.max(peak, ++running);
				// Later files finish first.
				await new Promise((resolve) => setTimeout(resolve, 10 - bytes[0]));
				running--;
				if (bytes[0] === 2) throw new Error('boom');
				return { extraction: extraction({ amount: String(bytes[0]) }), warnings: [] };
			}
		};
		const results = await readReceipts(
			reader,
			[file(1), file(2), file(3, 'text/plain'), file(4), file(5)],
			{ concurrency: 2 }
		);
		expect(peak).toBe(2);
		expect(results.map((r) => (r.ok ? r.result.extraction.amount : r.error))).toEqual([
			'1.00',
			'read_failed',
			'unsupported_media_type',
			'4.00',
			'5.00'
		]);
	});

	it('normalizes what an adapter returns raw', async () => {
		const reader: ReceiptReader = {
			id: 'raw',
			read: async () => ({
				extraction: extraction({ destinationAccount: '12' }),
				warnings: ['adapter_warning'],
				usage: { inputTokens: 5 }
			})
		};
		expect(await readReceipts(reader, [file()])).toEqual([
			{
				ok: true,
				result: {
					extraction: emptyExtraction(),
					warnings: ['adapter_warning', 'invalid_destinationAccount'],
					usage: { inputTokens: 5 }
				}
			}
		]);
	});

	it('handles an empty batch', async () => {
		expect(await readReceipts(createReceiptReader(), [])).toEqual([]);
	});
});
