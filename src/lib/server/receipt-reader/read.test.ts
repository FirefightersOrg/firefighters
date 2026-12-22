import { describe, expect, it } from 'vitest';
import { checkReceiptFile, MAX_RECEIPT_BYTES } from './file-guard';
import { extraction } from './fixtures';
import { readReceipt } from './read';
import { createReceiptReader } from './registry';
import { emptyExtraction } from './schema';
import type { ReceiptReader } from './types';

const file = (mediaType = 'image/png') => ({
	bytes: new Uint8Array(1),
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

describe('readReceipt', () => {
	const reader = (read: ReceiptReader['read']): ReceiptReader => ({ id: 'fake', read });

	it('returns an error instead of throwing', async () => {
		const failing = reader(async () => {
			throw new Error('boom');
		});
		expect(await readReceipt(failing, file())).toEqual({ ok: false, error: 'read_failed' });
		expect(await readReceipt(failing, file('text/plain'))).toEqual({
			ok: false,
			error: 'unsupported_media_type'
		});
	});

	it('normalizes what an adapter returns raw', async () => {
		const raw = reader(async () => ({
			extraction: extraction({ destinationAccount: '12' }),
			warnings: ['adapter_warning'],
			usage: { inputTokens: 5 }
		}));
		expect(await readReceipt(raw, file())).toEqual({
			ok: true,
			result: {
				extraction: emptyExtraction(),
				warnings: ['adapter_warning', 'invalid_destinationAccount'],
				usage: { inputTokens: 5 }
			}
		});
	});
});
