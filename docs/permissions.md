# Permissions and roles

## Objective

Define an adaptable permission model for the MVP and future stages. The system must not depend solely on fixed role names; it must use roles as groupers of granular permissions.

## Guiding principle

```txt
Role = set of permissions
Permission = concrete system action
```

This allows changing permissions of a role without rewriting business logic, screens, or RLS policies.

## Initial roles

| Role        | Purpose                                                                          |
| ----------- | -------------------------------------------------------------------------------- |
| `admin`     | Full configuration, users, rules, and critical corrections.                      |
| `operator`  | Daily operations for bonds, buyers, sales, payments, and open settlements.       |
| `treasurer` | Settlements, commissions, current account, cash register, and financial reports. |
| `collector` | Own portfolio only, through the collector portal (`/portal`, SAN-143).           |
| `read-only` | Read-only within defined scope.                                                  |

## Granular permissions

### Campaigns

| Permission              | Description                                                                |
| ----------------------- | -------------------------------------------------------------------------- |
| `campaign.view`         | View campaigns.                                                            |
| `campaign.create`       | Create campaigns.                                                          |
| `campaign.update`       | Edit general data.                                                         |
| `campaign.update_rules` | Modify critical rules for numbering, installments, commissions, and draws. |
| `campaign.close`        | Close campaign.                                                            |

Campaign actions and the permission each one requires (enforced by the `campaign_*` SQL functions, see `docs/data-model.md`):

| Action                                                                  | Permission              |
| ----------------------------------------------------------------------- | ----------------------- |
| View list and detail                                                    | `campaign.view`         |
| Create (as draft)                                                       | `campaign.create`       |
| Edit name and dates                                                     | `campaign.update`       |
| Edit rules (numbering, installments, values, overflow, barcode); draft  | `campaign.update_rules` |
| Activate (`draft -> active`); activation freezes the rules              | `campaign.update_rules` |
| Start closing, close (`active -> closing`, `closing -> closed`)         | `campaign.close`        |
| Annul (`draft -> annulled`, `active -> annulled`); a reason is required | `campaign.close`        |

### Bonds

| Permission       | Description                      |
| ---------------- | -------------------------------- |
| `bond.view`      | View bonds.                      |
| `bond.create`    | Create bonds manually.           |
| `bond.import`    | Import or load bonds in batch.   |
| `bond.scan`      | Load or search bonds by barcode. |
| `bond.assign`    | Assign bonds to collectors.      |
| `bond.return`    | Record returns.                  |
| `bond.mark_lost` | Record loss.                     |
| `bond.annul`     | Annul bonds.                     |

Import sessions and their items (Phase 4) are readable with `bond.import` or `bond.scan`. The operator received `bond.scan` in SAN-44 (`20261125000000_operator_bond_scan.sql`).

### Buyers and collectors

| Permission                | Description                 |
| ------------------------- | --------------------------- |
| `buyer.view`              | View buyers.                |
| `buyer.manage`            | Create and edit buyers.     |
| `collector.view`          | View collectors.            |
| `collector.manage`        | Create and edit collectors. |
| `collector.ledger.view`   | View current account.       |
| `collector.ledger.adjust` | Record manual adjustments.  |

### Sales, payments, and settlements

| Permission                  | Description                                          |
| --------------------------- | ---------------------------------------------------- |
| `sale.view`                 | View sales (RLS also accepts `bond.view`).           |
| `sale.create`               | Register sales.                                      |
| `sale.correct`              | Correct sales with audit.                            |
| `sale.mark_uncollectible`   | Mark an active sale uncollectible (SAN-106).         |
| `sale.revert_uncollectible` | Revert an uncollectible mark, with a reason (admin). |
| `payment.view`              | View payments.                                       |
| `payment.create`            | Register payments.                                   |
| `payment.annul`             | Annul confirmed payments.                            |
| `settlement.view`           | View settlements.                                    |
| `settlement.create`         | Create settlements.                                  |
| `settlement.update_open`    | Edit open settlements.                               |
| `settlement.close`          | Close settlements.                                   |
| `settlement.correct`        | Correct closed settlements through adjustments.      |

