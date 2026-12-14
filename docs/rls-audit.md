# RLS and testing-contract audit (SAN-91)

## Row level security

`supabase/tests/database/058_rls_audit.test.sql` audits the database by **enumerating the catalog**
(`pg_class`, `pg_policy`, `pg_proc`), so any table, view or function added later is checked
automatically:

- Every table in `public` has RLS enabled and at least one SELECT policy.
- `anon` has no privilege on any table, cannot execute any `SECURITY DEFINER` function, and no
  `SECURITY DEFINER` function is executable by `PUBLIC`.
- `authenticated` writes directly only to `profiles` and `user_roles` (user administration). Those
  INSERT, UPDATE and DELETE policies require `user.manage`. Every other write goes through an audited
  `SECURITY DEFINER` RPC. Nothing can be truncated.
- Every `SECURITY DEFINER` function pins `search_path = ''`.
- Every view runs with the caller's permissions (`security_invoker`).
- For each seeded role, `has_permission` returns exactly the role's seeded permission set. Admin
  holds every permission.
- A real payment and settlement are visible exactly to the roles holding a matching permission.

### Roles

The ticket names five roles: treasury, operations, collector_coordinator and auditor. The seeded
roles map to them as follows:

| Ticket                | Seeded role                      |
| --------------------- | -------------------------------- |
| treasury              | `treasurer`                      |
| operations            | `operator`                       |
| auditor               | `read-only`                      |
| —                     | `admin`                          |
| —                     | `collector`                      |
| collector_coordinator | Not created; deferred to SAN-139 |

## Service-role key

`src/lib/server/service-role-key.test.ts` scans `src/` and checks three things:

- `SUPABASE_SERVICE_ROLE_KEY` appears only in server-only modules.
- The service-role client (`$lib/server/supabase/admin`) is imported only from server-only modules.
- Private env (`$env/*/private`) is never read outside server-only modules.

A server-only module is anything under `$lib/server/**`, an endpoint (`+server.ts`) or any
`*.server.ts` file. SvelteKit refuses to bundle those for the browser. Today the key is read only in
`src/lib/server/supabase/admin.ts`, and that client is used only by `routes/api/admin/users/+server.ts`.

## Minimum testing contract (docs/technical-design.md)

