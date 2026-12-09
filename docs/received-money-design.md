# Received money: provider-agnostic core (design)

Status: **design proposal, for review. No code and no migrations in this document.**
Origin: GitHub issue #219 (transfers from buyers) and Linear SAN-197 (Mercado Pago real test). Deployment prerequisite for any public endpoint: SAN-199.

## How to read this document

Every statement is tagged so reviewers can tell what is settled from what is not.

| Tag               | Meaning                                                                                           |
| ----------------- | ------------------------------------------------------------------------------------------------- |
| **Decision**      | Taken by Santi (comments on #219). Binding: change it only by asking him.                         |
| **Proposal**      | Our recommendation, open to review by Juani, Juan and Santi.                                      |
| **Open question** | Not decided. Each one has a recommendation and is collected in section 9.                         |
| **Current**       | What the code does today. Cited with the migration or file. Anything not cited as current is new. |

## In one page

**The problem.** Buyers pay by transfer (or hand cash to a collector) and the money is tracked in Excel and WhatsApp. The system only knows an _applied payment_ inside a settlement, so money not yet identified has no home, duplicates are possible, and a buyer who paid on time can miss a draw because the collector settles late.

**The proposal.**

- One register of **received movements** (movimientos recibidos) is the single source of truth for all money Bomberos receives, cash included. Sources plug into it: manual entry, the collector from the portal, later a bank statement, a bank-notification inbox and Mercado Pago. Stage 1 needs none of the external ones.
- Every movement lands in an **inbox** (bandeja) and is **identified** (which bond, so which collector) by deterministic rules, a collector claim or a person. Fuzzy signals (payer CUIL, known accounts, an optional assistant) are only suggestions.
- **Nothing confirms itself.** Administración confirms manually; the payment is then created `confirmed` with the date the buyer paid, the installment becomes paid and counts for the draw with that date.
- The **settlement** (rendición) comes later and is only for the collector's commission (on gross; Bomberos absorbs provider fees) and the remito.
- Reversals, returns, overpayments (the **saldo sin aplicar** stays on the movement), "no corresponde", two claims for one movement and corrections after a frozen roster each have an explicit, audited flow.

**What changes for the collector.** The portal registers cash as a movement and can _claim_ a transfer with typed receipt data (operation number or amount, date and time). It sees its own "A rendir" (cash **en su poder**, with ageing) and statuses. It never sees the inbox or payer data.

**What changes for administración.** A new inbox replaces the Excel: identify, confirm, return, "no corresponde", resolve conflicts. The settlement screen offers "include everything pending" and the remito shows operation numbers and both dates (paid, settled).

**What does NOT change.** Installment status rules (SAN-194), the ledger and its single write point (SAN-189), the corrections flow, frozen rosters (never recalculated), `draw_payment_before_cutoff` (still takes a date; for cash it takes `counts_from_date`, Decision 6), and commission rules.

**Decisions still needed:** receipts (Q1), reversal after a draw (Q3), backfill of legacy payments (Q6), and the deep dive with Juani on "confirmed outside a settlement" versus keeping pending-to-render (Q14), which must be resolved before S1-3 and S1-7 start.

**The flow in one line:**

```txt
money arrives -> inbox -> identify -> MANUAL confirm -> installment paid and counts for the draw -> settlement later (commission + remito)
```

**Spanish glossary (for the UI and for conversations with administración):**

| English    | Spanish                   |
| ---------- | ------------------------- |
| movement   | movimiento recibido       |
| inbox      | bandeja                   |
| remainder  | saldo sin aplicar         |
| custody    | en poder de (el cobrador) |
| settlement | rendición                 |
| claim      | aviso de transferencia    |
| allocation | aplicación (a una cuota)  |
| confirm    | confirmar                 |
| reversal   | reversión / contracargo   |

Decisions in force:

1. **Decision.** The core is **provider-agnostic**. A single register of _received movements_ is the single source of truth for all money Bomberos receives. Sources plug into it: manual entry (administración), the collector from the portal, a bank-statement import, an email inbox of bank notifications, Mercado Pago (optional). **Stage 1 does not depend on Mercado Pago.**
2. **Decision.** **Cash is also a movement.** Its source is the collector.
3. **Decision.** **Nothing confirms itself.** An identified movement waits in the inbox, with bond and collector assigned, for manual confirmation by administración.
4. **Decision.** On confirmation the payment is confirmed **with the date it was made** (bank or provider date; for cash, the date the collector declares). The installment becomes paid and counts for the draw with that date. The settlement (rendición) is only for the collector's commission (calculated on the **gross** amount; Bomberos absorbs provider fees) and the remito.
5. **Decision.** **Cash counts from the moment the collector registers it** and does not wait for the settlement. Administración confirms cash **manually**, with the same confirmation as a transfer. In practice this usually happens when the collector comes to the station (cuartel) to render and hands over the cash, against the collector's "A rendir" / current-account balance, in the same visit as the settlement; the design still allows confirming earlier. The installment is paid with the date the collector declared. Risks and mitigations: section 4.4.
6. **Decision.** **Cash draw eligibility date** is `greatest(declared date, Buenos Aires day of registered_at)`. The declared date is kept for commission and display. An audited **administrative override** exists for a collector who forgot to register on time (4.4.1).
7. **Open question.** Receipt attachments (section 9, Q1).

## 1. Context and goals

### 1.1 The problem

Buyers increasingly pay by transfer to Bomberos' account and send the receipt to their collector. The collector forwards it (WhatsApp) to administración, which writes each movement in an Excel per collector. The settlement is registered only when the collector goes to administración. Nothing prevents the same receipt from being entered twice, nothing checks that the money reached the bank, and receipts get lost. Often the payer is not the buyer (a relative or friend transfers on the buyer's behalf).

### 1.2 What exists today (Current)

The system knows only the **applied payment**:

- `payments` (`20261214000000_payments_settlements.sql`, plus later columns): `campaign_id`, `sale_id`, `collector_id`, `buyer_id`, `settlement_id`, `amount`, `payment_method` in (`cash`, `transfer`), `payment_date` (a Buenos Aires calendar date, no time), `status` in (`draft`, `pending_in_settlement`, `confirmed`, `annulled`, `adjusted`), `replaces_payment_id` (corrections), `submitted_by_collector`, `collector_note`.
- `payment_installments (payment_id, installment_id, amount_applied)` applies a payment to installments. The guard counts every payment that is not `annulled`/`adjusted`, so drafts and pending payments reserve installment balance.
- A payment is **always tied to a collector** (`collector_id not null`) and, to count, **to a settlement**: `payments_draft_settlement_consistent` (`20270142000000`) is exactly `case when status = 'draft' then settlement_id is null else settlement_id is not null or status = 'annulled' end`: a draft has no settlement, every other status has one, except `annulled` (a rejected draft never had one). No existing path creates a `confirmed` payment directly: `payments_guard_insert` only accepts `draft` or `pending_in_settlement` (plus correction replacements). `settlement_close` (latest body in `20270142000000_installment_status_facts_only.sql`) moves `pending_in_settlement` to `confirmed`, calls `installment_recompute_status` for every touched installment, refreshes the bond's `financial_status_snapshot`, computes `settlement_totals`, and writes ledger entries through `ledger_insert_entry` (`commission_generated`, `commission_settled`, and the reference entries `cash_settled` / `transfer_received_by_firefighters`, which never affect the balance, SAN-107/SAN-189).
- Collector submissions (SAN-147, SAN-177): the wrapper `portal_payment_submit` and `settlement_attach_collector_payment` are in `20270134000000_portal_sale_submit.sql`; the latest body of `portal_payment_submit_internal` is in `20270142000000_installment_status_facts_only.sql`. It accepts `p_payment_method` **`cash` and `transfer`** (so a collector can already submit a transfer as a draft) and, with `p_allow_pending`, a payment for a **pending sale**: `portal_sale_submit` (SAN-177) calls it for the optional initial payment of a sale it creates. The draft has `submitted_by_collector = true`, idempotent by `request_id` in `audit_log` (`payment.collector_submit`). Staff include it with `settlement_attach_collector_payment` (`draft -> pending_in_settlement`, and it confirms a pending sale in the same transaction through `sale_review_internal`) or reject it with `settlement_reject_collector_payment`. `settlement_close` raises `FF156` while the collector has unprocessed submitted drafts (SAN-156).
- Draw eligibility: `draw_payment_before_cutoff(status, payment_date, cutoff)` (`20261224000000_draw_roster_services.sql`) is true when `status = 'confirmed'` and `payment_date <=` the Buenos Aires calendar day of `payment_cutoff_at` (inclusive). It is used by `draw_generate_roster`, the extraordinary generation (`20270102000000`) and `dashboard_at_risk_bonds` (`20270110000000`). `docs/draw-rules.md` records that payments have **no confirmation timestamp** and that the cutoff semantics are the payment date, not the confirmation time.
- Commission: `settlement_application_commission` picks the rule by `payment_date between valid_from and valid_to` (`20261217000000_commission_ledger_services.sql`); the commission on a settlement is generated at `settlement_close`.
- Corrections: `payment_apply_correction` (`annul`, `correct_method`, `reassociate_transfer`, SAN-71; latest in `20270142000000`) annuls or replaces a payment, calls `installment_recompute_status`, and compensates the ledger with `annulment` entries through `ledger_insert_entry`. The audit row carries the minimum correction fields of `docs/corrections.md`.
- Installment status (SAN-194): `installments.status` is `pending | paid | annulled`, written **only** by `installment_recompute_status(id)` from the sum of `payment_installments` of `confirmed` payments. Overdue and paid-in-advance are computed (`installment_is_overdue`, `installment_is_advance`).

### 1.3 Gaps

| Gap                                                                            | Consequence today                                                                                      |
| ------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------ |
| No record of money received independent of its application                     | Money that is not yet identified has nowhere to live                                                   |
| No operation number, no source, no dedup                                       | The same transfer can be entered twice                                                                 |
| A payment counts only through a settlement                                     | A buyer who paid on time can miss a draw because the collector is late to settle                       |
| `payment_date` for a transfer is whatever the operator or collector typed      | The bank date is not stored or checked                                                                 |
| No place for third-party payer data, nor suggestions from known payer accounts | Identification is manual and by memory                                                                 |
| No "money held by the collector" view; cash exists only as a draft payment     | The Excel still does that job                                                                          |
| No confirmation timestamp on payments                                          | A draw cannot tell that a payment dated before the cutoff was confirmed after the roster was generated |
| No reversal flow tied to a money source                                        | A bank return or chargeback is handled as a generic annulment                                          |

### 1.4 Goals

1. One register where every peso that reaches Bomberos (cash or transfer) is recorded exactly once.
2. A manual, auditable path from "money arrived" to "installment paid", with the draw counting the date the buyer paid.
3. Sources are plugins behind one contract; Stage 1 ships with manual entry and collector entry, no external dependency.
4. Reuse, do not replace: payments, installments, settlements, the ledger and the corrections flow keep their rules.

Non-goals: a buyer current account, reading receipt files, automatic confirmation, any dependency on Mercado Pago.

## 2. Concepts and glossary

| Term                       | Meaning                                                                                                                                                                                                                                         |
| -------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Received movement**      | One record of money that came into Bomberos' hands: a bank transfer received, a provider payment, or cash a collector declares. Gross amount, date and time paid, source.                                                                       |
| **Source**                 | Where the movement was learned from: `manual`, `collector_cash`, `bank_statement`, `email`, `mercadopago`, `legacy`. A collector **claim** is not a source: it is evidence that a transfer exists, matched to a movement that a source created. |
| **Ingestion event**        | The raw, immutable record of something a source delivered (a row of a statement, an email, a webhook). Processed separately into a movement.                                                                                                    |
| **Claim**                  | A collector's statement "this transfer is for bond X": typed receipt data (operation number or amount, date and time) plus bond and installments. It looks for its movement; it is not a movement.                                              |
| **Allocation**             | The assignment of part of a movement to an installment, or a disposition of it (return, not applicable). The sum of allocations plus the remainder equals the gross amount.                                                                     |
| **Identification**         | Deciding which sale (and so which installments and collector) a movement pays. Deterministic rules, a collector claim, or a person. Suggestions are never identification.                                                                       |
| **Confirmation**           | The manual act by administración that turns proposed allocations into confirmed payments. Nothing confirms itself.                                                                                                                              |
| **Settlement (rendición)** | The collector's account closing: commission on gross, ledger entries, remito. For cash it is also the moment the money physically reaches Bomberos, but it no longer decides whether the cash counts (section 4.4).                             |
| **Verification**           | How strongly the movement is proven to exist (levels in section 7.3). Independent of identification and confirmation.                                                                                                                           |
| **Remainder**              | Gross amount not yet allocated. Stays on the movement in the inbox. There is no buyer current account.                                                                                                                                          |
| **Custody**                | Who holds the money: `bomberos` (it is in the account) or `collector` (cash not yet handed in). Gaps and proposals in 4.4.                                                                                                                      |