### Received movements

| Permission                                  | Description                                                                                        |
| ------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| `movement.view`                             | See the received-money inbox and movements (no payer data).                                        |
| `movement.create`                           | Enter a received movement manually.                                                                |
| `movement.identify`                         | Allocate, release, resolve conflicts and claims.                                                   |
| `movement.confirm`                          | Confirm identified movements into payments.                                                        |
| `movement.reject`                           | Return and not-applicable dispositions; reject declared cash.                                      |
| `movement.revert`                           | Revert a movement (reversal or chargeback): `movement_revert`, `movement_revert_impact` (SAN-211). |
| `movement.claim_own`                        | Collector claims a transfer for an own sale.                                                       |
| `movement.view_own`                         | Collector sees own cash in custody, claims and statuses.                                           |
| `movement.override_eligibility_date`        | Override a cash payment's draw eligibility date with a reason.                                     |
| `movement.override_eligibility_date_closed` | Override that date when the payment's settlement is already closed.                                |
| `movement.settings`                         | Thresholds and windows of the received-money flow.                                                 |
| `ingestion.view`                            | See raw ingestion events and verification results.                                                 |

### Payers

| Permission     | Description                                       |
| -------------- | ------------------------------------------------- |
| `payer.view`   | See third-party payer data and payer-buyer links. |
| `payer.manage` | Link, unlink and purge payer accounts.            |

SAN-215 (S1-14): `draw_roster_staleness` follows the draw screen (`draw_can_read()`); `movement_draw_alerts` requires `movement.view` or `report.view_operational` (counts and amounts only); `draw_roster_evaluate` has no API execute.
SAN-218 (S1-17): `movement_backfill_legacy`, `movement_legacy_reconcile` and `movement_legacy_cutover` require `movement.settings` (admin). The page «Registro anterior de pagos» (`/configuracion/movimientos/registro-anterior`) requires it too. `movement_backfill_payment`, `movement_backfill_legacy_internal` and `movement_legacy_reconcile_internal` have no API execute. After the cutover `settlement_add_payment` refuses for everyone; its `payment.create` check still comes first.

SAN-213 (administración screens): `movement.view` allows `movement_inbox`, `movement_inbox_counts` and `movement_detail` (payer data only with `payer.view`, buyer names only with `buyer.view`); `movement.identify` allows `movement_sale_lookup`. The pages check the same permissions before calling.

SAN-214 (portal): «Cobrar» with «Transferencia» calls `portal_transfer_claim_submit`, which needs `payment.create_own` and `movement.claim_own`; «A rendir» needs `movement.view_own` (`portal_my_cash_in_custody`, `portal_my_transfer_claims`). In the open settlement, «Incluir todo lo pendiente» needs `settlement.view`, `settlement.update_open` and `payment.create`; taking an included confirmed payment out needs `settlement.update_open`.

SAN-210 (claims): `movement.claim_own` allows `movement_claim_submit` and withdrawing an own claim; `movement.view_own` allows `movement_claim_my_list`; `movement.identify` allows `movement_claim_rematch`, `movement_claim_expire`, `movement_claim_resolve` and withdrawing any claim; `movement.view` allows the table read and `movement_claims_open_report`.

