/**
 * Shape of what a reader extracts from a transfer receipt. One schema, three uses: parsing the
 * (untrusted) model output, the TypeScript type and the JSON Schema handed to providers.
 *
 * No `$lib` aliases in this folder: scripts import it through tsx.
 */
import { z } from 'zod';

export const PAYER_DOCUMENT_TYPES = ['DNI', 'CUIT', 'CUIL'] as const;
export type PayerDocumentType = (typeof PAYER_DOCUMENT_TYPES)[number];

const field = (description: string) => z.string().nullable().describe(description);

export const receiptExtractionSchema = z.object({
	amount: field('Importe transferido, decimal con punto y sin separador de miles: "1234.56".'),
	occurredAt: field(
		'Fecha y hora de la operación: "YYYY-MM-DDTHH:mm:ss-03:00", o "YYYY-MM-DD" si no figura la hora.'
	),
	coelsaId: field('Identificador Coelsa ("Coelsa Id", "Id Coelsa", "Código de identificación").'),
	providerOperationId: field(
		'"N.º de operación" de un comprobante de Mercado Pago. Null en comprobantes de bancos.'
	),
	bankReference: field('Número de comprobante, referencia u operación propio del banco emisor.'),
	originBank: field('Banco o billetera desde donde salió el dinero.'),
	payerName: field('Nombre o razón social de quien envía el dinero.'),
	payerDocument: z
		.object({
			type: z.enum(PAYER_DOCUMENT_TYPES),
			number: z.string().describe('Solo dígitos.')
		})
		.nullable()
		.describe('Documento de quien envía el dinero.'),
	destinationAccount: field('CBU o CVU de la cuenta que recibe: 22 dígitos.'),
	destinationTaxId: field('CUIT o CUIL del titular de la cuenta que recibe, solo dígitos.'),
	concept: field('Concepto, motivo o mensaje de la transferencia.')
});

export type ReceiptExtraction = z.infer<typeof receiptExtractionSchema>;
export type ReceiptField = keyof ReceiptExtraction;

export const RECEIPT_FIELDS = Object.keys(receiptExtractionSchema.shape) as ReceiptField[];

export function emptyExtraction(): ReceiptExtraction {
	return Object.fromEntries(RECEIPT_FIELDS.map((f) => [f, null])) as ReceiptExtraction;
}

/** JSON Schema of the extraction, for providers with structured output. */
export const receiptExtractionJsonSchema = z.toJSONSchema(receiptExtractionSchema);