## 3. Data model

Conventions of `docs/data-model.md` apply (SAN-188): `created_at`/`updated_at` by trigger, no `deleted_at`, nothing deleted (state + domain `*_at`), explicit `grant execute` on every RPC (SAN-102), writes only through audited `SECURITY DEFINER` functions with `search_path = ''`, no DML for API roles (including `service_role`). Names are preliminary.

### 3.1 `received_movements` (Proposal)

One row per real-world receipt of money.

| Column                                          | Type / rule                                                                                                                                                                                                                 |
| ----------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `id`                                            | uuid                                                                                                                                                                                                                        |
| `campaign_id`                                   | nullable until identified (a transfer does not know its campaign). Set when the first allocation is made; all allocations must belong to it (one movement, one campaign).                                                   |
| `source`                                        | `manual`, `collector_cash`, `bank_statement`, `email`, `mercadopago`, `legacy`. The source that **created** the row.                                                                                                        |
| `source_ref`                                    | text, not blank. Unique per source: operation number, MP payment id, email `Message-ID`, statement line hash, `legacy:<payment id>`. `unique (source, source_ref)`.                                                         |
| `direction`                                     | `in` only in Stage 1. `out` is reserved for refund events from a source (Stage 2); withdrawals from a provider account are not money received and are not stored here.                                                      |
| `method`                                        | `cash` or `transfer`. Maps to `payments.payment_method`. A provider (Mercado Pago) is a **source**, never a method.                                                                                                         |
| `gross_amount`                                  | `numeric(12,2)`, `> 0`, not `NaN`. What the payer paid. Commission is computed on this.                                                                                                                                     |
| `provider_fee`, `net_amount`                    | `numeric(12,2)`, `>= 0`; `net_amount = gross_amount - provider_fee` (CHECK). Null fee means unknown or none. Bomberos absorbs the fee: it never reduces a payment.                                                          |
| `currency`                                      | `'ARS'` (CHECK).                                                                                                                                                                                                            |
| `paid_at`                                       | `timestamptz not null`. When the payer paid (bank/provider timestamp). For cash: the date the collector declares, stored at the start of that Buenos Aires day.                                                             |
| `paid_at_precision`                             | `instant` or `date_only`. Cash and some statements only know the day.                                                                                                                                                       |
| `operation_number`                              | text, normalised (upper case, digits and letters). Bank reference or provider operation id.                                                                                                                                 |
| `receiving_account`                             | text, which Bomberos account or CVU received it. Needed because operation numbers are only unique per bank.                                                                                                                 |
| `concept`                                       | text, at most 200 characters. What the payer wrote. May hold personal data: same restricted access as the row.                                                                                                              |
| `payer_account_id`                              | nullable FK to `payer_accounts`. The only link to third-party personal data.                                                                                                                                                |
| `collector_id`                                  | nullable. Set at identification (from the sale) or for cash from the start. **Never trusted from a source.**                                                                                                                |
| `registered_at`                                 | `timestamptz not null default now()`, set by the database, immutable. When the system learned of the movement. For `collector_cash`, CHECK `paid_at <= registered_at` (the declared date cannot be after the registration). |
| `custody`                                       | `bomberos` (default) or `collector`. `collector` only for `method = 'cash'`, until the settlement that receives it. The cash may already be confirmed and counting for the draw while in custody (4.4).                     |
| `verification`                                  | `unverified`, `declared`, `authenticated`, `provider_confirmed`, `statement_confirmed` (section 7.3). Only ever raised by a source with more authority, never lowered.                                                      |
| `verified_at`                                   | timestamptz, set with the level.                                                                                                                                                                                            |
| `status`                                        | See 4.1. Written **only** by `movement_recompute_status(id)` (one writer, like `installment_recompute_status`, SAN-194).                                                                                                    |
| `needs_review`, `review_reason`                 | boolean + text. Set on conflicts (two claims, a claim that disagrees with the email concept). Blocks confirmation until a person clears it.                                                                                 |
| `reversed_at`, `reversed_by`, `reversal_reason` | Set together when the money is gone (status `reverted`).                                                                                                                                                                    |
| `created_by`                                    | nullable for system sources (ingestion). `created_at`, `updated_at` by trigger.                                                                                                                                             |

Constraints and guards:

- `unique (source, source_ref)`.
- **Cross-source dedup:** partial unique index on `(receiving_account, operation_number) where operation_number is not null and direction = 'in'`. The same transfer seen again by another source does not create a second movement: its ingestion event is linked to the existing one (3.5) and may raise `verification`.
- Immutable after insert: `source`, `source_ref`, `gross_amount`, `method`, `paid_at`, `operation_number`, `receiving_account`, `direction`. A source that corrects itself produces a new ingestion event; a person correcting a manual entry annuls and re-enters it (consistent with `payments`). Exception: cash `gross_amount` and `paid_at` are editable by staff **before** the movement is attached to a settlement, with a reason and audit (Open question Q10).
- `custody = 'collector'` implies `method = 'cash'` and a non-null `collector_id`.
- Never deleted: DELETE/TRUNCATE rejected for every role (`23001`), as elsewhere.

Indexes: `(status, paid_at)` for the inbox; `(collector_id, custody)` for money in custody; `(campaign_id, status)`.

### 3.2 `movement_allocations` (Proposal)

Splits a movement. A payment for several bonds is several allocations; the remainder is whatever is not allocated.

| Column                                         | Rule                                                                                                                                                                        |
| ---------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `id`, `movement_id`                            | FK, `on delete restrict`.                                                                                                                                                   |
| `kind`                                         | `installment`, `return` (money sent back to the payer), `not_applicable` ("no corresponde": not a raffle payment).                                                          |
| `sale_id`, `installment_id`                    | Required for `installment` (composite FK so the installment belongs to the sale and the campaign); null for the others.                                                     |
| `amount`                                       | `numeric(12,2) > 0`.                                                                                                                                                        |
| `status`                                       | `suggested`, `proposed`, `applied`, `released`.                                                                                                                             |
| `method`                                       | How it was identified: `rule_operation_number`, `rule_concept_bond`, `rule_amount_window`, `collector_claim`, `payer_account_suggestion`, `assistant_suggestion`, `manual`. |
| `identified_by`                                | profile (nullable for rules run by the system); `identified_at`.                                                                                                            |
| `reason`                                       | Required for `return` and `not_applicable` (trimmed, at most 1000 characters). `refund_reference` and `returned_at` for `return`.                                           |
| `payment_id`                                   | Set when `applied`: the payment this allocation became. Unique.                                                                                                             |
| `released_by`, `released_at`, `release_reason` | Set together when `released` (a wrong bond corrected, a suggestion dismissed).                                                                                              |

Rules:

- `suggested` rows never reserve anything and never count toward the remainder. They exist so the inbox can show "the system thinks bond 0123, because the concept says so". Only a person (or an exact deterministic rule, section 6.2) turns them into `proposed`.
- `proposed` and `applied` rows **reserve installment balance**. The existing reservation check (`payment_installments` guard: every payment not `annulled`/`adjusted` counts) must also count `proposed` allocations that have no payment yet, so a collector's portal declaration and an administración allocation cannot together exceed an installment.
- `sum(amount) over proposed + applied + return + not_applicable <= gross_amount` (checked under a movement row lock). `remainder = gross_amount - that sum`.
- A `proposed` or `applied` `installment` allocation belongs to the movement's campaign; the movement's campaign is set by the first allocation.
- Never deleted. `released` keeps the history.

### 3.3 `movement_claims` (Proposal; not in the original list of tables)

A collector (or administración) says "I know this transfer: operation `N` (or amount `X`, date and time), it pays installments I..J of sale S". A claim is typed receipt data **without a file** (Open question Q1).

| Column                                       | Rule                                                                              |
| -------------------------------------------- | --------------------------------------------------------------------------------- |
| `id`, `claimed_by` (profile), `collector_id` | The collector comes from the session (`is_own_collector`), never from input.      |
| `operation_number`                           | Optional. Normalised like the movement's.                                         |
| `claimed_amount`, `claimed_paid_at`          | Required when there is no operation number. Used for the window match.            |
| `sale_id`, `installments` (jsonb)            | What the collector says it pays: installment ids and amounts.                     |
| `status`                                     | `open` (looking for its movement), `matched`, `conflict`, `withdrawn`, `expired`. |
| `movement_id`                                | Set when matched. Unique per (`movement_id`, `collector_id`).                     |
| `request_id`                                 | Idempotency of the submit (same pattern as `portal_payment_submit`).              |

Matching and conflicts are described in flow 5.2 and 5.9. The collector only ever reads its own claims.

### 3.4 `payer_accounts` and `payer_account_buyers` (Proposal)

Third-party personal data lives **only here** (and in the raw ingestion payload, which is purged). The payer's **CUIL/CUIT is the primary matching key** for identification, but it is **never a hard foreign key to the buyer**: the payer is not always the buyer (a daughter pays her father's bond, a friend pays for a neighbour).

`payer_accounts`: `id`, `tax_id` (the payer CUIL/CUIT, stored normalised with the same rule as `buyers.tax_id`, `normalize_identification`, SAN-187; nullable), `dni_from_tax_id` (generated: the middle 8 digits of an 11-digit `tax_id`, used only for matching), `tax_id_check_ok` (boolean, result of the check digit helper `isCuitCheckDigitWrong` in `src/lib/domain/parties.ts`, computed on write; a failing digit lowers the match confidence but never blocks storing), `cbu`, `alias` (nullable, normalised), `holder_name`, `first_seen_at`, `last_seen_at`, `status` (`active`, `purged`), `purged_at`. Unique per payer: `unique (tax_id)` where not null, and `unique (cbu)` where not null; two rows may later be merged by `payer.manage`. Minimal by design: nothing else about the payer is stored (no address, phone, bank branch).

The CUIL is **often missing**: Mercado Pago transfers were observed with empty payer data (SAN-197 checklist), and cash never has one. A movement without a payer account is normal and falls through to the other signals (6.2).

`payer_account_buyers`: `payer_account_id`, `buyer_id`, `linked_by`, `linked_at`, `confirmed_count`, `last_confirmed_at`, `status` (`active`, `revoked`), `revoked_by`/`revoked_at`. Many to many: a daughter pays her parents' bonds; a buyer has several accounts. A link is created or reinforced when a person confirms an allocation that used that payer (including when the person resolves an `unidentified` movement by hand: that is how the system learns). Links are **suggestions only**, never an identification.

Retention and purge: section 6.3.

### 3.5 `ingestion_events` (Proposal)

The raw, idempotent landing zone for every source.

| Column                           | Rule                                                                                                                                              |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------- |
| `id`, `source`, `source_ref`     | `unique (source, source_ref)`. A repeated delivery (webhook retry, re-imported statement, same email) inserts nothing (`on conflict do nothing`). |
| `received_at`, `payload`         | jsonb, the raw data as received, minimal. Purged after the retention period; `payload_hash` stays.                                                |
| `payload_hash`                   | sha-256 of the canonical payload. Second line of dedup for sources with an unreliable id.                                                         |
| `verification_result`            | jsonb: what was checked and the outcome (DKIM/SPF/DMARC results, signature check, "fetched from provider by id", sender allow-list entry used).   |
| `status`                         | `received`, `processed`, `failed`, `ignored`. `error` text on failure.                                                                            |
| `movement_id`                    | Set when processing created the movement, or linked to an existing one (corroboration).                                                           |
| `processed_at`, `parser_version` | Which parser version read it, so a bad parser can be re-run on stored events.                                                                     |