| Contract item                                                            | Tests                                                                                        |
| ------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------- |
| Associated number calculation, formatting per campaign, range validation | `src/lib/domain/numbering.test.ts`, `numbering-preview.test.ts`                              |
| Pata value calculation                                                   | `src/lib/domain/pata-preview.test.ts`, `bonds.test.ts`                                       |
| Commission calculation                                                   | `src/lib/domain/commissions.test.ts`                                                         |
| Draw eligibility                                                         | `src/lib/domain/draw-eligibility.test.ts`                                                    |
| Settlement closing (`closeSettlement`)                                   | `src/lib/server/services/settlements.test.ts` (`closeSettlement` block) and pgTAP 028 / 028b |
| Confirmed payment annulment                                              | `src/lib/server/services/payment-corrections.test.ts` and pgTAP 033                          |
| Roster generation (`generateDrawRoster`)                                 | `src/lib/server/services/draw-rosters.test.ts` and pgTAP 038                                 |
| Winner loading (`loadWinningNumber`)                                     | `src/lib/server/services/prizes.test.ts` and pgTAP 042                                       |
| Critical E2E flows                                                       | `tests/e2e/money-flow.spec.ts` and `draw-flow.spec.ts` (Playwright, #121)                    |

## Findings

No gaps found:

- no table without RLS;
- no grant to `anon`;
- no `SECURITY DEFINER` function without `search_path` or executable by `anon` / `PUBLIC`;
- no unexpected direct write.

The only direct writes, `profiles` and `user_roles`, are intentional and gated by `user.manage`.

## Collector own scope (SAN-143)

The collector role reads rows through policies of the form `global permission OR (*_own permission AND is_own_collector(collector_id))`: `bonds`, `bond_numbers`, `bond_groups`, `delivery_notes`, `bond_assignments`, `sales` (plans and installments follow the sale), `payments`, `settlements`, and `collector_ledger_entries`. `buyers_select` stays closed; buyers reach the portal only through `portal_my_buyers`. pgTAP `060_collector_portal_scope` checks two collectors, an unlinked profile, an inactive collector and the unchanged roles; `058_rls_audit` fixes the permission matrix.

**Legs of a manual pata (SAN-181, `20270135000000_collector_pata_members_select.sql`).** `bond_deliver` assigns only the pata, so `bonds_select` also lets a collector with `bond.view_own` read a bond that is an active leg (`ungrouped_at is null`) of a pata they currently hold, through `bond_is_own_pata_member(bond_id)` (SECURITY DEFINER, empty search_path, checks `bond.view_own`, returns only a boolean, `authenticated` only; the policy cannot query `bonds` again without recursing). The leg's numbers follow through `bond_numbers_select`. This is what the portal's printable delivery note needs to list the numbers of a manual pata. A leg ungrouped from the pata, the legs of another collector's pata and a login without `bond.view_own` stay hidden; portal lists and the bond detail still filter on `current_collector_id`, so a leg never appears as a bond of its own. pgTAP `082_collector_pata_members`; `060` counts the leg with its pata.

## Alcance por campaña del portal (SAN-148)

`portal_my_campaign_buyers(p_campaign_id, ...)` and `portal_my_campaign_due_installments(p_campaign_id, ...)` (SECURITY DEFINER, empty search_path, `authenticated` only) are the campaign-filtered variants of the SAN-145 lists. They check `sale.view_own` and only read the caller's own active sales; a `NULL` campaign gives the SAN-145 result, and `portal_my_buyers_page` / `portal_my_due_installments` now delegate to them. B1 (#197, `20270131000000_portal_due_buyer_address.sql`) appends `buyer_address` to the due list: buyer data stays limited to name, phone and address of active own sales; a buyer with only an annulled own sale and their address are excluded (pgTAP `078_portal_due_buyer_address`). pgTAP `068_portal_campaign_scope`; end-to-end isolation and the payment flow are in `tests/integration/phase-16-acceptance.test.ts`.

## Mi cuenta corriente (SAN-146)

`portal_my_ledger_summary` and `portal_my_ledger` (SECURITY DEFINER, empty search_path, `authenticated` only) read the ledger of the caller's own collector, resolved from the session; they take no collector id, need `collector.ledger.view_own`, and return no reasons or notes. Reference entries (`affects_balance = false`, #130) are listed but never counted (static SQL over `ledger_signed_amount`, SAN-189; the run-time column detection was removed). `ledger_signed_amount` and `ledger_insert_entry` are internal: no API role can execute them. pgTAP `066_portal_my_ledger`, `083_ledger_single_read_write_point`.

### SAN-177: pending collector sales

Migration `20270134000000_portal_sale_submit.sql` retains the existing table SELECT policies and DML
revocations. A pending row belongs to its submitting collector through `sales.collector_id`; RLS and
narrow portal functions prevent cross-collector sale/review/payment reads. Existing sale SELECT grants
include review status/reason, reviewer profile UUID and timestamp for visible rows; the portal UI
shows only status/rejection reason. New buyer fields remain
staff-only on `buyers`; the collector accesses only permitted own buyer name/phone choices.

| Function                                                                           | Boundary                                                                                                                                                                                                                    |
| ---------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `portal_sale_submit`                                                               | `portal_require_sale_view_own` + `sale.create_own`, active linked collector, own bond/campaign; own buyer or atomic new buyer; mandatory actor-scoped idempotent request id                                                 |
| `portal_sale_buyer_choices`                                                        | `sale.view_own`, own active/pending/rejected sale or own unsold new buyer; annulled-only relationships excluded; paginated and deterministically ordered                                                                    |
| `portal_buyer_duplicate_warning`                                                   | `sale.view_own` + `sale.create_own` and active linked collector; only duplicate boolean, no foreign buyer identity/contact; the screen says only «Ya existe un comprador con este dato.» (SAN-185), not which field matched |
| `portal_sale_review`                                                               | `sale.view_own` and `is_own_collector`; status/rejection reason only                                                                                                                                                        |
| `sale_confirm_collector_submission`, `sale_reject_collector_submission`            | `sale.create`, pending-only transition, actor/reason/request audit; reject locks payments before bond/sale and rejects drafts atomically                                                                                    |
| `settlement_attach_collector_payment`                                              | Existing payment/settlement scope and locks preserved; pending sale confirmation additionally checks `sale.create` in the same transaction                                                                                  |
| `campaign_pending_sale_count`                                                      | Existing `report_require_operational` (campaign/view operational); count only                                                                                                                                               |
| `sale_register_internal`, `portal_payment_submit_internal`, `sale_review_internal` | Internal SECURITY DEFINER, empty search path, no API EXECUTE; shared validation/locks/audit                                                                                                                                 |
| `portal_own_installments`                                                          | Internal, no API EXECUTE, own collector plus active sale; pending/annulled debt excluded                                                                                                                                    |
| `portal_bond_reservation_guard`, `buyer_collector_origin_guard`                    | Private triggers, immutable origin and reserved-bond protection                                                                                                                                                             |

Every new public RPC is SECURITY DEFINER with `search_path = ''`, revoked from public/anon/service_role,
and explicitly granted to authenticated. New private helpers and triggers are revoked from all API roles.
Confirmation uses bond → sale, rejection uses payments (sorted) → bond → sale; attaching preserves
settlement → payment before confirmation. Initial submission creates its payment after its new private
sale, then locks installments in order. pgTAP `081` and `081b` include permission/state/no-audit denials,
explicit grants, annulled-only buyer isolation, and real concurrent-session checks.

## Campaign header search (B2, SAN-174)

`campaign_search(uuid, text)` is a read-only `SECURITY DEFINER` RPC with empty `search_path` and
EXECUTE granted only to `authenticated`. It explicitly checks `has_permission('campaign.view')`
and then `bond.view`, `buyer.view`/`buyer.manage`, or `collector.view` independently for each
returned kind. Definer access is needed to check current campaign-bond membership for custom
party-only roles without requiring `bond.view`. The membership predicate never returns bond data
in a party result. Only kind, id, name/number and buyer phone are returned; each group is limited
to ten rows with deterministic ordering. Existing table policies and grants remain unchanged.
`campaign_search_text` and `campaign_search_phone` are internal normalization helpers without
EXECUTE for PUBLIC, anon, authenticated or service_role. pgTAP `080_campaign_search` proves
independent permission gates, campaign isolation, normalization, limits, grants and anon denial;
`tests/integration/campaign-search.test.ts` verifies the PostgREST RPC with real callers.

### Received money (SAN-203)

| Table                  | SELECT           | Writes      |
| ---------------------- | ---------------- | ----------- |
| `received_movements`   | `movement.view`  | No API role |
| `movement_allocations` | `movement.view`  | No API role |
| `movement_claims`      | `movement.view`  | No API role |
| `ingestion_events`     | `ingestion.view` | No API role |
| `payer_accounts`       | `payer.view`     | No API role |
| `payer_account_buyers` | `payer.view`     | No API role |

Collectors have no direct access (claims go through `movement_claim_submit`, `movement_claim_withdraw` and `movement_claim_my_list`, SAN-210). The internal status recomputation helper has no API EXECUTE grant.

SAN-205 adds `movement_create_manual`, executable by authenticated users with `movement.create`, and `movement_ingest`, executable only by `service_role`. Both are SECURITY DEFINER with an empty search path; table write revocations remain in force.

SAN-206 grants `movement_allocate`, `movement_allocation_release`, `movement_dispose` and `movement_review_clear` to `authenticated` only. They are SECURITY DEFINER with an empty search path and check their respective permissions. The balance and deterministic-identification helpers have no API grants. `movement_ingest` retains its service-role-only grant.

### SAN-209 cash RPC scope

`portal_my_cash_in_custody` requires `movement.view_own` and session ownership. `movement_cash_in_custody` and `payment_eligibility_date_changes` require `movement.view`; they return no payer information. The latter resolves only the override actor's display name under SECURITY DEFINER without extending profile/audit SELECT. `payment_override_eligibility_date` requires the existing admin/treasurer permission; `movement_dispose` retains `movement.reject` for cash rejection. All are empty-search-path definer RPCs, explicitly authenticated-only. `portal_installment_claimed`, `portal_installment_pending`, `portal_cash_status`, `movement_cash_custody_rows` and `movement_cash_overdue_days` have no API execute. Financial DML remains revoked from authenticated, anon and service_role.

### SAN-213 movement readers

S1-14: `draw_roster_staleness` requires `draw_can_read()` and returns counts only; `movement_draw_alerts` requires `movement.view` or `report.view_operational` and returns counts and amounts, no payer data. Both are empty-search-path definer RPCs, authenticated-only and read-only. `draw_roster_evaluate` has no API execute.
S1-17: `movement_backfill_legacy`, `movement_legacy_reconcile` and `movement_legacy_cutover` require `movement.settings`; empty-search-path definer RPCs, authenticated-only, audited writes. The internals (`movement_backfill_payment`, `movement_backfill_legacy_internal`, `movement_legacy_reconcile_internal`) have no API execute. The reconciliation returns counts and amounts per campaign, no buyer or payer data.

`movement_inbox`, `movement_inbox_counts` and `movement_detail` require `movement.view`; `movement_sale_lookup` requires `movement.identify`. All are empty-search-path definer RPCs, authenticated-only and read-only. `movement_detail` returns the payer account only with `payer.view` and buyer names only with `buyer.view`; collectors (no `movement.view`) cannot call any of them. The detail page also refuses a movement of another campaign (404).

### SAN-214 portal transfer notices

`portal_transfer_claim_submit` requires `payment.create_own`, `movement.claim_own` and an active collector linked to the session; a sale of another collector answers not found (P0002). `portal_my_transfer_claims` requires `movement.view_own` and returns only the caller's own notices (`is_own_collector`), with no movement, payer or other-claimant data. Both are empty-search-path definer RPCs, authenticated-only; anon has no execute.
