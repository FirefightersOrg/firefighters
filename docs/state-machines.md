# State machines

## Objective

Define states and allowed transitions for the main entities. Corrections must preserve traceability and avoid loss of history.

## Campaign

States:

```txt
draft
active
closing
closed
annulled
```

Transitions:

```txt
draft -> active
draft -> annulled
active -> closing
closing -> closed
active -> annulled
```

Rules:

- A closed campaign does not allow normal operations.
- A draft created by mistake is annulled, not deleted.
- A campaign can only be activated with both start and end dates set.
- Activating requires `campaign.update_rules` (it freezes the rules); starting to close, closing and annulling require `campaign.close`. Annulling requires a reason.
- Subsequent corrections require an authorized role and audit.

## Bond

Commercial states:

```txt
created
available
delivered_to_collector
sold
returned
lost
annulled
closed
```

Main transitions:

```txt
created -> available
available -> delivered_to_collector
delivered_to_collector -> sold
delivered_to_collector -> returned
returned -> available
available -> lost
delivered_to_collector -> lost
available -> annulled
sold -> annulled
sold -> closed
```

Rules:

- Manually entered simple bonds and printed patas start as `available`. Imported bonds are created only when their import session is confirmed, also directly as `available` (SAN-44 decision); `created` is currently unused.
- A bond loaded by mistake is annulled (`available -> annulled`: only while available, not while delivered to a collector) with a reason and audit; annulling requires `bond.annul`. Its participating numbers are released so they can be entered again, and the annulled bond and its numbers stay as history. The database records the status a bond was annulled from (`annulled_from_status`); only bonds annulled from `available` release their numbers.
- Bonds are delivered to collectors (and reassigned) only while the campaign is `active`, never in `draft` (product decision on #47).
- A return (`delivered_to_collector -> returned -> available`) covers the bonds of one collector at a time and issues a return note (a delivery note with reason `return`), the collector's receipt. Return and reassignment from a screen pass the collector the bonds were seen with; if one moved meanwhile, the database refuses (55000).
- `sold -> annulled` (annulling a sale) is Phase 10: the bond's numbers stay held (never released), so no other bond can take them.
- `annulled`, `lost` and `closed` have no outgoing transitions; annulled and closed bonds are immutable (except the recalculated financial status).
- Annulling a bond loaded by mistake (`bond_annul`, SAN-23) only applies to `available` simple bonds and printed patas that are not grouped into a manual pata, and only while the campaign is `draft` or `active`. Annulling a sold bond is a Phase 10 correction.
- A simple bond grouped into a manual pata keeps its commercial status but cannot be operated on its own while grouped (there is no `grouped` status).
- A manual pata is not annulled directly: ungrouping it (`bond_ungroup_pata`, `bond.create`, reason required, only while the pata is `available`) marks every membership as ungrouped and moves the pata `available -> annulled` with the same reason. Its members are free again (they never changed status).
- A manual pata leaves `available` (other than by annulment) only with all its members, and can only be ungrouped while `available`.
- A sold bond cannot be reassigned directly.
- A bond with confirmed payments can only be corrected with audited annulment.
- Loss must record responsible party, date, and reason.

## Import session

Implemented in SAN-44 (`import_sessions`, see `docs/data-model.md` and `docs/imports.md`).

States:

```txt
draft
validated
confirmed
rolled_back
cancelled
failed
```

Transitions:

```txt
draft -> validated
validated -> draft
validated -> confirmed
confirmed -> rolled_back
draft -> cancelled
validated -> cancelled
draft -> failed
validated -> failed
```

Rules:

- A session is created in `draft`, only for a `draft` or `active` campaign.
- Validating requires at least one live item and no item `pending` or in `error` (erroneous rows are fixed or soft-removed first). Adding or editing items of a `validated` session returns it to `draft`.
- Confirming requires a `draft`/`active` campaign and every live item linked to the bond it created: a `simple` item maps one-to-one to a simple bond, all rows of a `grupo_pata` map to one printed pata with one row per unit. Every bond must be `available` with a complete set of base and associated numbers (one per unit) and the base number (and pata barcode) announced by each row. Bonds are created (as `available`) only in the confirming transaction; an import bond is never created in `created`.
- `rolled_back`, `cancelled` and `failed` are final. A confirmed import is never deleted: its functional rollback annuls its bonds (SAN-47, found through the distinct `created_bond_id` of its items) and moves the session `confirmed -> rolled_back`, recording `rolled_back_at`, `rolled_back_by` and a reason. `confirmed_at` is kept.
- Validating records `validated_by`. `failed_by` is optional: only for failures caused by a person; system failures leave it null.
- Import items have their own `removed` status (soft removal), so a row is live when its status is not `removed`.
- Cancelling records who cancelled (reason optional); failing records the failure reason.

## Bond financial status

Calculated states:

```txt
no_payments
partial_payments
up_to_date
overdue
fully_paid
uncollectible
annulled
```

Rules:

- Financial status is calculated from installments and confirmed payments.
- It must not replace the commercial status.
- A bond can be `sold` and `overdue` at the same time.
- «Overdue» installments are computed (pending and past due, SAN-194), not stored; the bond's `overdue` here is the
  financial status of the bond.
- Financial status precedence is: annulled sale/plan, uncollectible mark, fully paid non-annulled
  installments, overdue unpaid installment, no applied payment, up to date, then partial payments.
- `uncollectible` is set only by hand (SAN-106): `sale_mark_uncollectible` (admin or treasurer,
  mandatory reason, audited as `sale.mark_uncollectible`) marks an active sale once and for good.
  Payments recorded afterwards keep the sale `uncollectible`.
- The mark only exists on `active` sales (CHECK `sales_uncollectible_active_check`, SAN-195).
  Buyer and collector corrections leave the sale `active` and keep the mark. A future sale
  annulment must clear the mark in the same audited operation (previous mark in the audit
  `old_value`); it does not require a prior revert.

## Sale

`sale_register` sells only a bond held by a collector (`delivered_to_collector -> sold`) in an
active campaign. The collector is the bond's current collector and custody remains open. A sale
creates one active payment plan: full payment has one installment; an installment sale uses the
campaign count and per-unit value. The first due date defaults to the Buenos Aires sale date and
each subsequent date is one calendar month later (end-of-month clamped).

SAN-177 adds collector submissions: `pending -> active | rejected`. A pending sale reserves its
own delivered bond; the bond becomes sold only on confirmation. Rejecting preserves the reason,
rejects draft collections, annuls the plan and frees the bond. Pending/rejected schedules never
enter confirmed debt, commissions, ledger or draw eligibility. Attaching the initial draft payment
confirms the sale in the same transaction (with `sale.create`); payment confirmation still requires
settlement close. The collector has no edit, annulment or correction transition.

Confirming a pending sale requires an `active` campaign; rejecting it does not. When a campaign stops
being active (`closing`, `closed` or `annulled`) with sales still pending, those sales can only be rejected
(`sale_review_internal`): treasury should confirm or reject them before closing the campaign. The
campaign home and the draw page show the pending count for that reason (SAN-185).

Sale states are `pending`, `rejected`, `active` and `annulled`. `annulled` is reserved for a future
audited sale annulment: the guard trigger allows `active -> annulled`, but no function writes it
today. There is no `corrected` sale status (removed in SAN-195): buyer and collector corrections
edit the sale in place, leave it `active` and are recorded in the audit.

## Installment

Stored states (SAN-194: only facts):

```txt
pending
paid
annulled
```

Transitions:

```txt
pending -> paid
paid -> annulled
paid -> pending   (only through a payment correction: annulment or reassociation)
```

Computed values (never stored; every reader uses the helpers `installment_is_overdue`,
`installment_is_advance` and `installment_display_status` in SQL and `src/lib/domain/installment-state.ts`
in TypeScript):

- **Vencida (overdue):** `pending` and `due_date` before today in Buenos Aires. A due date equal to today is not overdue.
- **Pagada por adelantado (paid in advance):** `paid` and the `payment_date` of its last confirmed applied
  payment is before its `due_date`.

Rules:

- An installment paid by mistake is not deleted; the associated payment is annulled.
- Only `installment_recompute_status` writes `installments.status`. It sums the applications of CONFIRMED
  payments: at least the installment amount is `paid`, otherwise `pending`; `annulled` stays. `settlement_close`
  and `payment_apply_correction` call it, so a payment waiting in an open settlement changes nothing until the
  close, and a partial payment leaves the installment `pending`.
- A pgTAP guard fails when any other function updates `installments`.

## Payment

A payment may also be created confirmed by movement_confirm after manual confirmation, without a settlement. This introduces no new status transition.

States:

```txt
draft
pending_in_settlement
confirmed
annulled
adjusted
```

Transitions:

```txt
draft -> pending_in_settlement
draft -> annulled
pending_in_settlement -> confirmed
pending_in_settlement -> annulled
confirmed -> annulled
confirmed -> adjusted
```

Rules:

- A confirmed payment is not edited directly.
- If payment method, amount, or installment changes, an annulment or adjustment is recorded.
- Confirmed payments impact draw eligibility and reports.

Legacy collector-submitted payments (SAN-147, `payments.submitted_by_collector`, retained until S1-17):

- Previously the collector registered a collection as a payment. Those existing payments remain `draft`, without settlement, with `created_by` = the collector's profile. The collector is resolved from the session, never from the input.
- A `draft` changes no installment, financial snapshot, commission or ledger entry: `settlement_close` only confirms `pending_in_settlement`. It does reserve the installment balance (every payment that is not annulled or adjusted counts), so drafts cannot exceed the installment together.
- The operator/treasurer either includes it in an open settlement of the same collector and campaign (`settlement_attach_collector_payment`: `draft -> pending_in_settlement`, then the normal close confirms it) or rejects it with a mandatory reason (`settlement_reject_collector_payment`: `draft -> annulled`, the reason is stored in `annulment_reason` and shown to the collector).
- `draft -> annulled` is only reachable through that rejection RPC (payments have no direct DML grants). `submitted_by_collector` and `collector_note` are immutable after insert.
- The collector can neither confirm, edit after sending, nor annul. What the collector sees: `draft` is "Enviado", `pending_in_settlement` is "En rendición", `confirmed` is "Confirmado" and a rejected `annulled` one is "Rechazado" with its reason.
- Unprocessed drafts block the close (SAN-156): `settlement_close` raises errcode `FF156` (`settlement has N unprocessed collector payments`, detail = N) when the collector of that settlement has at least one `draft` with `submitted_by_collector` in that campaign. Nothing is closed and nothing is written. Drafts of other collectors or other campaigns never block. Including (`settlement_attach_collector_payment`) or rejecting a draft unblocks. There is no automatic expiry: a draft waits until the operator processes it. The check runs after the settlement, payment and installment locks and the collector advisory lock (lock order unchanged). A submission committed after the check is not lost or half-applied: it stays a draft outside the closed settlement and blocks the collector's next close. The service maps FF156 to a 409 with neutral Spanish ("Hay N cobros enviados por el cobrador sin procesar. Inclúyalos o rechácelos antes de cerrar la rendición.").
- `dashboard_submitted_payments(campaign)` (permission `report.view_operational`) returns the pending drafts per collector (count, amount, the collector's oldest open settlement) for the campaign dashboard.
- Every submission, inclusion and rejection is written to `audit_log` (`payment.collector_submit`, `payment.collector_attach`, `payment.collector_reject`) with actor and `request_id`.

Collector cash (SAN-209): the portal now creates an `identified` movement with proposed allocations, no draft payment. Administration confirms it with `movement_confirm`, creating confirmed coverage before settlement. Attaching it to an open settlement is shown as En rendición; closure is shown as Confirmado. A full `not_applicable` disposition releases proposals and is shown as Rechazado. Both rejected movements and released allocations remain in history. Pending-sale cash additionally requires `sale.create` at confirmation; rejecting such a sale with `sale.create` discards its cash internally, without `movement.reject` (Santi, #236). FF156 includes identified or unidentified collector cash, and partially applied collector cash with proposed installments, alongside legacy drafts. Rejecting a pending sale withdraws its matched transfer claims and releases their proposals. Transfers create S1-9 claims. Own balances reserve proposals and open claims without changing the stored installment status.

Cash eligibility can be overridden only between declared and registration day, with the admin/treasurer permission, an audited reason, and no affected frozen roster. Generated rosters are returned as stale draw IDs for regeneration (SAN-182). Frozen rosters never change. Custody and confirmation are separate facts; collector custody remains visible with age until hand-in, except rejected, returned or reverted cash.

## Settlement

States:

```txt
open
closed
annulled
corrected
```

Transitions:

```txt
open -> closed
open -> annulled
closed -> corrected
```

Rules:

- An open settlement can be edited.
- A closed settlement is not reopened.
- A closed settlement is not edited directly.
- Any subsequent error is corrected through annulment or audited adjustment.
- Closing confirms payments, commissions, and current account entries.

## Current account entry

States:

```txt
recorded
annulled
compensated
```

Entry types:

```txt
commission_generated
commission_settled
cash_settled
transfer_received_by_firefighters
adjustment_in_favor_of_collector
adjustment_in_favor_of_firefighters
annulment
```

Rules:

- Balance is calculated from non-annulled entries that affect the balance; `cash_settled` and
  `transfer_received_by_firefighters` are reference entries and never do (SAN-107).
- `recorded -> compensated` happens only when the entries that reference it (`original_entry_id`)
  add up to its amount (SAN-108). Compensated and compensating entries cannot be annulled.
- Historical amounts must not be edited directly.

## Draw

States:

```txt
scheduled
roster_generated
roster_frozen
completed
closed
annulled
```

Transitions:

```txt
scheduled -> roster_generated
roster_generated -> roster_frozen
roster_frozen -> completed
completed -> closed
scheduled -> annulled
roster_generated -> annulled (extraordinary_full_payment only, before freeze; SAN-117; releases extras only for legacy rosters, SAN-152)
```

Rules:

- Winners cannot be loaded without a frozen roster, except for audited administrative exception.
- The frozen roster must not be dynamically recalculated.

## Prize

States:

```txt
pending_validation
awarded
pending_delivery
delivered
unawarded
annulled
```

Transitions:

```txt
pending_validation -> awarded
pending_validation -> unawarded
pending_validation -> annulled
awarded -> pending_delivery
pending_delivery -> delivered
delivered -> pending_delivery (audited delivery reversal, SAN-125)
pending_delivery -> annulled
awarded -> annulled
unawarded -> annulled
```

Rules:

- If the bond was not eligible in the frozen roster, the prize remains unawarded.
- Prize delivery must record date, user, and observations.
- Audited annulment requires `prize.annul` (admin only), a reason, and preserves
  original history. It is allowed only from pending validation, awarded, pending
  delivery, or unawarded. Delivered prizes cannot be annulled (decided in SAN-125);
  annulled prizes cannot be annulled again.
- Delivery reversal requires `prize.reverse_delivery` (seeded only for admin) and
  a trimmed 1–1000-code-point reason. It returns the prize to `pending_delivery`
  and the award from `delivered` to `awarded`, retaining its identity and original
  resolution notes. Each former delivery is archived in immutable
  `prize_delivery_reversals` with its original timestamp, actor, notes and full
  award snapshot, plus reversal timestamp/actor/reason. Redelivery starts a new
  current delivery without overwriting history; repeated reversal fails with 55000.

A received movement in `identified` or `partially_applied` may be manually confirmed when it has proposed installment allocations and does not need review. Its proposed installment allocations become applied, and its status is recomputed as `confirmed` or `partially_applied` according to the remaining balance.

A settlement may close when it has at least one attached pending or confirmed payment. Closing confirms pending payments and records the close timestamp as `rendered_at` on every live attached payment. Confirmed movement payments may be attached to an open settlement or detached from it with a reason; detaching cash operates on all payments of that movement in the settlement.