Processing is a separate step from receiving: the endpoint stores and answers fast; a worker validates and creates the movement. Stage 1 has no external source, but manual entry and collector entry still go through the same internal `movement_ingest(...)` function with an `ingestion_event` of source `manual` / `collector_cash`, so there is one write path (3.7).

### 3.6 Changes to `payments` and its guards (Proposal)

New columns and rules on `payments`:

| Change                                                                                                                                           | Why                                                                                                                                                                                                                                                                                                                            |
| ------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `received_movement_id uuid null` (FK). **Partial** unique index on `(received_movement_id, sale_id) where status not in ('annulled','adjusted')` | One live payment per (movement, sale). It must be partial: annulled and adjusted payments are history, and a replacement (`correct_method`, `reassociate_transfer`) reuses the same movement and sale.                                                                                                                         |
| `paid_at timestamptz null`                                                                                                                       | The instant the payer paid, copied from the movement. `payment_date` stays and equals the Buenos Aires day of `paid_at` for movement payments.                                                                                                                                                                                 |
| `confirmed_at`, `confirmed_by` (null for legacy)                                                                                                 | **New fact the draw needs.** `docs/draw-rules.md` records that confirmation time does not exist. Used by the stale-roster warning (SAN-182) and the report of payments confirmed after a roster was generated.                                                                                                                 |
| `rendered_at timestamptz null`                                                                                                                   | Set when the settlement that includes the payment closes. Gives "paid on 3/12 - settled on 15/12 in settlement 0042" and the settlement-delay report.                                                                                                                                                                          |
| `counts_from_date date null`, `counts_from_date_overridden boolean not null default false`                                                       | The date the draw compares with the cutoff. Equals `payment_date` for transfers; for cash `greatest(declared date, BA day of registered_at)` unless overridden (4.4.1). `draw_payment_before_cutoff` reads `coalesce(counts_from_date, payment_date)` and keeps taking a date. Immutable except through the override function. |
| A `confirmed` payment may have `settlement_id null` when `received_movement_id is not null`                                                      | Relaxes `payments_draft_settlement_consistent` to `case when status = 'draft' then settlement_id is null else settlement_id is not null or status = 'annulled' or received_movement_id is not null end`.                                                                                                                       |

`payments.amount` is **already the gross amount applied**: no new "gross" column. The provider fee lives on the movement (`provider_fee`, `net_amount`) and never touches `payments`, installments or commission (Decision 4). `payment_method` stays `cash` / `transfer` and equals `received_movements.method`. `payment_date` keeps its type (a date), so `draw_payment_before_cutoff` keeps taking a date; for transfers it now receives the date the buyer actually paid.

Commission rule validity keeps using `payment_date` (Current: `settlement_application_commission`): for movement payments that is the bank/provider date, not the settlement date. To confirm with Juani (Q9).

Guards and functions that must change (none of these is optional; each is a ticket scope, section 10):

| Object (latest definition)                                                                          | Today                                                                                                                                                                                                                                                   | Change                                                                                                                                                                                                                                                 |
| --------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `payments_guard_insert` (`20261219000000`)                                                          | Accepts only `draft` or `pending_in_settlement` (with settlement consistency), plus correction replacements.                                                                                                                                            | Also accept `confirmed` with null settlement when created by `movement_confirm` (a transaction-local flag like `app.payment_correction`) and `received_movement_id` set. Replacements must copy `received_movement_id`, `paid_at`, `confirmed_at/by`.  |
| `payments_guard_update` (`20270144000000`)                                                          | Amount, method, date, parties immutable; settlement immutable after draft; status transitions `draft -> pending_in_settlement`, `draft -> annulled` (collector draft), `pending_in_settlement -> confirmed/annulled`, `confirmed -> annulled/adjusted`. | New columns immutable once set. Exceptions: `settlement_id` null -> value once on a `confirmed` movement payment (attach), value -> null while the settlement is `open` (detach), `rendered_at` set once at close. No new status transition is needed. |
| `payment_installments_guard_insert` (`20261219000000`)                                              | Requires the payment to be `draft` or `pending_in_settlement` (or a correction replacement).                                                                                                                                                            | Also accept `confirmed` payments inside the `movement_confirm` flag. It still counts every payment not `annulled`/`adjusted`; it must also count `proposed` allocations that have no payment yet (3.2).                                                |
| `payments_check_settlement` (`20261219000000`)                                                      | The settlement must be open and of the same collector.                                                                                                                                                                                                  | Unchanged for attach; the check is applied when a confirmed payment is attached.                                                                                                                                                                       |
| `settlement_totals` (`20270136000000`), `settlement_close` (`20270142000000`)                       | Totals and commissions read only `pending_in_settlement` payments of the settlement; close requires at least one; totals are computed **before** payments are set `confirmed`.                                                                          | Totals read every payment of the settlement (`pending_in_settlement` or attached `confirmed`); the "no pending payments" precondition becomes "at least one payment attached"; close sets `rendered_at`. Details in 5.5.                               |
| `payment_apply_correction` (`20270142000000`) and `payment_correction_commission`                   | For a `confirmed` payment it always compensates commission through `ledger_compensation_target`, recomputing the commission with the **current** rules at `payment_date`.                                                                               | See the next list.                                                                                                                                                                                                                                     |
| `portal_own_installments`, `portal_payment_submit(_internal)`, `portal_sale_submit` initial payment | See 1.2.                                                                                                                                                                                                                                                | See 5.1, 5.2 and 8.2.                                                                                                                                                                                                                                  |

`payment_apply_correction` changes:

1. **Skip ledger compensation when `settlement_id is null`.** An unsettled confirmed payment has no `commission_generated` entry; today the function would compensate a commission that was never generated.
2. **Replacements** (`correct_method`, `reassociate_transfer`) copy `received_movement_id`, `paid_at`, `confirmed_at/by`, and keep the unique-index rule (the adjusted original no longer counts).
3. **Recompute the movement status** (`movement_recompute_status`) and release or re-point the allocation (`applied -> released`, or a new `applied` allocation for the replacement).
4. **`correct_method` versus `movement.method`:** `movement.method` is immutable, so a method correction on a movement payment is a movement-level correction: only allowed while the movement has no other applied payment, it updates the movement's method and custody with a reason, and is refused if the cash is already `bomberos`-held and settled (then the existing closed-settlement correction, SAN-110, applies). Proposal; to review at implementation.
5. `reassociate_transfer` hardcodes the replacement method `transfer` today; for a cash payment it must keep the original method.
6. The audit row keeps the minimum correction fields (`docs/corrections.md`); `generated_compensatory_movements` is empty when nothing was compensated.

`payment_installments` itself gets no new column; the changes above are in its guard.

### 3.7 Write functions (Proposal, names preliminary)

All `SECURITY DEFINER`, `search_path = ''`, audited in the same transaction with `request_id` idempotency like `portal_payment_submit`, errors mapped as in the existing services. Internal helpers have no API grants; every RPC needs an explicit `grant execute` (SAN-102).

| Function                                                              | Who                                                                | What                                                                                                                                                                                                                              |
| --------------------------------------------------------------------- | ------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `movement_ingest(source, source_ref, ...)` (internal)                 | Called by the others and by source endpoints (`service_role` only) | Inserts the ingestion event idempotently, dedups, creates or corroborates the movement, runs deterministic identification.                                                                                                        |
| `movement_create_manual(...)`                                         | `movement.create`                                                  | Administración enters a transfer (operation number, amount, date and time, concept, optional payer).                                                                                                                              |
| `movement_declare_cash(...)` (via `portal_payment_submit`)            | `payment.create_own` (collector)                                   | Cash collected: creates the `collector_cash` movement with its proposed allocation (5.1). Same function serves the initial payment of a pending sale.                                                                             |
| `movement_cash_correct(...)`                                          | `movement.identify`                                                | Edits a cash movement's amount or date **before** it is attached, with a reason and audit (Q10).                                                                                                                                  |
| `movement_claim_submit(...)`                                          | `movement.claim_own` (collector)                                   | Files a claim (5.2).                                                                                                                                                                                                              |
| `movement_claim_match(...)` (internal), `movement_claim_resolve(...)` | system / `movement.identify`                                       | Match a claim to a movement; resolve a conflict by choosing one claim and withdrawing the other (5.9).                                                                                                                            |
| `movement_claim_withdraw(...)`, `movement_claim_expire(...)`          | claimant / `movement.identify`                                     | Withdraw an open claim; close one that waited too long with a reason. Expiry by age needs a scheduler (see below).                                                                                                                |
| `movement_review_clear(...)`                                          | `movement.identify`                                                | Clears `needs_review` with a reason (audited).                                                                                                                                                                                    |
| `movement_allocate(...)`, `movement_allocation_release(...)`          | `movement.identify`                                                | Create or release **installment** allocations.                                                                                                                                                                                    |
| `movement_dispose(...)`                                               | `movement.reject`                                                  | Creates `return` and `not_applicable` allocations (mandatory reason). The permission matrix and this function use the same code.                                                                                                  |
| `movement_confirm(...)`                                               | `movement.confirm`                                                 | Transfers and cash: creates `confirmed` payments after the manual confirmation (5.4). For cash the date is the declared date and custody stays `collector` until the settlement.                                                  |
| `settlement_attach_confirmed_payments(...)`                           | `settlement.update_open` + `payment.create`                        | Includes a collector's confirmed, unsettled payments (transfer and cash) in an open settlement; for cash it also receives the money (5.5).                                                                                        |
| `settlement_detach_confirmed_payment(...)`                            | `settlement.update_open`                                           | Removes a confirmed payment from an **open** settlement (settlement_id back to null; cash custody back to `collector`), the counterpart of `settlement_remove_payment`, which only annuls `pending_in_settlement` payments today. |
| `payment_override_eligibility_date(...)`                              | `movement.override_eligibility_date`                               | Audited override of a cash payment's `counts_from_date` (4.4.1).                                                                                                                                                                  |
| `movement_revert(...)`                                                | `movement.revert`                                                  | Reversal or chargeback (5.7), through the audited corrections flow.                                                                                                                                                               |
| `payer_link(...)`, `payer_unlink(...)`, `payer_purge(...)`            | `payer.manage`                                                     | Create/revoke a payer-buyer link; purge a payer account (6.3).                                                                                                                                                                    |
| `movement_recompute_status(id)` (internal)                            | -                                                                  | The single writer of `received_movements.status`, derived from allocations and payments.                                                                                                                                          |

**Expiries need a scheduler.** "Claim open for N days" and "cash unrendered for N days" are time-based. Stage 1 has no scheduler (SAN-199, Stage 2): it handles them with **reports and alerts that staff act on manually** (the inbox ageing, the open-claims list, "A rendir" ageing), and `movement_claim_expire` is called by hand. Automatic expiry arrives with the scheduler (S2-6). Thresholds are settings (a Stage 1 ticket).

**Settlement annulment.** The `annulled` settlement state exists, but **no function annuls a settlement today**. If one is added, it must detach every attached confirmed payment first (payments go back to unsettled, cash back to custody `collector`); this design does not add that function.

### 3.8 RLS and access (Proposal)

- `received_movements`, `movement_allocations`: SELECT with `movement.view` (the inbox). Not readable by collectors through the tables.
- **Collectors never read these tables.** They get narrow `SECURITY DEFINER` portal functions (`portal_my_cash_in_custody`, `portal_my_claims`, `portal_my_movements`), scoped by `is_own_collector`, returning amount, dates, operation number, status and the bond; never payer data, never concept, never another collector's movements. Same pattern as `portal_my_*` today.
- `payer_accounts`, `payer_account_buyers`: SELECT only with `payer.view` (admin, treasurer). The operator sees a movement but not who paid.
- `ingestion_events`: SELECT only with `ingestion.view` (admin).
- `movement_claims`: SELECT with `movement.view`; a collector reads its own through the portal function.
- DML revoked from `authenticated`, `anon` and `service_role` on all of them; the ingestion endpoint calls an RPC granted to `service_role`.
- The ticket that creates these tables must update `docs/rls-audit.md`, the table lists of pgTAP `091` (`updated_at` trigger) and the append-only/immutability guards, as the checklist in `docs/data-model.md` requires.

### 3.9 How the SAN-189 ledger is touched

The ledger is **not** written when a movement is created, identified or confirmed. The commission does not exist until the settlement closes (Decision 4). Entries are produced exactly as today, through `ledger_insert_entry`:

