# Receipt reader (SAN-239)

Reads a bank-transfer receipt (photo or PDF) to pre-fill data that a person checks. It is **model-agnostic**: no AI provider or SDK is wired yet. Nothing auto-confirms; the matching against received movements ([received-money-design.md](received-money-design.md)) stays the source of truth.

Code: `src/lib/server/receipt-reader/`.

## Two entry points

The core knows nothing about who uploads the file. Both are planned on top of it (no UI or route exists yet):

- **Collector, portal:** one receipt at a time, pre-fills a transfer claim.
- **Administration / operator, bulk:** many receipts at once (e.g. a day's 20), each one read and matched against received movements (`readReceipts` + `rankBatch`).

## Interface

- `ReceiptReader.read({ bytes, mediaType })` → `{ extraction, warnings, usage? }` (`types.ts`). Media types: JPEG, PNG, WebP, PDF. `checkReceiptFile` (`file-guard.ts`) enforces them and the 5 MB limit; run it before any bytes reach a provider (`readReceipts` does).
- `ReceiptExtraction` (`schema.ts`): every field is nullable. One Zod schema gives the type, the parser and `receiptExtractionJsonSchema`.
- `RECEIPT_READER` selects the adapter (`registry.ts`); default `null`, which returns every field null. The caller reads the variable and passes it to `createReceiptReader`.
- `readReceipts(reader, files, { concurrency })` (`batch.ts`): default 4 in flight, results in input order, a failing file gives its own error (`unsupported_media_type`, `empty_file`, `file_too_large`, `read_failed`) and never aborts the batch.

## Privacy and trust

- The file is read in memory and discarded, **never stored** (decision Q1; the optional attachment is deferred, review of #239).
- Receipts carry third-party personal data: never log extracted values or provider error messages. Warnings only name fields.
- Model output is **untrusted**: anyone can craft a receipt. It goes through `normalizeExtraction` (`safeParse`; malformed → all null plus `invalid_output`; a value that fails its check → null plus `invalid_<field>`). It never throws. CUIT/CUIL check digits are verified; CBU/CVU are only checked to be 22 digits.
- A provider receives the whole file: review its data retention and training terms before wiring it.

## Matching

`match.ts`, pure functions over the received movements the caller passes in:

| Strength    | Rule                                                                                                                                                   |
| ----------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `exact`     | `providerOperationId` = Mercado Pago payment id (`source_ref`), or `coelsaId` = operation number / `e2e_id`                                            |
| `candidate` | Same amount and within `windowMinutes` (callers use the movement settings' window); same Buenos Aires day when the receipt or the movement has no time |
| `none`      | Anything else                                                                                                                                          |

- `rankMatches` orders them (exact, then closest in time). `rankBatch` also marks `ambiguous` (tie for first place) and `sharedWith` (another receipt of the batch has the same best movement: possible duplicate).
- `destinationMismatch` flags a receipt whose destination account or tax id is not ours. False only means nothing comparable differed.
- An `exact` match does not check the amount: whoever applies it must show both amounts.

What receipts share with a movement (SAN-238): Mercado Pago → Mercado Pago receipts show "N.º de operación", the MP payment id; some banks (e.g. Carrefour) show "Coelsa Id", the MP `e2e_id`; others (BBVA, Cuenta DNI, Santander) share no key, so only amount and time.

## Adding an adapter

1. `receipt-reader/<provider>.ts` implementing `ReceiptReader`: send the file with `RECEIPT_PROMPT` (`prompt.ts`) and `receiptExtractionJsonSchema`, then return `normalizeExtraction(output)` plus `usage`. Inject keys and model name; do not read env inside the module. Check that the provider accepts PDF, or convert or refuse it.
2. One line in `registry.ts`.
3. Unit tests with a fake transport and synthetic data.

## Evaluation

```bash
pnpm exec tsx scripts/eval-receipt-reader.ts --dir <folder> [--reader <name>]
```

The folder holds the receipts and an `expected.json`:

```json
{
	"receipts": [{ "file": "01.jpeg", "mediaType": "image/jpeg", "expected": { "amount": "100.00" } }]
}
```

A missing expected field means null. Values are compared after normalization; `occurredAt` to the precision written in `expected`; names, bank and concept ignore case, accents and extra spaces. The output has file names, field names, ✓/✗, totals, latency and tokens, **never values**. Real sets stay outside the repository.
