# Movement sources (Strategy layer)

The received-money core (`movement_ingest`, design: `received-money-design.md` §7) is provider-agnostic. Every external source implements the same interface; a source only produces a normalized movement. It never decides the buyer, sale, collector, campaign or status, and nothing auto-confirms.

Code: `src/lib/server/movement-sources/`.

Reading a transfer receipt a person uploads is not a movement source; it only helps to find one: [receipt-reader.md](receipt-reader.md).

## The interface (`types.ts`)

- `MovementSource<Raw>`: `id` (`mercadopago` | `bank_statement` | `email`), `maxVerification`, and a **pure** `normalize(raw)` returning `{ ok: true, movement }` or `{ ok: false, reason, raw }`.
- `NormalizedMovement` maps 1:1 to the source contract (7.1). Amounts are decimal strings, `paidAt` is ISO with offset, `raw` must not have a top-level `payer` key (payer data goes in `payer`).
- Optional capabilities, implemented only when the source can: `FetchableSource` (`fetchByRef`, `list({from,to})` for polling and reconciliation) and `NotifiedSource` (`authenticateNotification` returns the refs to fetch; the body is never trusted, 7.4).

## Ingestion (`ingest.ts`)

`ingestFromSource(source, raw, { client, requestId })` normalizes and calls `movement_ingest` through an injected service-role client (`p_method = 'transfer'`, `p_collector_id` and `p_created_by` null). Payer data is placed in `p_payload.payer`, so the DB redaction applies.

- A record `normalize` refuses (pending, refunded, malformed) is **not written**: the outcome is `skipped` with the reason, for the caller to log. `movement_ingest` needs a valid amount, date and reference even to store a `failed` event.
- A record that normalizes but is unacceptable (currency other than ARS, direction `out`) goes through the RPC, so the DB stores a `failed`/`ignored` ingestion event the admin sees in the inbox (SAN-228/229). That is why Mercado Pago passes a non-ARS payment through instead of refusing it.
- `requestId` must be fresh per attempt: the same id with the same content on a `failed` event is a replay and would not reprocess it.

## Adding a provider

1. New folder `movement-sources/<provider>/` with a factory `create<Provider>Source(config)` returning a `MovementSource` (+ capabilities). Config (tokens, secrets, accounts) is injected; never read env inside the module.
2. One line in `registry.ts` (`SourceConfigs` and `movementSourceFactories`).
3. Synthetic-fixture unit tests next to the code.

Planned sources: `bank_statement` is a file source (a parser yields one raw line per row; `normalize` only; verification `statement_confirmed`; the upload action calls `ingestFromSource` per line). `email` is a mailbox source (raw = message + DKIM/SPF/DMARC results; versioned per-sender parser before `normalize`; verification `authenticated`; sourceRef = Message-ID).

## Mercado Pago (`mercadopago/`)

- `client.ts`: fetch client (`getPayment`, `searchPayments` with `range=date_created`, ascending, pagination, backoff on 429, one wait-and-retry on error 2001).
- `source.ts`: only `approved`, fully-not-refunded payments of operation type `account_fund`, `money_transfer` or `regular_payment` become movements, and only when fetched with our token (`provenance: 'fetched'` → `provider_confirmed`). The fee is the sum of the `fee_details` paid by the receiving account (`fee_payer` `collector` or absent). `accountUserId` (the Mercado Pago user id of the receiving account) is **required**: the search also returns payments the account made, so only `collector_id === accountUserId` is money in; another collector gets `direction: 'out'` (stored as `ignored`, no payer data). Without the setting, or without a `collector_id`, the payment is refused (`account_user_id_not_configured`, `missing_collector_id`) instead of being assumed to be money in. `list` searches one day at a time, because the search caps `offset` (about 10,000 reported). The operation number (`point_of_interaction.transaction_data.e2e_id`, else `transaction_details.bank_transfer_id`; both kept in `verification_result`) is sent only when a `receivingAccount` is configured, because the DB requires one with any operation number. Payer mapping follows the probe: only the sender's CUIT for Mercado Pago → Mercado Pago transfers; never for bank → CVU, where top-level `payer.*` is our own account.
- `signature.ts`: `x-signature` verification. Manifest `id:<data.id lower-case>;request-id:<x-request-id>;ts:<ts>;`, HMAC-SHA256 with the webhook secret, constant-time compare, stale `ts` rejected. Checked against the `mercadopago` npm SDK v3.7.0 (`dist/utils/webhook/index.js`) and the Mercado Pago webhook documentation. The HTTP route is `POST /api/webhooks/mercadopago` (SAN-232): [mercadopago-probe.md](mercadopago-probe.md#webhook-san-232).
- `scripts/mp-probe.ts`: read-only probe; never writes to a database; masks personal data.
- Real-account findings (what Mercado Pago does and does not tell us about the payer, ids and concept): [mercadopago-probe.md](mercadopago-probe.md) (SAN-197).
- **Stored payload:** `raw` is an allow-list of the fields that define the movement, not the API object. The DB hashes it, so fetching a payment again (webhook, then poll) must give the same content, and card holder, payer and `additional_info` data must not be stored. Adding a field to the list changes the hash of payments already ingested.
- **Refund after ingestion (pending, "egresos", SAN-236):** a payment refunded after it was ingested comes back as `skipped` (`refunded` / `status_refunded`); the existing movement is **not** updated. A person has to act on it until egresos are handled.