| Moment                                                                          | Ledger effect                                                                                                                                                                                                                                                         |
| ------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Movement received, identified, confirmed (transfer or cash)                     | None.                                                                                                                                                                                                                                                                 |
| `settlement_close`                                                              | Unchanged: `commission_generated` (credit), `commission_settled` (debit, cash retained), and the reference entries `cash_settled` / `transfer_received_by_firefighters` for `total_cash` / `total_transfer`. Totals now include the attached confirmed transfers.     |
| Payment annulled or reversed **before** being settled (`settlement_id is null`) | None: no commission was ever generated, so `payment_apply_correction` must **skip** the compensation (today it compensates for any `confirmed` payment through `ledger_compensation_target`). The payment is annulled, installments recomputed.                       |
| Payment annulled or reversed **after** its settlement closed                    | Existing compensations in `payment_apply_correction`: `annulment` entries referencing the original `commission_generated` / `commission_settled` (`ledger_compensation_target`), and the reference-entry offset when the closed settlement's totals change (SAN-110). |

## 4. State machines

### 4.1 Movement status (written only by `movement_recompute_status`)

```txt
unidentified
identified
partially_applied
confirmed
not_applicable
returned
reverted
```

| Status              | Derived from                                                                                                                                     | In the inbox? |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | ------------- |
| `unidentified`      | No `proposed`/`applied`/disposition allocation. May have `suggested` ones.                                                                       | Yes           |
| `identified`        | At least one `proposed` allocation, nothing applied. Bond and collector assigned. **Awaiting manual confirmation.**                              | Yes           |
| `partially_applied` | At least one `applied` allocation and a positive remainder or still-`proposed` allocations.                                                      | Yes           |
| `confirmed`         | Remainder zero, at least one `applied` installment allocation.                                                                                   | No            |
| `not_applicable`    | Remainder zero, only `not_applicable` allocations (donation or other concept). Reason required.                                                  | No            |
| `returned`          | Remainder zero, only `return` allocations. Refund reference required.                                                                            | No            |
| `reverted`          | The money is gone after application (chargeback, bank return, source reversal). Set by `movement_revert`; all its applied payments are annulled. | No            |

A mixed outcome (an installment applied and the overpayment returned) is `confirmed`: the status tells "nothing left to do".

### 4.2 Event table: what each transition does

| Event (actor)                                                                                               | From -> to                                                                                                                                                                   | Installments                                                                                                                                | Draw                                                                                                   | Commission ledger                          | Audit action                                                                      |
| ----------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | ------------------------------------------ | --------------------------------------------------------------------------------- |
| Movement received (source / manual / collector cash)                                                        | - -> `unidentified` (or `identified` if an exact rule or the cash declaration allocates)                                                                                     | none (a `proposed` allocation reserves balance, does not pay)                                                                               | none                                                                                                   | none                                       | `movement.create`                                                                 |
| Rule or person proposes an allocation                                                                       | `unidentified` -> `identified`                                                                                                                                               | reserves balance                                                                                                                            | none                                                                                                   | none                                       | `movement.identify`                                                               |
| Suggestion created (payer account, LLM)                                                                     | no status change                                                                                                                                                             | none                                                                                                                                        | none                                                                                                   | none                                       | none (stored suggestion) / `movement.suggest`                                     |
| Allocation released or corrected before confirmation                                                        | `identified` -> `unidentified` / `identified`                                                                                                                                | frees balance                                                                                                                               | none                                                                                                   | none                                       | `movement.release`                                                                |
| **Confirm** (transfer or cash; `movement.confirm`)                                                          | `identified` -> `confirmed` or `partially_applied`                                                                                                                           | creates `confirmed` payment(s) with `payment_date` = bank date; `installment_recompute_status` -> `paid`; bond financial snapshot refreshed | **Counts now, with the paid date**, for rosters generated after this moment. Frozen rosters untouched. | none (commission comes at settlement)      | `movement.confirm` + `payment.create` per payment                                 |
| Cash handed in at a settlement (5.1, 5.5)                                                                   | custody `collector` -> `bomberos`; the already confirmed cash payment gets `settlement_id`                                                                                   | none (already `paid`)                                                                                                                       | none (already counted)                                                                                 | none yet                                   | `movement.cash_received`                                                          |
| Settlement closes with the cash payment                                                                     | payment keeps `confirmed`; `rendered_at` set                                                                                                                                 | none                                                                                                                                        | none                                                                                                   | commission and reference entries, as today | `settlement.close`                                                                |
| No corresponde (`movement.reject`)                                                                          | `unidentified` / `identified` -> `not_applicable`                                                                                                                            | frees balance                                                                                                                               | none                                                                                                   | none                                       | `movement.not_applicable`                                                         |
| Return to payer (`movement.reject`)                                                                         | `unidentified` / `identified` / remainder -> `returned`                                                                                                                      | frees balance                                                                                                                               | none                                                                                                   | none                                       | `movement.return`                                                                 |
| Wrong bond found after confirmation (`reassociate_transfer` if the right bond is known, else `annul`; 5.11) | right bond known: movement stays `confirmed` (old payment `adjusted`, replacement `confirmed`, allocation re-pointed); unknown: `confirmed` -> `identified` / `unidentified` | `paid` -> `pending` through `installment_recompute_status` (and `paid` on the right bond)                                                   | See 4.3 and flow 5.11                                                                                  | Compensation only if already settled       | `payment.reassociate_transfer` or `payment.annul` (existing) + `movement.release` |
| **Reversal / chargeback** (`movement.revert`)                                                               | `confirmed` / `partially_applied` -> `reverted`                                                                                                                              | as above, per payment                                                                                                                       | See 4.3                                                                                                | Compensation only if already settled       | `movement.revert` + `payment.annul` per payment                                   |

Allocation status: `suggested -> proposed -> applied`; `suggested|proposed -> released`; `applied -> released` only through an annulment of its payment.

### 4.3 The "reverted" state and the draw (Proposal)

A reversal undoes the installment and the commission **through the audited corrections flow**, not by a special path: `movement_revert` calls `payment_apply_correction(..., 'annul', reason)` for every payment of the movement (same locks, same `installment_recompute_status`, same compensations, same audit fields as `docs/corrections.md`), then records the movement's own reversal. The payment is annulled, not deleted.

**The draw-winner case.** A frozen roster is never recalculated (`docs/state-machines.md`, Draw). Therefore:

1. The reversal never edits `draw_roster_entries` (append-only since SAN-192). The roster keeps saying the bond was eligible, because at generation time it was.
2. `movement_revert` returns, and the UI shows before confirming, an **impact list**: every roster (generated or frozen) whose entry for the affected bonds depended on the reversed payment, and every prize of those bonds with its status.
3. Policy by prize state (Proposal, Open question Q3):
   - the roster is only `generated`: regenerate it (supersede), as for any correction before the freeze;
   - frozen, prize `pending_validation` / `awarded` / `pending_delivery`: administración decides with the existing tools: `prize.annul` (admin) with a reason, or keep the prize with a documented reason. Nothing automatic;
   - prize already `delivered`: **no automatic action.** It is flagged in the report; recovery is outside the system. Delivered prizes already cannot be annulled (SAN-125).
4. The bond then shows as having a reverted payment (`financial_status_snapshot` recalculated) and the money reappears in the inbox if the reversal was "wrong bond" rather than a real loss of funds.

### 4.4 Cash (Decisions 2, 5 and 6)

Cash is a movement whose source is the collector. The money is **held by the collector** until the settlement, so Bomberos has less certainty than with a transfer. **Decision (Santi):** that does not delay the draw: cash counts from the moment the collector registers it.

- **When the movement is created:** when the collector registers the collection in the portal (5.1), or when administración enters it at the settlement on the collector's behalf. The movement is born `identified` (the collector chose the sale and installments), `custody = 'collector'`, `verification = 'declared'`.
- **When it counts:** administración confirms it with the same manual confirmation as a transfer (`movement_confirm`, Decision 3 still holds: nothing confirms itself). The payment is created `confirmed` with `payment_date` = the date the collector declared and counts for the draw from then. Administración confirms cash manually; it does **not** wait for the settlement, and in practice it usually happens in the same visit as the settlement, when the collector comes to the station and hands over the cash against the "A rendir" balance. Confirming earlier is allowed. The settlement only brings the money in (custody `bomberos`), computes the commission and prints the remito.
- **How "money held by the collector" is represented:** `received_movements where custody = 'collector'`, per collector, with `registered_at` and days held. It is the collector's **"A rendir"** view in the portal and the administración report "Efectivo en poder de cobradores", both with ageing. A cash payment whose movement is still in custody `collector` is confirmed but **not yet rendered** (`rendered_at` null).

**Administración's confirmation is the control point for cash.** Before confirming, the screen shows the collector's "A rendir" **ageing** (how much unrendered cash, how old) next to the movement, so a collector with old unrendered cash gets attention before more cash counts. The date the draw uses is `counts_from_date` (Decision 6, below; SAN-178).

**Risk.** A payment counts for a draw while Bomberos does not yet hold the cash. A collector's typo, a back-dated declaration or cash never handed in would place a buyer in a roster without money behind it.

**Mitigations (Decision):**

1. **Server-set registration time.** `received_movements.registered_at` is set by the database (`now()`), never by the caller, and is immutable.
2. **The declared date cannot be after the registration.** CHECK for `source = 'collector_cash'`: `paid_at <= registered_at`, and the portal keeps the existing rules (not in the future in Buenos Aires, not before the sale date).
3. **Full audit trail:** who registered, who confirmed, every edit of amount or date (with reason, only before the settlement, Q10), every release.
4. **Reversal if never rendered.** A cash movement still in custody `collector` after a period administración sets (default 30 days, configurable) shows as overdue in "A rendir" and in the report. If the cash is never handed in, `movement_revert` annuls the payment **through the audited corrections flow** (5.7): installment back to `pending`, no commission to compensate because none was generated, collector's debt recorded as a ledger `adjustment_in_favor_of_firefighters` if administración decides so (`commission.adjust`).
5. **Draw impact.** If the reversed payment belonged to a frozen roster, it is handled exactly like any correction after a frozen roster (4.3 and 5.11): the roster is not touched, an impact list is shown, prizes follow the existing rules.
6. **Visibility.** The collector sees its own unrendered cash with ageing; administración sees all collectors ranked by oldest unrendered cash.

Because the payment is already `confirmed`, the settlement flow for cash and transfers is the same: attach the confirmed, unsettled payments and close (5.5).
**Custody gaps (Proposal; Q15):**

- **Lost or disputed cash:** a cash movement can be marked `disputed` (flag + reason, no status change) so it stays visible and blocks the collector's settlement close until administración resolves it by revert, adjustment or recovery.
- **Partial hand-in:** the collector hands in less than declared. The allocation/payment is not split; staff correct the cash amount before attaching (Q10), or attach in full and record the difference as a ledger `adjustment_in_favor_of_firefighters` (`commission.adjust`).
- **Reverse transitions:** if a settlement is detached while open, cash custody returns to `collector`. A closed settlement is never reopened: a later cash problem is a correction (5.7). No function annuls a settlement today (3.7).

#### 4.4.1 Cash eligibility date and the administrative override (Decision 6)

- **Rule.** For a cash payment `counts_from_date = greatest(declared date, Buenos Aires day of registered_at)`, computed when `movement_confirm` creates the payment. `registered_at` is server time, so a back-dated declaration cannot make cash count for a draw that was already generated by the time it was registered. The declared date stays in `payment_date` and is what commission rule validity and the screens use. For transfers `counts_from_date = payment_date`. `draw_payment_before_cutoff` keeps taking a date and reads `coalesce(counts_from_date, payment_date)` (the one change to the draw predicate).
- **Override.** If a collector forgot to register on time, administración may move the eligibility date **back** towards the real date with `payment_override_eligibility_date`. Safeguards (Decision):
  1. A dedicated permission, `movement.override_eligibility_date`, **admin and treasurer only**.
  2. A **mandatory reason** (trimmed, at most 1000 characters), audited with old and new values (`payment.override_eligibility_date`; `counts_from_date_overridden` is set on the payment).
  3. The new date can **not be earlier than the declared date**, nor **later than the registration day** (so the override can only recover the gap between declaration and registration, never invent a new date).
  4. Allowed only while **no affected draw has a frozen roster**. An affected draw is a draw of the campaign whose cutoff day lies between the old and the new date (its eligibility for this bond would change). If any is frozen, the override is refused and the normal corrections flow applies (5.11).
  5. If the override changes eligibility for a draw whose roster is already **generated** (not frozen), it raises the SAN-182 stale-roster warning for that draw (the roster must be regenerated).
  6. Every override appears in a report ("Cambios de fecha de elegibilidad": payment, bond, collector, old and new date, reason, actor, time), also reachable from the movement.