SAN-202 defines these catalog grants for the received-money flow; see [the received-money design](received-money-design.md) (PR #225).

### Commissions

| Permission               | Description                             |
| ------------------------ | --------------------------------------- |
| `commission.view`        | View commissions.                       |
| `commission.rule_manage` | Manage commission rules.                |
| `commission.adjust`      | Manually adjust commission with reason. |
| `commission.settle`      | Settle/pay commissions.                 |

### Draws and prizes

| Permission               | Description                                                            |
| ------------------------ | ---------------------------------------------------------------------- |
| `draw.view`              | View draws.                                                            |
| `draw.create`            | Create draws.                                                          |
| `draw.update`            | Edit scheduled draws.                                                  |
| `draw.annul`             | Annul scheduled draws, and generated extraordinary draws (admin only). |
| `draw.complete`          | Complete frozen draws (admin only).                                    |
| `draw.generate_roster`   | Generate roster.                                                       |
| `draw.freeze_roster`     | Freeze roster.                                                         |
| `draw.load_winner`       | Load winning number.                                                   |
| `prize.resolve`          | Resolve award or non-award.                                            |
| `prize.deliver`          | Record prize delivery.                                                 |
| `prize.annul`            | Annul an undelivered prize (admin only).                               |
| `prize.reverse_delivery` | Reverse a mistaken delivery with a mandatory reason (admin only).      |

### Reports, audit, and users

| Permission                | Description               |
| ------------------------- | ------------------------- |
| `report.view_operational` | View operational reports. |
| `report.view_financial`   | View financial reports.   |
| `report.export`           | Export reports.           |
| `audit.view`              | View audit log.           |
| `user.manage`             | Manage users and roles.   |

## Initial suggested matrix

| Permission                                  | admin | operator | treasurer | collector | read-only |
| ------------------------------------------- | ----: | -------: | --------: | --------: | --------: |
| `campaign.view`                             |   yes |      yes |       yes |       yes |       yes |
| `campaign.create`                           |   yes |       no |        no |        no |        no |
| `campaign.update_rules`                     |   yes |       no |        no |        no |        no |
| `bond.view`                                 |   yes |      yes |       yes |        no |       yes |
| `bond.create`                               |   yes |      yes |        no |        no |        no |
| `bond.import`                               |   yes |      yes |        no |        no |        no |
| `bond.scan`                                 |   yes |      yes |        no |        no |        no |
| `bond.assign`                               |   yes |      yes |        no |        no |        no |
| `bond.return`                               |   yes |      yes |        no |        no |        no |
| `buyer.view`                                |   yes |      yes |       yes |        no |       yes |
| `buyer.manage`                              |   yes |      yes |        no |        no |        no |
| `collector.view`                            |   yes |      yes |       yes |        no |       yes |
| `collector.manage`                          |   yes |       no |        no |        no |        no |
| `collector.ledger.view`                     |   yes |       no |       yes |        no |        no |
| `sale.view`                                 |   yes |      yes |       yes |        no |        no |
| `sale.create`                               |   yes |      yes |        no |        no |        no |
| `sale.mark_uncollectible`                   |   yes |       no |       yes |        no |        no |
| `sale.revert_uncollectible`                 |   yes |       no |        no |        no |        no |
| `payment.view`                              |   yes |      yes |       yes |        no |        no |
| `payment.create`                            |   yes |      yes |       yes |    future |        no |
| `payment.annul`                             |   yes |       no |       yes |        no |        no |
| `settlement.view`                           |   yes |      yes |       yes |        no |        no |
| `settlement.create`                         |   yes |      yes |       yes |        no |        no |
| `settlement.update_open`                    |   yes |      yes |        no |        no |        no |
| `settlement.close`                          |   yes |       no |       yes |        no |        no |
| `settlement.correct`                        |   yes |       no |       yes |        no |        no |
| `commission.view`                           |   yes |       no |       yes |        no |       yes |
| `commission.rule_manage`                    |   yes |       no |        no |        no |        no |
| `commission.adjust`                         |   yes |       no |       yes |        no |        no |
| `draw.view`                                 |   yes |      yes |       yes |        no |        no |
| `draw.annul`                                |   yes |       no |        no |        no |        no |
| `draw.complete`                             |   yes |       no |        no |        no |        no |
| `draw.freeze_roster`                        |   yes |       no |       yes |        no |        no |
| `draw.load_winner`                          |   yes |      yes |       yes |        no |        no |
| `prize.annul`                               |   yes |       no |        no |        no |        no |
| `prize.reverse_delivery`                    |   yes |       no |        no |        no |        no |
| `report.view_operational`                   |   yes |      yes |       yes |        no |       yes |
| `report.view_financial`                     |   yes |       no |       yes |        no |       yes |
| `report.export`                             |   yes |      yes |       yes |        no |       yes |
| `audit.view`                                |   yes |       no |       yes |        no |        no |
| `user.manage`                               |   yes |       no |        no |        no |        no |
| `movement.view`                             |   yes |      yes |       yes |        no |        no |
| `movement.create`                           |   yes |      yes |       yes |        no |        no |
| `movement.identify`                         |   yes |      yes |       yes |        no |        no |
| `movement.confirm`                          |   yes |      yes |       yes |        no |        no |
| `movement.reject`                           |   yes |       no |       yes |        no |        no |
| `movement.revert`                           |   yes |       no |       yes |        no |        no |
| `movement.claim_own`                        |   yes |       no |        no |       yes |        no |
| `movement.view_own`                         |   yes |       no |        no |       yes |        no |
| `movement.override_eligibility_date`        |   yes |       no |       yes |        no |        no |
| `movement.override_eligibility_date_closed` |   yes |       no |        no |        no |        no |
| `movement.settings`                         |   yes |       no |        no |        no |        no |
| `payer.view`                                |   yes |       no |       yes |        no |        no |
| `payer.manage`                              |   yes |       no |       yes |        no |        no |
| `ingestion.view`                            |   yes |       no |        no |        no |        no |
| `bond.view_own`                             |   yes |       no |        no |       yes |        no |
| `sale.view_own`                             |   yes |       no |        no |       yes |        no |
| `collector.ledger.view_own`                 |   yes |       no |        no |       yes |        no |
| `payment.create_own`                        |   yes |       no |        no |       yes |        no |
| `sale.create_own`                           |   yes |       no |        no |       yes |        no |

### Action implies view (SAN-93)

A role that holds an action permission on a domain also holds that domain's `<domain>.view` permission, when that permission exists. The domain is the code without its last segment (`buyer.manage` -> `buyer`, `collector.ledger.adjust` -> `collector.ledger`). Codes whose last segment is `view` or `view_*` are views, not actions. Own-scope codes ending in `_own`, including `movement.claim_own` and `movement.view_own`, are exempt from the action-implies-view rule.

`20261201000000_role_matching_view_permissions.sql` creates `sale.view`, `payment.view` and `settlement.view` (so the rule now applies to every domain) and adds these grants:

| Role        | Added                    | Because of                                                    |
| ----------- | ------------------------ | ------------------------------------------------------------- |
| `operator`  | `buyer.view`             | `buyer.manage`                                                |
| `operator`  | `draw.view`              | `draw.load_winner`                                            |
| `operator`  | `sale.view`              | `sale.create`                                                 |
| `operator`  | `payment.view`           | `payment.create`                                              |
| `operator`  | `settlement.view`        | `settlement.create`, `settlement.update_open`                 |
| `operator`  | `collector.view`         | decision                                                      |
| `operator`  | `settlement.update_open` | decision                                                      |
| `operator`  | `bond.return`            | decision (`bond.mark_lost` stays admin-only)                  |
| `treasurer` | `commission.view`        | `commission.adjust`                                           |
| `treasurer` | `draw.view`              | `draw.freeze_roster`, `draw.load_winner`                      |
| `treasurer` | `payment.view`           | `payment.create`, `payment.annul`                             |
| `treasurer` | `settlement.view`        | `settlement.create`, `settlement.close`, `settlement.correct` |
| `treasurer` | `collector.ledger.view`  | decision                                                      |
| `read-only` | `commission.view`        | decision                                                      |
| `collector` | `campaign.view`          | decision                                                      |

Product decisions (SAN-93): the three new `.view` permissions are implied by any sale, payment or settlement action; the operator gets `collector.view`, `settlement.update_open` and `bond.return` (not `bond.mark_lost`); the treasurer gets `collector.ledger.view`; read-only gets `commission.view`; the collector gets `campaign.view`. Other cross-domain needs are not covered by the rule. The pgTAP test `017_role_view_permissions` checks the rule for every role, so a later grant cannot break it silently.

### Sales are readable through `bond.view`

`sale_can_read()` (the SELECT policy of `sales` and its lines) accepts `sale.view`, `sale.create`, `sale.correct` or `bond.view`, because a bond's commercial state is derived from its sale. Product decision: `read-only` MAY read sales. It holds `bond.view` but not `sale.view`, so the matrix above keeps `no` in the `sale.view` row for `read-only` (the matrix lists permission codes, not what RLS lets through), while RLS lets it read sales. The `treasurer` reads sales through its own `sale.view` since SAN-105 (`20270114000000_treasurer_sale_view.sql`, decided on 2026-11-19: it reconciles payments against sales). Writing sales still needs `sale.create` (or the own-collector rule). The pgTAP test `058_rls_audit` asserts this: read-only sees bonds, delivery notes, assignments, commission rules, sales, buyers and collectors. SAN-158 grants both party view permissions to treasurers and read-only users. These permissions expose the buyer record, including document and CUIT, phone, address and notes, and the collector record, including email.

### Operational reports (SAN-86)

`20270101000000_operational_reports.sql` grants `report.view_operational` to `operator` (operations), `treasurer` and `read-only` (auditor); `admin` holds every permission. The catalog has no collector-coordinator role, so reports are not scoped per coordinator yet: a future coordinator role needs its own scope rule in the `report_*` functions (known gap, SAN-140).

Overdue warning (SAN-142, `20270116000000_overdue_warning.sql`): `report_overdue_sales` follows the same rule (`report.view_operational` + `campaign.view`, definer, no buyer data) and lists active, unmarked sales with at least the campaign's N overdue installments. It only informs and never marks a sale `uncollectible`. N (`campaigns.overdue_warning_threshold`, default 3, 1..120) is changed with `campaign_set_overdue_warning_threshold`, which needs `campaign.update_rules`, is audited as `campaign.update_overdue_warning`, and is refused on closed or annulled campaigns.

The four reports (`report_bonds_by_status`, `report_bonds_by_collector`, `report_installments`, `report_collector_monthly`) are read-only `SECURITY DEFINER` functions that check `report.view_operational` and `campaign.view` themselves and return aggregates only (no buyer data). They are definers on purpose: a read-only user holds `report.view_operational` but not `sale.view` or `payment.view`, whose RLS would otherwise hide the data. The functions and the helper are revoked from `public`, `anon` and `service_role` and granted to `authenticated` only.

### Financial and draw reports and exports (SAN-87)

`20270108000000_financial_draw_reports.sql` grants `report.export` to `operator` (operations), `treasurer` and `read-only` (auditor); it was admin-only (SAN-90 backups). `report.view_financial` was already granted to `treasurer` and `read-only`.

The seven financial and draw reports (`report_payments_by_date`, `report_settlements_by_collector`, `report_collector_accounts`, `report_collector_ledger`, `report_draw_rosters`, `report_draw_roster_entries`, `report_prizes`) are read-only `SECURITY DEFINER` functions that check `report.view_financial` and `campaign.view` themselves. They are revoked from `public`, `anon` and `service_role` and granted to `authenticated` only.

Exports (`/campaigns/[id]/reports/export/[report]?format=csv|xlsx`) need `report.export`, `campaign.view` and the view permission of the report: `report.view_operational` for the four operational reports, `report.view_financial` for the financial and draw ones. So an operator exports only the operational reports. The backup exports (SAN-90) share `report.export` but still require the view permission of the exported data.

## Technical rules

- The UI may hide actions, but the real security must be on the server-side and RLS.
- Every sensitive action must validate permissions explicitly.
- Permissions must be versioned in the database or initial migrations.
- The catalog (`roles`, `permissions`, `role_permissions`) is read-only at runtime; it changes only through migrations. `user.manage` covers profiles and role assignments (`user_roles`).
- At least one active profile must keep `user.manage`: the database rejects removing the last holder's role, deactivating them, or removing `user.manage` from their role.
- Collector queries are limited to their own portfolio (see "Collector portal own scope (SAN-143)").

## Collector portal own scope (SAN-143)

The collector never receives the global `bond.view`, `sale.view`, `collector.ledger.view` or `payment.create`: those are grants used by many policies and functions and would open every collector's data. The role gets four dedicated own-scope codes instead (`20270112000000_collector_portal_scope.sql`; admin holds them too):

| Permission                  | Opens, only for the caller's own collector                                                                          |
| --------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `bond.view_own`             | Bonds, bond numbers, bond groups (through their bonds), delivery notes, assignments. Also gates `/portal`.          |
| `sale.view_own`             | Sales, payment plans, installments, payments, and the narrow buyer read.                                            |
| `collector.ledger.view_own` | Current account, commission adjustments, settlements.                                                               |
| `payment.create_own`        | `portal_payment_submit` (SAN-147): declare own cash as a movement or a transfer as a claim.                         |
| `sale.create_own`           | `portal_sale_submit` and `portal_buyer_duplicate_warning` (SAN-177): submit an own sale pending staff confirmation. |

- Registering a collection (SAN-147/SAN-209): `portal_payment_submit` requires `payment.create_own` and an active session-linked collector, own sale/installments, an active campaign, valid declared date and open balance. Cash becomes a declared movement with proposed allocations; transfer delegates to `movement_claim_submit` and also needs `movement.claim_own`. No collector has movement-table DML or global movement access. `movement_confirm` counts cash before settlement; an initial payment against a pending sale additionally requires `sale.create`. Legacy submitted drafts keep their original audited attach/reject RPCs until S1-17. Own readers use `sale.view_own`, including reservations from proposals and open claims.
- Cash custody: `portal_my_cash_in_custody` requires `movement.view_own`; only own movement amount, dates, age, status and bond numbers are visible, with no buyer/payer information. `movement_cash_in_custody` and `payment_eligibility_date_changes` require `movement.view` (admin, treasurer, operator). The override report narrowly exposes the actor name and audited old/new dates and reason; it does not grant general profile/audit SELECT. `payment_override_eligibility_date` requires the existing `movement.override_eligibility_date` grant, admin/treasurer only; once the payment's settlement is closed it also requires `movement.override_eligibility_date_closed` (admin only). Disposing of cash through `movement_dispose` requires `movement.reject`. Rejecting a pending sale (`sale.create`) discards its declared cash internally (`movement_dispose_internal`) without asking the actor for `movement.reject` (Santi, #236).

- Route map (SAN-148): `/portal` lists the campaigns (with exactly one it redirects to it); every other page lives under `/portal/[campaignId]/` and shares one sub-navigation: `bonos` (+ `bonos/[bondId]`, `bond.view_own`), `ventas` (+ `ventas/[saleId]` with "Registrar cobro"), `compradores` (+ `compradores/[buyerId]`), `por-cobrar` (`sale.view_own`) and `cuenta` (`collector.ledger.view_own`). The campaign id only filters; the collector always comes from the session. A sale or buyer that does not belong to the campaign of the URL answers 404. `portal_my_campaign_buyers` and `portal_my_campaign_due_installments` (`20270120000000`, pgTAP 068) add the optional campaign filter; the SAN-145 functions delegate to them with `NULL`. B1 (#197, `20270131000000_portal_due_buyer_address.sql`, pgTAP 078) appends `buyer_address` to `portal_my_campaign_due_installments`: «Por cobrar» now shows the buyer's name, phone and address, limited to buyers of the caller's own active sales.
- Own delivery notes (SAN-153): `/portal/[campaignId]/remitos/[deliveryNoteId]/imprimir` (`bond.view_own`) prints the collector's own note with the same `DeliveryNoteSheet` component and `print.css` as the operator route, which keeps `campaign.view` + `bond.view`. No migration: `delivery_notes` / `bond_assignments` own-scope RLS already applies (a note's bonds are its assignments); the note shows no buyer or payment data, and "Registrado por" reads "Administración" because collectors cannot read profiles. Another collector's note, another campaign or an unknown id answer 404. A note with bonds that are no longer the collector's (e.g. a return note) also answers 404 rather than printing a partial document, and so does a manual pata missing a leg it had when the note was issued (SAN-185: `listDeliveryNoteBonds` marks it `incomplete` when RLS hides that leg). Today `bond_ungroup_pata` only ungroups an available pata and annuls it, so a pata the collector holds always has all its legs readable; the check guards against that rule changing. "Mis bonos" (`bonos/[bondId]`) links each note.
- Identity: `collectors.user_profile_id` = `current_profile_id()`. One helper, `is_own_collector(uuid)` (`SECURITY DEFINER`, `stable`, `search_path = ''`), holds that logic; the four older per-domain helpers are thin wrappers over it.
- RLS rule: global permission OR (`*_own` permission AND `is_own_collector(collector_id)`). An unlinked profile, or another collector's rows, return zero rows. An inactive collector keeps read access to its own history.
- The four per-domain wrappers (`delivery_`, `sale_`, `payment_settlement_`, `collector_ledger_is_own_collector`) carry the matching `*_own` permission, because `SECURITY DEFINER` functions (ledger balance, settlement totals, `delivery_can_read`) skip RLS and only call them. Settlements use `collector.ledger.view_own`.
- `bonds_select` own-scope uses `current_collector_id`: a bond that was returned, or moved to another collector, leaves the portal, while its sale (`sales.collector_id`) and delivery note stay visible. "My bonds" means today's holdings; a history view (SAN-144) must read assignments/sales instead.
- Buyers: `buyers_select` stays closed. The read-only `SECURITY DEFINER` buyer RPCs (`portal_my_buyers`, `portal_my_campaign_buyers`, `portal_my_buyers_page`, `portal_my_buyer`) expose only name, phone and address of buyers of the caller's own active sales. The same buyer fields are exposed by `portal_my_campaign_due_installments` in «Por cobrar», including `buyer_address` since B1 (#197); a buyer whose only own sale is annulled is excluded, along with their address. `portal_my_collector()` resolves the caller's collector. These functions are revoked from `public`, `anon` and `service_role` and granted to `authenticated`.
- Server: `requireOwnCollector(locals, returnTo, permission)` resolves the collector from the session, never from a URL or form value; permissions not loaded answer 500, a missing permission 403, no link returns `null` (empty state in the portal). `/` redirects collectors to `/portal`; the nav shows "Mi portal" for `bond.view_own`.
- The `*_own` codes are excluded from the "action implies view" rule (pgTAP 017 ignores codes ending in `_own`): they open own rows only and never imply a global view.

## Campaign dashboard (SAN-85)

`/campaigns/[id]` shows a dashboard to users who may read the reports. Each group depends on one permission, so a user sees only what the report functions already allow:

| Group                                                   | Permission                |
| ------------------------------------------------------- | ------------------------- |
| Bonds, revenue (installments), next draw, bonds at risk | `report.view_operational` |
| Cash and transfers, commissions, collector balances     | `report.view_financial`   |

Users with `campaign.view` only (for example collectors) see the campaign summary without the dashboard. `20270110000000_campaign_dashboard.sql` adds two read-only `SECURITY DEFINER` functions, `dashboard_next_draw` and `dashboard_at_risk_bonds`, that check `report.view_operational` and `campaign.view` themselves; they are revoked from `public`, `anon` and `service_role` and granted to `authenticated` only. A bond is at risk when it is sold, has an active sale and its required installments (monthly: 1..N; consolation: 1..N; final and extraordinary: all) are not covered by confirmed payments dated on or before the cutoff day (the same payment-before-cutoff test as `draw_generate_roster`). It is an estimate of who may miss the draw, not the roster: it does not apply the roster's other exclusions (for example a consolation bond that already won an excluding prize), a consolation draw without a required installment shows no bonds at risk, and a sold bond with no active payment plan is not listed. Once the roster is frozen, the dashboard labels the same figure "not enabled".

### Collector sale submissions (SAN-177)

- **`sale.create_own`** (collector/admin, on top of `sale.view_own`): an active collector can submit an own
  delivered, available bond in an active campaign. It is a separate code, like `payment.create_own`, so reading
  own sales never implies writing them; choose an own buyer or create one with required name/phone and optional address/document.
  Narrow duplicate detection returns only a boolean. The portal sees own pending/rejected requests,
  rejection reasons and its created buyer choices, never foreign or annulled-only buyer data.
- Optional initial collection also requires `payment.create_own` (existing collector/admin grant).
  Cash creates a movement and proposed reservation; transfer creates a claim. Neither creates confirmed coverage before staff confirmation.
- **`sale.create`**: admin/operator see «Ventas por confirmar» and confirm or reject with an audited
  reason. Rejecting a pending sale containing cash additionally requires `movement.reject` (admin). Treasurer/read-only/collector cannot confirm or reject a sale. Admin/operator attach collections; a pending sale additionally needs `sale.create`
  alongside `payment.create` and `settlement.update_open`. Treasurer keeps closing settlements and
  does not gain `settlement.update_open`.
- Existing sale SELECT scopes also cover the new review columns: status, reason, reviewer profile UUID
  and timestamp on visible sales. The portal UI presents only status and rejection reason.
- Staff with `buyer.view`/`buyer.manage` see the immutable `created_by_collector` marker on the buyer
  record; no buyer review is mandatory. Existing buyer document/contact visibility is unchanged.
- `report.view_operational` + `campaign.view`: staff read the pending campaign count (no buyer data),
  displayed on the campaign home and before roster generation/freezing.
- New RPCs have explicit EXECUTE only for authenticated; internal creation/review helpers and guards
  have no API grants. Table DML remains revoked, including from service_role.

## Campaign header search (B2, SAN-174)

`campaign_search(p_campaign_id, p_query)` requires `campaign.view` and exposes at most ten
results of each kind, within the requested campaign. Each result contains only its kind, record
id, display name/number and (for buyers only) phone:

| Kind       | Required permission            | Campaign scope                                                                                                           |
| ---------- | ------------------------------ | ------------------------------------------------------------------------------------------------------------------------ |
| Bonds      | `bond.view`                    | Bond belongs to the campaign; base-number lookup matches the existing list, including manual patas and released numbers. |
| Buyers     | `buyer.view` or `buyer.manage` | Buyer is currently assigned to a bond of the campaign.                                                                   |
| Collectors | `collector.view`               | Collector currently holds a bond of the campaign.                                                                        |

Admin, operator, treasurer and read-only retain their existing permissions. The collector role's
own-scope permissions do not grant this staff search. A custom buyer-only or collector-only role
can search its permitted kind without `bond.view`; membership is checked internally without
returning bond data. No policies or role grants change.

Names ignore case, accents and word order; business names are included. Buyer phones ignore
punctuation and Argentine country/mobile prefixes (`+54`, `+54 9`, `0`, `15`, including `15` after
the area code). Partial subscriber numbers are accepted. Empty queries return no results; queries
are limited to 100 Unicode code points. An unknown campaign raises P0002 after the `campaign.view` check and the API route answers 404, like a malformed id; a caller without `campaign.view` gets an empty result and learns nothing about which campaigns exist (SAN-185). Each kind has deterministic name/number and id ordering.
The header retains the campaign home's existing separate number search. Enter on a number still
uses the bond list's single-match redirect; other results open their record through links.

### Movement ingestion (SAN-205)

`movement_create_manual` is executable by authenticated users and requires `movement.create`. `movement_ingest` is executable only by `service_role`; manual entry invokes it through the permission-checked RPC. Neither function grants direct table writes. `ingestion_events_failed` (SAN-228) is executable by authenticated users and requires `ingestion.view` and `movement.identify`; the movements inbox shows the failed events to them. `ingestion_event_dismiss` (SAN-229) has the same requirement (admin): it discards a failed event with a mandatory reason, audited as `ingestion.dismiss`; a resend of a dismissed event creates no movement. No other role can dismiss.

SAN-206 RPCs: `movement_allocate`, `movement_allocation_release` and `movement_review_clear` require `movement.identify`; `movement_dispose` requires `movement.reject`. The deterministic identification helper is internal and has no API grant.

Manual movement confirmation requires `movement.confirm`. Confirming a pending sale in the same transaction also requires `sale.create`.

Listing attachable confirmed movement payments requires `settlement.view`. Attaching requires both `settlement.update_open` and `payment.create`; detaching requires `settlement.update_open` and a reason. The list includes the movement identifier, operation number, payment and confirmation dates, and estimated commission. Settlement readers can also see the operation number of transfers attached to that settlement in its delivery note, without access to the movement inbox.
