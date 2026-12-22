import { RECEIPT_MEDIA_TYPES, type ReceiptFile, type ReceiptMediaType } from './types';

export const MAX_RECEIPT_BYTES = 5 * 1024 * 1024;

export type ReceiptFileError = 'unsupported_media_type' | 'empty_file' | 'file_too_large';

export function isReceiptMediaType(value: string): value is ReceiptMediaType {
	return (RECEIPT_MEDIA_TYPES as readonly string[]).includes(value);
}

/** Size and declared-type guard, to run before any bytes reach a provider. */
export function checkReceiptFile(file: {
	bytes: Uint8Array;
	mediaType: string;
}): { ok: true; file: ReceiptFile } | { ok: false; error: ReceiptFileError } {
	const { bytes, mediaType } = file;
	if (!isReceiptMediaType(mediaType)) return { ok: false, error: 'unsupported_media_type' };
	if (bytes.byteLength === 0) return { ok: false, error: 'empty_file' };
	if (bytes.byteLength > MAX_RECEIPT_BYTES) return { ok: false, error: 'file_too_large' };
	return { ok: true, file: { bytes, mediaType } };
}