- The override changes only `counts_from_date`; amounts, `payment_date`, commission and the ledger are untouched.

### 4.5 Payment states: unchanged, with one new path

`draft`, `pending_in_settlement`, `confirmed`, `annulled`, `adjusted` and their transitions keep their meaning (`docs/state-machines.md`, Payment). New: a payment is **created `confirmed` by `movement_confirm` after MANUAL confirmation** (transfer or cash), without a settlement. No path creates a `confirmed` payment today (3.6), so this is a new insert path with its own guard exception, not a new status. The attach RPC later sets its `settlement_id`, and `settlement_close` sets `rendered_at` and computes its commission. The `pending_in_settlement` state remains for payments entered the legacy way (`settlement_add_payment`) until the cutover (section 8.7).

### 4.6 Settlement: unchanged states

`open -> closed|annulled`, `closed -> corrected`. Closed settlements are never reopened.

## 5. Flows

Locking rule for every flow (Proposal): **settlement (if involved) -> movement(s) by id -> payments by id -> installments by id -> collector advisory lock -> ledger.** Today `settlement_close` locks the settlement, then payments, then installments (id order), then the advisory lock hashed from campaign and collector (`hashtextextended(campaign||collector, 68)`), then writes the ledger. The movement lock is new and sits between the settlement and the payments. `movement_confirm` never takes a settlement lock. Every function that touches movements, payments and installments must be reviewed against this order (it is not assumed to be safe), and the concurrency tests of the settlement flow must be extended.

### 5.1 Cash collection

1. The collector registers the collection in the portal (today `portal_payment_submit`: own sale, own installments, amount, declared date not in the future and not before the sale date, idempotent by `request_id`).
2. **Proposal:** for `p_payment_method = 'cash'` the function now creates a `collector_cash` movement (`method = 'cash'`, `custody = 'collector'`, `collector_id` from the session, `paid_at` = declared day, `registered_at` = server time, `verification = 'declared'`) plus a `proposed` allocation per installment, instead of a `draft` payment. The collector note moves to the movement. Reservation of installment balance moves to the allocation (3.2). Idempotency by `request_id` stays (`payment.collector_submit` audit action, now on the movement).
3. **The initial payment of a pending sale** (`portal_sale_submit`, SAN-177, `p_allow_pending`): it creates the cash movement and allocation against the pending sale. The allocation exists, but **the movement cannot be confirmed until the sale is confirmed** (`sale_review_internal`, `sale.create`), exactly as the draft today cannot be attached before. That queue is the SAN-179 problem (8.3).
4. Administración sees the movement in the inbox as `identified`, custody `collector`, with the collector's "A rendir" ageing, and confirms it as in 5.4: payment `confirmed` with the declared date, installment `paid`, the draw counts it with `counts_from_date` (4.4.1). In practice this usually happens at the visit where the collector renders.
5. When the collector hands in the cash, administración includes it in a settlement (5.5): `custody = 'bomberos'`, `settlement_id` set, commission computed at close.
6. If the cash is not handed in within the period, 4.4 mitigation 4 applies.
7. SAN-156 parity: `settlement_close` still raises `FF156` while the collector has declared cash that administración has neither confirmed nor rejected. Rejecting is `movement.reject` with a reason, shown to the collector as today's "Rechazado".

### 5.2 A transfer claimed by the collector

Used when the buyer (or a third party) transferred and the collector holds the receipt (WhatsApp).

1. In the portal the collector enters the **typed receipt data**: operation number (preferred) or amount + date + time, and picks sale and installments. No file (Q1).
2. `movement_claim_submit` stores the claim (`open`), idempotent by `request_id`, unique by (collector, normalised operation number).
3. The system looks for a movement:
   - by `(receiving_account, operation_number)`; if exactly one -> `matched`;
   - without operation number: same gross amount, `paid_at` within a configurable window (default +-24 h), not already allocated; **exactly one** candidate -> `matched`; zero -> stays `open`; several -> stays `open` and goes to administración as ambiguous.
4. On `matched`: the movement gets a `proposed` allocation from the claim (`method = collector_claim`), `collector_id` from the sale, and becomes `identified`. If a deterministic rule or the concept already proposed a different bond, `needs_review` is set (conflict) and nothing is proposed until a person decides.
5. If the movement has not arrived yet (the statement or email comes later), the claim waits. When the movement arrives (flow 5.3), the matcher runs for open claims. A claim open for N days (configurable) alerts administración, and `expired` ones are closed with a reason.
6. The collector **cannot** read the inbox or find other movements. A claim reveals nothing: the collector learns only whether its own claim matched.

**What happens to collector transfer submissions today.** `portal_payment_submit` already accepts `transfer` and creates a `draft` payment. In the new design a **collector transfer submission is a claim**, not a payment: for `transfer` the portal form creates a claim (above) and no draft payment. Existing transfer drafts at the cutover follow 8.7. The initial payment of a pending sale paid by transfer is a claim attached to that pending sale and waits for both the movement and the sale confirmation.

### 5.3 A transfer from statement, email or Mercado Pago

1. The source delivers an event. The endpoint (Stage 2, SAN-199) only authenticates it, stores the `ingestion_event` idempotently by `(source, source_ref)` and answers.
2. The worker verifies according to the source (section 7.4), then calls `movement_ingest`: it creates the movement, or finds the existing one by `(receiving_account, operation_number)` and **corroborates** it (links the event, raises `verification`, never overwrites amount or date; a mismatch sets `needs_review` and raises an alert).
3. Payer data (name, CUIT/CBU), if the source provides it, goes to `payer_accounts` (upsert by identifier) and the movement points to it.
4. Identification runs (section 6.2): exact operation-number matches may produce a `proposed` allocation; payer CUIL, DNI, known-link and amount matches produce `suggested` rows (a ranked list); nothing is confirmed.
5. The movement appears in the inbox as `identified` (bond and collector assigned) or `unidentified`. **Nothing is confirmed.**
6. Open claims are matched against it (5.2 step 5).

### 5.4 Confirmation (transfers and cash)

1. Administración opens an `identified` movement: sees amount, paid date and time, payer (if `payer.view`), concept, `verification` badge, bond, buyer, collector, installments.
2. `movement_confirm` (permission `movement.confirm`), under the locks of the section header:
   - `needs_review` must be false; campaign must be in the status current payment creation requires (align with `settlement_add_payment` at implementation); the sale must be `active` (a `pending` sale is confirmed in the same transaction by someone holding `sale.create`, mirroring `settlement_attach_collector_payment` which calls `sale_review_internal`);
   - each allocation is re-validated against the live installment balance;
   - one payment per (movement, sale): `status = 'confirmed'` (created confirmed by this function after the manual confirmation), `payment_method` = the movement's `method` (`cash` or `transfer`), `amount` = sum of the allocations (gross), `payment_date` = Buenos Aires day of `paid_at`, `paid_at`, `received_movement_id`, `confirmed_at/by`, `collector_id` = the sale's collector, `buyer_id` = the sale's buyer (not the payer), `settlement_id` null;
   - `payment_installments` rows from the allocations; allocations -> `applied` with `payment_id`;
   - `installment_recompute_status` for every installment (id order), bond `financial_status_snapshot` refreshed;
   - `movement_recompute_status`;
   - one audit row per payment and one for the movement, same `request_id`.
3. Effects: the installment is `paid`; the draw counts it **with the paid date** (the payment is `confirmed` and `payment_date` is on or before the cutoff day). The commission does not exist yet.
4. A payment dated before the sale date (the buyer paid before the sale was registered): the portal rejects such dates today; for movements the date is the bank's and cannot be edited. **Open question Q7.**

### 5.5 The settlement with movements

Today: the operator adds payments one by one (`settlement_add_payment`, `settlement_attach_collector_payment`) and closes. `settlement_totals` reads only `pending_in_settlement` payments of the settlement (commissions from the same set), and `settlement_close` computes the totals **before** it sets those payments `confirmed`. Proposal:

1. Administración opens the settlement of a collector (unchanged).
2. A new action **"Incluir todo lo pendiente"** lists, for that collector and campaign, the **confirmed payments with no settlement**: transfers and cash (both already counted for the draw), with ageing and an estimated commission. For cash administración checks the money received per movement. Attach sets `settlement_id` (null -> value, once), keeps `confirmed`, and for cash sets `custody = 'bomberos'` (audit `movement.cash_received`). One click, still one RPC per item inside one transaction, in id order. Cash that was confirmed but not handed in simply stays out and keeps ageing in "A rendir". **Proposal (Q14):** the next settlement does not auto-include anything; the list is shown preselected and staff click.
3. **Detach:** an attached confirmed payment can be removed from an **open** settlement (`settlement_detach_confirmed_payment`, 3.7). It goes back to unsettled; cash custody returns to `collector`. This is separate from `settlement_remove_payment`, which today only annuls `pending_in_settlement` payments. A closed settlement is never reopened. Annulling a settlement (state exists, no function) would detach everything first.
4. `settlement_totals` (extended) sums **every payment of the settlement** (`pending_in_settlement` and attached `confirmed`), for amounts, commissions on **gross** using the rule valid at each `payment_date`, and the balance.
5. `settlement_close` (extended): confirms any `pending_in_settlement` payments (legacy path), computes totals over all attached payments, refreshes the bond snapshots, sets `payments.rendered_at = closed_at`, writes the ledger entries (3.9). The precondition "settlement has no pending payments" becomes "at least one payment attached": a settlement made only of already confirmed payments must be closable.
6. The remito (`docs/documents.md`) lists installment by installment, separating cash and transfer, with the **operation number** of each transfer from `received_movements.operation_number`, and per row "pagado el X, rendido el Y".
7. Provider fees never appear in the settlement: commission is on gross and Bomberos absorbs the fee (Decision).
8. Closed settlements stay immutable. A later change goes through `settlement_correct` / `payment_apply_correction` as today.

### 5.6 Refund or return to the payer

Money that is not owed to a raffle (wrong amount, double payment, a buyer asking back before it was applied).

1. Administración records an allocation `kind = 'return'` with amount, reason and the refund reference (the bank operation that sent the money back, executed outside the system).
2. If the movement was `unidentified` or `identified` and the whole amount is returned: status `returned`. A partial return leaves a remainder (overpayment, 5.8).
3. If the movement was already `confirmed` and the buyer wants the money back, that is a **reversal** (5.7), not a return: first the payment is annulled through the corrections flow, then the refund is recorded.
4. Stage 2: when a source reports the outgoing refund (e.g. a Mercado Pago refund event), it is matched to the return allocation or creates a proposed reversal. In Stage 1 it is all manual.

### 5.7 Reversal or chargeback

1. A source reports it (Stage 2) or administración registers it (Stage 1): `movement_revert(movement, reason)`, permission `movement.revert`.
2. For each applied payment, `payment_apply_correction(..., 'annul')` runs (same code path as `docs/corrections.md` "Incorrectly loaded payment"): payment `annulled`, installments recomputed (`paid -> pending`), bond snapshot refreshed, and, if the payment was in a closed settlement, compensating ledger entries (`annulment`) and the settlement's correction record, **without editing the closed settlement**. If the payment is confirmed but unsettled (`settlement_id is null`), no ledger entry exists and `payment_apply_correction` skips the compensation (3.6). A payment attached to an open settlement is first detached (5.5).
3. The movement becomes `reverted`; the impact list for rosters and prizes is shown and stored in the audit (4.3).
4. The collector's portal shows the payment as annulled with the reason, never the payer.
5. Cash never handed in is reverted the same way (4.4, mitigation 4). The movement keeps its history; the debt of the collector, if any, is a separate manual ledger adjustment.

### 5.8 Overpayment

1. The movement is larger than what its allocations cover (the buyer paid two installments and a little more, or an odd amount).
2. Confirmation applies the proposed allocations; the **unallocated remainder stays on the movement**, which is `partially_applied` and stays in the inbox. No buyer current account, no balance carried to the buyer.
3. Administración later decides, each as an allocation: another bond of the buyer, the next installment, `return` (refund), or `not_applicable` (donation/other concept). When the remainder reaches zero the movement is `confirmed`.
4. An underpayment is a partial application to the installment, as the system already allows; the installment stays `pending`.
5. The "unique cents" signal (Open question Q4) must not create remainders that nobody can resolve: a tolerance setting treats a remainder below a threshold as the identification tag.

### 5.9 Two claims for the same movement

1. Two collectors (or a collector and administración) file claims that match the same movement (or the same operation number).
2. **Both** claims become `conflict`, the movement gets `needs_review` with the reason, and **no allocation is proposed** from either. The movement cannot be confirmed while `needs_review` is true.
3. Only administración (`movement.identify`) can resolve it: pick one claim (`matched`; the other `withdrawn` with a reason) or allocate by hand. Audit records both claims and who resolved it.
4. This is the defense against a collector claiming someone else's transfer. Neither collector sees the other's claim.

### 5.10 A payment for several bonds

1. One movement, several allocations: each to its sale and installments (different buyers allowed).
2. `sum(allocations) <= gross_amount`. Confirmation creates **one payment per sale** (payments are per sale), all with the same `received_movement_id`, `paid_at`, `payment_date`, `confirmed_at`.
3. The collector of each payment is that sale's collector. One transfer can therefore end up in two collectors' next settlements.
4. A claim names one sale; a payment for two buyers is completed by administración with a second allocation.

### 5.11 A correction after a frozen roster

1. A payment was applied to the wrong bond and counted for a draw whose roster is already frozen.
2. Two paths, unified under the existing corrections flow:
   - **The right bond is known:** `payment_apply_correction(..., 'reassociate_transfer')`. The old payment becomes `adjusted`, a replacement `confirmed` payment is created for the right sale (copying the movement link and dates, 3.6), installments recomputed, the movement allocation re-pointed. The movement stays `confirmed`.
   - **The right bond is unknown:** `payment_apply_correction(..., 'annul')` plus releasing the allocation. The movement goes back to `unidentified`/`identified` in the inbox, and the money is identified again.
3. **The frozen roster is not touched.** The two bonds' status in that roster stays as generated. Administración sees the same **impact list** as in 4.3: both bonds, the roster, any prize. The existing mechanism for exceptions is the audited administrative exception for loading winners (`docs/state-machines.md`, Draw: "Winners cannot be loaded without a frozen roster, except for audited administrative exception"); this design does not add another.
4. Prevention (SAN-182): "stale roster" warning when payments were confirmed after the roster was generated with `payment_date` on or before the cutoff (more precise with `confirmed_at`), and a warning in the inbox when `unidentified`/`identified` movements have `paid_at` before an upcoming draw's cutoff and the roster is not yet frozen.

### 5.12 "No corresponde"

1. A movement that is not a raffle payment (a donation, an unrelated deposit).
2. `movement.reject` records an allocation `kind = 'not_applicable'` with a mandatory reason; the movement becomes `not_applicable` and leaves the inbox.
3. It never reaches payments, installments or the ledger. It stays visible in the movements list and in the reconciliation (it is money received).
4. It can be reopened by releasing the allocation (audited), while no application depends on it.

## 6. Identification, permissions and privacy

### 6.1 Permissions (Proposal)

| Permission                           | Description                                                                                                                      | admin | treasurer | operator | collector | read-only |
| ------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------- | ----: | --------: | -------: | --------: | --------: |
| `movement.view`                      | See the inbox and movements (no payer data).                                                                                     |   yes |       yes |      yes |        no |        no |
| `movement.create`                    | Manual entry.                                                                                                                    |   yes |       yes |      yes |        no |        no |
| `movement.identify`                  | Allocate, release, resolve conflicts and claims.                                                                                 |   yes |       yes |      yes |        no |        no |
| `movement.confirm`                   | Confirm transfers.                                                                                                               |   yes |       yes |      yes |        no |        no |
| `movement.reject`                    | `return` and `not_applicable` dispositions (`movement_dispose`); rejecting a collector's declared cash.                          |   yes |       yes |       no |        no |        no |
| `movement.revert`                    | Reversal or chargeback (also needs `payment.annul`).                                                                             |   yes |       yes |       no |        no |        no |
| `movement.claim_own`                 | Collector's claim of a transfer (own sales only).                                                                                |   yes |        no |       no |       yes |        no |
| `movement.view_own`                  | Collector's own cash in custody, claims and statuses. Excluded from the "action implies view" rule like the other `*_own` codes. |   yes |        no |       no |       yes |        no |
| `payer.view`                         | See third-party payer data and links.                                                                                            |   yes |       yes |       no |        no |        no |
| `payer.manage`                       | Link/unlink payer accounts to buyers; purge.                                                                                     |   yes |       yes |       no |        no |        no |
| `ingestion.view`                     | Raw events and verification results.                                                                                             |   yes |        no |       no |        no |        no |
| `movement.override_eligibility_date` | Override a cash payment's eligibility date (4.4.1), with reason, before any affected roster is frozen.                           |   yes |       yes |       no |        no |        no |
| `movement.settings`                  | Thresholds and windows (claim expiry, cash ageing, matching window).                                                             |   yes |        no |       no |        no |        no |
| `movement.import` (Stage 2)          | Import a statement file.                                                                                                         |   yes |       yes |       no |        no |        no |

Notes:

- The matrix follows the current roles: the operator already holds `payment.create` and `settlement.update_open`; the treasurer closes settlements and corrects. Per `docs/permissions.md`, any new `.view` is implied by action permissions (SAN-93, pgTAP `017`), and the new `*_own` codes are excluded from that rule.
- Confirming and attaching to a settlement are different permissions on purpose: confirming counts for the draw, settling pays commission.
- Whether the person who identified may also confirm is Open question Q8 (recommendation: allowed in Stage 1, both audited).
- Collectors hold no table access to movements. Everything they see goes through `movement.view_own` portal functions.

### 6.2 Identification (Proposal)

**The payer's CUIL/CUIT is the primary matching key, not a foreign key.** The payer is not always the buyer, so a CUIL match only ever proposes a buyer; it never assigns one by itself. Everything below produces **suggestions**; confirmation stays manual (Decision 3). Only an exact operation number against an open claim, or an exact bond number in the concept validated by amount (rules 1 and 8), may create a `proposed` allocation, and even that waits for confirmation.

Matching order, run when a movement is ingested or its payer changes:

| #   | Signal                                                                                                                                                                                                                                                                      | Result                                                                                         |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| 1   | **Exact operation number** (against an open claim, or an already known movement).                                                                                                                                                                                           | Strong. May propose the claim's allocation.                                                    |
| 2   | **Payer CUIL = `buyers.tax_id`**, both normalised with `normalize_identification` (SAN-187). The check digit is validated with `isCuitCheckDigitWrong`; a wrong digit lowers confidence and is shown.                                                                       | Candidate buyer: "the payer is the buyer".                                                     |
| 3   | **DNI inside the CUIL** (the middle 8 digits of an 11-digit CUIL/CUIT) = `buyers.document_number`.                                                                                                                                                                          | Candidate buyer: "the payer is the buyer (by DNI)". Weaker than 2 (different prefix or digit). |
| 4   | **Known `payer_account_buyers` link** (this account paid for buyer B before, possibly a third party).                                                                                                                                                                       | Candidate buyer(s): "this payer paid for B on 3/11".                                           |
| 5   | **Amount -> bond and installments.** Given a candidate buyer: a single bond with debt suggests the installments by amount (one installment, several consecutive ones, or the remaining balance); several bonds rank by exact amount match, then oldest overdue installment. | Candidate sale + installments.                                                                 |
| 6   | **Bond number in the concept**, validated against the open installments and the amount.                                                                                                                                                                                     | Extra signal; raises the rank of candidates, can stand alone as a candidate when valid.        |
| 7   | **"Unique cents"** (Q4).                                                                                                                                                                                                                                                    | Extra signal only.                                                                             |
| 8   | **Optional assistant (LLM)** for fuzzy cases, below.                                                                                                                                                                                                                        | Suggestion only.                                                                               |

Outcome:

- **Several candidates:** a **ranked list** shown to administración with the reason of each (which signals matched). The person picks one, edits, or allocates by hand.
- **No candidate:** the movement stays `unidentified` ("sin identificar").
- **Resolving a movement records the link**: when a person confirms an allocation for a movement that has a payer account, the pair `payer_account` <-> buyer is created or reinforced in `payer_account_buyers`, so the next transfer from that account is suggested. A person can revoke a link; a revoked link is never suggested again.
- The matching is deterministic and explainable. Candidates exclude annulled sales, buyers with no sale in the movement's campaign (when known), and anything the viewer's permissions hide.
- `buyers.tax_id` and `buyers.document_number` are **not unique** (legacy duplicates, `docs/data-model.md`): rules 2 and 3 can return **several buyers** for one CUIL. That is why the result is a ranked list and never an assignment.
- The CUIL is **often missing** (Mercado Pago transfers were observed with empty payer data; cash never has one). Then rules 2 to 4 do not apply, and rules 1, 5 and 6 (operation number, amount, concept) and the collector claim carry the load.

Optional assistant (LLM), proposal only:

- input is **masked**: no names, CUIT, CBU, no free text beyond the masked concept; candidates are given as bond number, due amount and due date;
- output is a schema-validated suggestion (candidate id, confidence, reason) that is re-checked by the deterministic validator (the bond exists, the amount is plausible) and stored as `suggested` with `method = assistant_suggestion`;
- it never writes `proposed`, never confirms, never sees payer data, and its absence changes nothing.
- **Jev (TypeSafe)** only as an **anonymized pilot**: sample data stripped of personal information, outside production, evaluated against the manual decisions already taken.

Every suggestion shows its reason to the person who accepts it, and every accepted or dismissed suggestion is audited.

**Worked example: a daughter pays her father's bond.**

1. Marta García (CUIL `27-30111222-4`) transfers $12,000 to Bomberos' account and writes "bono 0123" in the concept. Her father, Pedro Sánchez (DNI 12.345.678, `buyers.tax_id` empty), owns bond 0123 with installments 3 and 4 pending, $6,000 each.
2. The source (an email, in Stage 2; manual entry in Stage 1) stores the event and creates the movement `unidentified`, with a `payer_accounts` row for CUIL `27301112224`. Check digit is valid.
3. Rule 2: no buyer has that CUIL as `tax_id`. Rule 3: the middle 8 digits are `30111222`, no buyer has that DNI. Rule 4: no known link (first time). So the payer is **not** a buyer, as expected.
4. Rule 6: the concept says "0123" and the bond exists; rule 5: $12,000 = installments 3 + 4 of that bond. A single candidate: bond 0123, installments 3 and 4, collector of that sale. The movement becomes `identified` with that proposal (or stays `unidentified` with a `suggested` row if the concept had been ambiguous).
5. Administración sees: "Pago de M. G. (CUIL ...), bono 0123 de Pedro Sánchez, cuotas 3 y 4, cobrador X" and **confirms manually**. The payments are confirmed with the bank date.
6. Confirmation records `payer_account_buyers (Marta García's account, Pedro Sánchez)`. Next month, a transfer of $6,000 from the same CUIL with no concept shows Pedro Sánchez's bond 0123, installment 5, as the top suggestion, and still waits for confirmation. If Marta one day pays for another buyer, the person picks that buyer instead and a second link is recorded.

### 6.3 Privacy of third-party payer data (Proposal)

The payer is often not a buyer and has no relationship with Bomberos. Law 25.326 (personal data protection) applies; the points below are design proposals for a minimum, to be validated with the contador and the institution's legal advice (Q5).

- **Minimum collected:** name, CUIT/CUIL and account identifier, only if a source provides them. No address, phone or documents.
- **The payer CUIL** is third-party data: stored normalised, visible only with `payer.view` (admin, treasurer), never returned by operator, collector or portal functions, never copied to payments, remitos or exports. Matching against `buyers.tax_id` and `document_number` is done inside the database; the screen shows the match reason, not the payer's identifier, to users without `payer.view`.
- **Where:** only `payer_accounts` (and the raw ingestion payload, which is purged). Movements carry a foreign key, nothing else. `concept` is limited to 200 characters and visible only with `movement.view`.
- **Who:** `payer.view` (admin, treasurer). **Never** in the collector portal, never in remitos, never in exports for the collector, never in the draw roster snapshots.
- **Retention (to be confirmed):** raw payload purged after 90 days (the hash stays). `payer_accounts` never linked to a buyer purged 12 months after `last_seen_at`. Linked accounts kept while the campaign is open and for the period the accountant/legal advice sets. Purge replaces identifier and name with null, `status = 'purged'`, `purged_at`, and is audited. A purge request (access/suppression) is a manual audited action by `payer.manage`.
- **Logs and exports:** payer data is excluded from backup exports by default (section 8.5) and from application logs.

### 6.4 Source contract summary

Section 7.

## 7. The source contract

### 7.1 What every source must provide

| Field                                   | Required                 | Notes                                                                       |
| --------------------------------------- | ------------------------ | --------------------------------------------------------------------------- |
| `source`                                | yes                      | One of the enum.                                                            |
| `source_ref`                            | yes                      | Stable, unique per source. See 7.2.                                         |
| `gross_amount`, `currency`              | yes                      | Currency must be `ARS`; anything else goes to `failed`.                     |
| `paid_at`                               | yes                      | With time zone if known; `paid_at_precision` says whether the time is real. |
| `direction`                             | yes                      | `in`. Anything else is stored as an event and `ignored` in Stage 1.         |
| `operation_number`, `receiving_account` | when the source has them | Needed for cross-source dedup.                                              |
| `provider_fee`                          | optional                 | Only informational.                                                         |
| `payer`                                 | optional                 | Name, tax id, account. Never required to create a movement.                 |
| `concept`                               | optional                 | Raw text of what the payer wrote.                                           |
| `raw`                                   | yes                      | The raw event, stored in `ingestion_events.payload`.                        |
| `evidence`                              | yes                      | What was checked to authenticate it (7.3).                                  |

A source **never** provides, and the core never trusts: `collector_id`, `sale_id`, `campaign_id`, status, or anything about who the buyer is. Those come from identification.

### 7.2 Idempotency keys

| Source           | `source_ref`                                                                                          |
| ---------------- | ----------------------------------------------------------------------------------------------------- |
| `manual`         | Generated uuid; dedup is by `(receiving_account, operation_number)` when typed.                       |
| `collector_cash` | The submit `request_id`.                                                                              |
| `bank_statement` | Bank operation number when present; otherwise hash of (account, date, amount, description, sequence). |
| `email`          | `Message-ID` header; hash of the body when absent.                                                    |
| `mercadopago`    | Mercado Pago payment id.                                                                              |
| `legacy`         | `legacy:<payment id>`.                                                                                |

Repeated delivery inserts nothing. Two **different** sources describing the same transfer converge on the same movement through `(receiving_account, operation_number)` and raise `verification`; if no operation number exists, the amount/time window match is only a suggestion to a person, never an automatic merge.

### 7.3 Verification levels

| Level                 | Meaning                                                                               | Examples                                                         |
| --------------------- | ------------------------------------------------------------------------------------- | ---------------------------------------------------------------- |
| `unverified`          | A person typed it. No independent evidence.                                           | Manual entry, transfer claim without a matching source           |
| `declared`            | The collector declares cash. Only possible evidence is the collector's word.          | `collector_cash`                                                 |
| `authenticated`       | A message authenticated as coming from the bank/provider, but not the account itself. | Email with valid DKIM, SPF and DMARC from an allow-listed sender |
| `provider_confirmed`  | Bomberos' system fetched it from the provider by id with its own credentials.         | Mercado Pago payment fetched by id                               |
| `statement_confirmed` | It appears in the bank statement of the receiving account.                            | Imported statement line                                          |

**Proposal:** the final verification is the **bank statement** (Santi's earlier position). A movement may be confirmed at any level (Stage 1 only has `unverified`/`declared`), but the UI shows the level, and a report lists confirmed payments whose movement is still not `statement_confirmed` after N days. This avoids blocking Stage 1 while keeping the control (Q2).

### 7.4 Verification and trust per source (Proposal)

- **Never trust a payload.** Mercado Pago: validate the webhook signature **and** fetch the payment by id with the server-side token before creating anything; the webhook body only says "look at id X". Email: only from allow-listed senders, require valid DKIM aligned with the sender domain, SPF and DMARC pass; reject forwarded or reply-to tricks by reading the authentication results of the receiving server; parse with a per-sender parser versioned in `parser_version`; amounts and dates sanity-checked (positive, not in the future, plausible window). Statement: file checksum recorded, each line an event.
- A parse failure or a failed check stores the event as `failed` and alerts; it never creates a movement.
- Secrets (MP token, mailbox credentials) are server-side only, never in the repo, comments or browser.
- Endpoints and schedulers need a deployed, publicly reachable app and a job runner: **SAN-199** (initial recommendation: `adapter-node` in a container, Supabase cloud, `pg_cron`). Stage 1 has **no public endpoint**.

## 8. Impact on existing features

### 8.1 Settlements

See 5.5 and 3.6: `settlement_totals` and `settlement_close` read every attached payment (not only `pending_in_settlement`); the "no pending payments" precondition becomes "at least one payment attached"; `payments.settlement_id` assignable once on a confirmed payment and detachable while the settlement is open; `rendered_at`; remito with operation number; SAN-156 block extended to declared cash not yet confirmed or rejected. There is no function that annuls a settlement; if one is added it must detach first. The `settlement_correct` and SAN-110 paths (closed-settlement totals) are unchanged.

### 8.2 Collector portal (SAN-147, SAN-177)

- "Registrar cobro" in **cash** produces a movement (5.1); the statuses the collector sees ("Enviado", "En rendición", "Confirmado", "Rechazado") are kept, derived from movement and payment state.
- "Registrar cobro" by **transfer** becomes a claim (5.2). The collector sees the claim status (open, matched, conflict) but nothing about the movement beyond its own claim.
- The **initial payment of a pending sale** (`portal_sale_submit`, SAN-177) keeps working: cash creates a movement against the pending sale, transfer creates a claim; neither can be confirmed until staff confirm the sale.
- New: "Efectivo en mi poder" ("A rendir", with ageing).
- `portal_own_installments` keeps its confirmed/pending amounts; "pending" must also include the collector's own `proposed` allocations and open claims, or the portal would show the installment as free to collect twice.
- The collector never sees the inbox, payer data, other collectors' movements or whether a transfer exists that it did not claim.

### 8.3 Draws (SAN-178, SAN-179, SAN-182)

- `draw_payment_before_cutoff` and the eligibility domain code change in one place only: they read `coalesce(counts_from_date, payment_date)` and still take a date (Decision 6).
- **SAN-178** is central for cash (the eligibility date of cash and the backdating risk). It is addressed by `registered_at`, `counts_from_date` and the audited override (4.4.1); coordinate the SAN-178 ticket with this design.
- **SAN-179:** a movement allocated to a **pending sale** cannot be confirmed until the sale is confirmed. That waiting queue is exactly SAN-179's problem, so its alert should cover movements waiting on a pending sale.
- **SAN-182** (stale-roster warning) can ship **first**: `confirmed_at` makes it more precise but is not a prerequisite. This design adds the inbox warning (5.11) and the dashboard figure "movimientos sin confirmar con fecha anterior al corte".
- Frozen rosters are never touched by any flow in this design (4.3, 5.11). `dashboard_at_risk_bonds` benefits automatically (same predicate).

### 8.4 Reports and exports

- New operational reports: **inbox aging** (unidentified/identified by age, prioritising `paid_at` before an upcoming cutoff), **efectivo en poder de cobradores** (custody `collector`), **settlement delay** (days from `paid_at` to `rendered_at`, per collector), **confirmed but not statement-verified**, **movements vs payments reconciliation** (gross of movements = applied allocations + returns + not applicable + remainder).
- Existing `report_payments_by_date` (by `payment_date`) now reads the real payment date for movement payments. The dashboard's "cash and transfers" figures keep summing payments.
- New permissions gate the new reports (`movement.view` + `report.view_financial`). Exports follow SAN-87/90 rules and **exclude payer data**.
- New: **confirmed but unsettled payments** report (transfers and cash): per collector, amount, ageing since `confirmed_at`, estimated commission (computed with current rules at `payment_date`, flagged as an estimate because rules can change before the settlement). Whether the next settlement auto-includes them is Q14 (recommendation: no, it lists them preselected).

### 8.5 Backups and operations

- New tables join the backup exports (`src/lib/domain/backup-exports.ts`, `scripts/reconcile-backup.sql`, `docs/backup-operations.md`). Payer tables and raw payloads are excluded from the default export (or exported only with `payer.view`-level approval), and the restore doc says purged data stays purged.
- `reconcile-backup.sql` gets a check: payments of movements vs allocations; movements by status vs allocations.
- Purge jobs (payload, payer accounts) are explicit audited functions; scheduling them needs SAN-199.

### 8.6 Corrections

`payment_apply_correction` and `payment_correction_commission` **change** (3.6): skip compensation for unsettled payments; replacements copy the movement fields; the movement status is recomputed and the allocation released or re-pointed; `correct_method` interacts with the immutable `movement.method`; `reassociate_transfer` keeps the original method. The correction types and the audit fields stay the same. `payment_certificate_legend` (`20270106000000`) keeps working because it reads the audit rows.

### 8.7 Migration of existing `payments` (Proposal; Q6)

Recommendation: **backfill**, so the register really is the single source of truth. The backfill **does** write payment rows: it sets `payments.received_movement_id` (and `paid_at` where known) on existing payments. It does not change amount, status, dates, installments, draws or the ledger.

1. One `legacy` movement per existing payment of campaigns that are not `closed`/`annulled`: `source = 'legacy'`, `source_ref = 'legacy:<payment id>'`, `gross_amount = payment.amount`, `method = payment.payment_method`, `paid_at` = the payment's date at the start of its Buenos Aires day with `paid_at_precision = 'date_only'`, `verification = 'unverified'`, `custody = 'bomberos'` (cash already settled) and status from the payment (`confirmed` -> `confirmed`). `annulled` and `adjusted` payments are not backfilled.
2. One allocation per `payment_installments` row, `applied`, `method = manual`, `payment_id` set; then `payments.received_movement_id` set.
3. **In flight at the cutover**, by payment status:
   - `draft` with `submitted_by_collector`: cash becomes a movement in custody `collector` with `proposed` allocations, the draft is annulled with reason "migrated to movement" (a rejected-draft shape, allowed by the CHECK). A **transfer** draft becomes an open claim. The original `request_id` and its `payment.collector_submit` audit row are kept and the new movement stores the same `request_id`, so a retried submit from before the cutover is still answered idempotently.
   - `pending_in_settlement`: not converted. The settlement closes the legacy way; `settlement_close` stays compatible with payments that have no movement. Each gets a legacy movement at the close (by the backfill script) so the register stays complete.
   - `confirmed` in an open settlement: backfilled as above.
   - **FF156** mid-flight: while drafts exist the close is blocked as today; the cutover is done when no collector has an unprocessed draft, or the drafts are converted first, never half-way.
4. Closed campaigns are not backfilled: their payments keep `received_movement_id = null` and a reconciliation report treats them as pre-register.
5. **Cutover safety:** a feature flag (movements UI and new RPCs off until the backfill is verified), **dual-run** for one settlement cycle (legacy `settlement_add_payment` still works; the new path is used for new money), and a **reconciliation check before cutover**: per campaign, sum of confirmed payments equals sum of applied movement allocations, counts per status match, no payment of a non-closed campaign without a movement. The check blocks the switch.
6. A verification script in the `scripts/verify-san-NNN-migration.sh` style, run with `pnpm db:slot`: resets to the migration before, inserts legacy-shaped payments (drafts, pending, confirmed, annulled, adjusted), applies, asserts counts and sums inside a rolled-back transaction, prints a report.

## 9. Open questions

| #   | Question                                                                                                                                                                                                                                                                                                                                                                                                                          | Recommendation                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| --- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Q1  | **Receipt attachments.** Do we store the receipt file (image/PDF)? Santi leans against it. To discuss with Juani and Juan.                                                                                                                                                                                                                                                                                                        | **Do not store files.** Our register is the source of truth; a file is duplicated data and personal data of a third party. Store typed receipt data (operation number, amount, date and time) on the claim/movement for matching and dedup. Verification comes from an authoritative source (statement, MP, signed bank email). If audit or disputes later need the file, add it as a separate, access-restricted feature. Ask administración whether any current need (claims, accounting) is not covered by operation number plus statement.                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| Q2  | **Can an unverified movement be confirmed?** (Stage 1 has only unverified and declared.)                                                                                                                                                                                                                                                                                                                                          | Yes, with the level shown, plus a report of confirmed payments not statement-verified after N days (default 7) and an alert when a later statement contradicts it.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| Q3  | **Reversal after a draw.** What happens if a reversed payment belonged to a frozen roster, and to a winner?                                                                                                                                                                                                                                                                                                                       | Never edit a frozen roster. Show an impact list. Before delivery: administración decides (annul prize with reason or keep with reason). After delivery: report only, handled outside the system. Needs Juan's confirmation of the business policy.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| Q4  | **"Unique cents" trick.** Amounts such as 12,000.37 identify a request but create a remainder over the installment value.                                                                                                                                                                                                                                                                                                         | Use only as a signal. Define a tolerance (default: remainder below $1 is the tag, not an overpayment) or drop it if the tolerance complicates reconciliation. Not in Stage 1.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| Q5  | **Retention periods and legal basis.** Ley 25.326 minimisation versus accounting record keeping.                                                                                                                                                                                                                                                                                                                                  | Keep the proposed minimums (payload 90 days, unlinked payer accounts 12 months) and have the contador and legal advice set the period for linked payers and confirmed movements. Do not ship Stage 2 sources before it is answered.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| Q6  | **Backfill legacy payments as movements?**                                                                                                                                                                                                                                                                                                                                                                                        | Yes for non-closed campaigns (8.7), tagged `legacy`/`unverified`. Alternative: no backfill, with reports that union payments without movement. Backfill is cleaner for "single source of truth"; confirm with Santi.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| Q7  | **Payment dated before the sale** (buyer paid before the sale was registered), or for a still-`pending` sale.                                                                                                                                                                                                                                                                                                                     | Allow confirming when the sale is `active` and the bank date is before the sale date, with an explicit warning and audit (the date is the bank's, not editable). A `pending` sale is confirmed first by someone with `sale.create`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| Q8  | **Four-eyes:** must the confirmer differ from whoever identified?                                                                                                                                                                                                                                                                                                                                                                 | Not enforced in Stage 1 (the team is small); both are audited. Add a setting later if treasury asks.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| Q9  | **Commission and rule validity by payment date.** Commission rules are chosen by `payment_date`; for transfers that is now the bank date, not the settlement. Who earns the commission when a buyer transfers without going through the collector?                                                                                                                                                                                | Keep `payment_date` for rule validity (consistent with the draw). Commission goes to the sale's collector, as today. Confirm both with Juani and Juan (Juan's earlier question 7 on #219 is still unanswered).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| Q10 | **Cash difference.** The collector declares 10,000 but hands in 9,000.                                                                                                                                                                                                                                                                                                                                                            | Allow staff to correct the cash movement's amount/date before it is attached, with a reason and audit, and keep the original declared amount in the audit. After attach, the existing correction flow applies.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| Q11 | **Several receiving accounts, and the outgoing movements** (provider withdrawals, refunds).                                                                                                                                                                                                                                                                                                                                       | Model `receiving_account` from day one. Do not store withdrawals as movements; refunds are `return` allocations (Stage 1) and linked outgoing events (Stage 2). Ask administración which accounts exist (which bank, which alias).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| Q12 | **Provider fee accounting.** Bomberos absorbs the fee, but accounting must record it.                                                                                                                                                                                                                                                                                                                                             | Store `provider_fee` on the movement and add it to the reconciliation report; do not touch payments or commission. Validate with the contador (SAN-197 already lists it).                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| Q13 | **Allocation to a different campaign than the payer intended** or a closed campaign.                                                                                                                                                                                                                                                                                                                                              | One movement, one campaign; confirming requires an active campaign (align with `settlement_add_payment`). Others go to `not_applicable`/`return` with a reason.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| Q14 | **To analyse in depth with Juani before S1-3 and S1-7 start (they depend on its resolution).** "confirmed outside a settlement" versus "keep pending-to-render plus a separate counts-for-draw / rendered fact".** The proposal creates `confirmed` payments with no settlement. The alternative keeps payments `pending_in_settlement` until a settlement and adds a separate fact (`counts_for_draw_from`) that the draw reads. | **Keep the proposal (confirmed outside a settlement).** Pros: SAN-194 stays true as written (installment status derives from `confirmed` payments, no second source of paid-ness); draw, reports and `portal_own_installments` keep one predicate; the guards change in two places. Cons: `payments_draft_settlement_consistent` is relaxed; `settlement_totals`, `settlement_close`, `payment_apply_correction` and `payment_correction_commission` must handle "confirmed, unsettled" (no ledger compensation to make; `payment_correction_commission` recomputes with **current** rules at `payment_date`, which can differ from what the settlement would have used, a known limitation already documented in `docs/commissions.md`). The alternative avoids relaxing the CHECK but splits paid-ness into two facts, touching SAN-194, every draw reader and every report. Also decide whether the next settlement auto-includes unsettled payments: recommendation, no (a preselected list, one click). |
| Q15 | **Custody gaps:** lost or disputed cash, partial hand-in, reverse transition when a settlement is detached or annulled.                                                                                                                                                                                                                                                                                                           | The proposals in 4.4: a `disputed` flag that blocks the collector's close, correction of the cash amount before attach (Q10) or a ledger adjustment, detach returning custody to `collector`, no settlement-annul function until needed.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |

## 10. Ticket breakdown

### 10.1 Stage 1 (no external source, no public endpoint)

Dependencies are in the second column. Each ticket carries its pgTAP tests, the audit entries and the docs update.

| #     | Depends on         | Scope (one line)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| ----- | ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S1-1  | -                  | Permissions catalog and role grants: `movement.*`, `movement.override_eligibility_date`, `payer.*`, `ingestion.view`, `movement.settings`, `*_own`; update `docs/permissions.md` and pgTAP `017`.                                                                                                                                                                                                                                                                                                             |
| S1-2  | S1-1               | Schema: `received_movements`, `movement_allocations`, `ingestion_events`, `movement_recompute_status`, immutability guards, RLS, timestamps convention, `rls-audit` doc.                                                                                                                                                                                                                                                                                                                                      |
| S1-3  | S1-2, Q14 resolved | `payments` columns and the guard changes in 3.6: `payments_guard_insert/update`, `payment_installments_guard_insert` (counts proposed allocations), relaxed settlement CHECK, partial unique index; pgTAP for every guard.                                                                                                                                                                                                                                                                                    |
| S1-4  | S1-2               | `movement_ingest` core and `movement_create_manual` (idempotency, dedup by operation number, one write path, audit).                                                                                                                                                                                                                                                                                                                                                                                          |
| S1-5  | S1-4               | Allocation RPCs: allocate, release, `movement_dispose` (return, not applicable), `movement_review_clear`, remainder rules, deterministic identification (operation number, concept bond number).                                                                                                                                                                                                                                                                                                              |
| S1-6  | S1-3, S1-5         | `movement_confirm` for transfers and cash: confirmed payments with the paid date, installments, bond snapshot, locks, audit, pending-sale rule.                                                                                                                                                                                                                                                                                                                                                               |
| S1-7  | S1-6, Q14 resolved | Settlement changes: `settlement_totals` over all attached payments, `settlement_close` precondition and `rendered_at`, attach confirmed payments, detach from an open settlement, commission on gross, remito with operation number; lock-order tests.                                                                                                                                                                                                                                                        |
| S1-8  | S1-6, S1-7         | Cash: `portal_payment_submit` creates the cash movement with server `registered_at`; `counts_from_date = greatest(declared, registration day)`; `payment_override_eligibility_date` with its safeguards (permission, reason, bounds, roster-not-frozen check, SAN-182 warning) and the override report; custody and ageing; receive cash in a settlement; FF156 parity; the `portal_sale_submit` initial payment (cash movement, transfer claim) and `portal_own_installments` counting proposed allocations. |
| S1-9  | S1-5               | Claims: `movement_claims`, submit, match, withdraw, resolve conflicts (two claims), expire by hand, open-claims report.                                                                                                                                                                                                                                                                                                                                                                                       |
| S1-10 | S1-6, S1-7         | `payment_apply_correction` changes (skip unsettled compensation, replacements copy movement fields, recompute status, method rules), `movement_revert`, impact list of rosters and prizes.                                                                                                                                                                                                                                                                                                                    |
| S1-11 | S1-6               | Payer accounts: tables, `payer.view` RLS, CUIL/DNI/known-link suggestions, link on confirm, link/unlink/purge functions.                                                                                                                                                                                                                                                                                                                                                                                      |
| S1-12 | S1-5, S1-6         | Administración UI: inbox, movement detail, manual entry form, identify/confirm/reject/return, `needs_review` handling.                                                                                                                                                                                                                                                                                                                                                                                        |
| S1-13 | S1-7, S1-8, S1-9   | Settlement UI and collector portal: "A rendir / efectivo en mi poder", register cash, claim a transfer.                                                                                                                                                                                                                                                                                                                                                                                                       |
| S1-14 | S1-6               | Draw integration: SAN-182 stale-roster warning (can ship earlier, `confirmed_at` is an enhancement), inbox warning before cutoff, dashboard figure, SAN-178 eligibility date and override report (Decision 6), SAN-179 pending-sale queue alert.                                                                                                                                                                                                                                                              |
| S1-15 | S1-6..S1-10        | Reports, exports and backups: aging, cash in custody, settlement delay, confirmed-but-unsettled with estimated commission, not-verified, reconciliation; backup export and `reconcile-backup.sql` updates.                                                                                                                                                                                                                                                                                                    |
| S1-16 | S1-2               | Settings and thresholds: claim expiry, cash ageing limit, matching window, tolerance (`movement.settings`, audited).                                                                                                                                                                                                                                                                                                                                                                                          |
| S1-17 | S1-3..S1-10, S1-16 | Migration: backfill legacy payments, in-flight drafts and transfers, feature flag, dual-run, reconciliation check, verification script, cutover checklist and rollback notes.                                                                                                                                                                                                                                                                                                                                 |

Suggested order of delivery (S1-3 and S1-7 wait for the Q14 deep dive with Juani): S1-1 to S1-6 (the core, usable with manual entry), then S1-7 and S1-8 (settlement and cash), then S1-9 to S1-12 and S1-16, then S1-13 to S1-15, and S1-17 last.

### 10.2 Stage 2 and later (listed separately)

Prerequisite for anything with a public endpoint or a scheduler: **SAN-199**. Prerequisite for any source: answers to Q5.

| #    | Scope                                                                                                                                                                                                                  |
| ---- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S2-1 | Bank-statement import (CSV/Excel/OFX): file checksum, per-line events, `statement_confirmed`, reconciliation of confirmed-but-unverified payments. Needs the bank and its export format (question for administración). |
| S2-2 | Email inbox source: mailbox ingestion, allow-listed senders, DKIM/SPF/DMARC verification, per-bank parser with tests and failure alerts, `authenticated` level.                                                        |
| S2-3 | Mercado Pago source (decided after SAN-197): webhook with signature, fetch by id, daily settlement report reconciliation, refund and chargeback events, optional.                                                      |
| S2-4 | Assistant suggestions: masked structured-output pilot, evaluated offline against manual decisions; Jev (TypeSafe) anonymized pilot only.                                                                               |
| S2-5 | QR or link per bond/installment with reference (identification by reference), if administración accepts its cost.                                                                                                      |
| S2-6 | Scheduled jobs: purge of payloads and unlinked payer accounts, open-claim expiry, alerts. Needs SAN-199.                                                                                                               |
| S2-7 | Outgoing events from sources (refunds, returns) matched to `return` allocations and proposed reversals.                                                                                                                |
| S2-8 | "Unique cents" signal with tolerance, if Q4 is accepted.                                                                                                                                                               |
