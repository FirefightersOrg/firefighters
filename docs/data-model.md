# Preliminary data model

## Objective

Define the conceptual relational model for the MVP. Names are preliminary and must later become versioned SQL migrations.

## Principles

- PostgreSQL will be the source of truth.
- Use real foreign keys.
- Use constraints for critical invariants.
- Do not delete historical financial data.
- Model balances as entries, not as editable fields.
- Separate internal value from visible format in bond numbers.
- Maintain configurable rules per campaign.

## Timestamp conventions (SAN-188)

- **No `deleted_at` anywhere.** Rows are never deleted: they change state, with the status plus a domain `*_at` of their own (`annulled_at`, `returned_at`, `released_at`, `ungrouped_at`). DELETE is blocked by triggers and `audit_log` keeps the trail.
- **`created_at timestamptz not null default now()`** on every table except join and catalog tables (`role_permissions`, `permissions`, `roles`, `payment_installments`). `user_roles` is the one join table that has it (when the role was granted). It is immutable: the `zy_guard_created_at` BEFORE UPDATE trigger (`public.guard_created_at()`) rejects a change with `23001` (`restrict_violation`). It sorts just before `zz_set_updated_at`, so guards with their own created_at check keep their own messages.
- **`updated_at timestamptz not null default now()`** on every table whose rows change, maintained **only** by the `zz_set_updated_at` BEFORE INSERT OR UPDATE trigger (`public.set_updated_at()`: `new.updated_at := now()`). Never assign it by hand in a function or a guard: the trigger overwrites it, and pgTAP `091` fails if any function body assigns it. The `zz_` prefix makes it the last BEFORE trigger of the table (triggers fire alphabetically), so a rejected UPDATE never touches `updated_at`. It uses `now()` (transaction time), so it does not order changes within one transaction. Optimistic-lock RPCs (`p_expected_updated_at`) keep working: they compare the value they read before their own update.
- **Domain timestamps stay.** `created_at` is when the row was recorded; `assigned_at`, `occurred_at`, `reversed_at`, ... are when the fact happened (like `collector_ledger_entries`: `occurred_at` plus `created_at`).
- **Append-only tables** (`audit_log`, `delivery_notes`, `draw_roster_entries`, `prize_delivery_reversals`, `settlement_corrections`) have `created_at` only: no `updated_at`, no `set_updated_at`. Every UPDATE and DELETE is rejected by their own triggers.
- A closed settlement whose method totals are corrected (SAN-110) used to keep `updated_at` frozen; it now advances, like any other change of the row. Cosmetic side effect: the `before` settlement snapshot that `payment_method_totals_audit` writes into that correction's audit is rebuilt from the already-updated row, so its `updated_at` is the correction's time, not the previous one (the function was not redefined for this).
- Backfill of the SAN-188 migration: `created_at` from `assigned_at` (`bond_assignments`), `grouped_at` (`bond_groups`), `issued_at` (`delivery_notes`), `reversed_at` (`prize_delivery_reversals`), `opened_at` (`settlements`), the plan's `created_at` (`installments`) and `now()` (`user_roles`).

**Checklist for a new table:** `created_at` (not null, default `now()`); if rows change, `updated_at` plus `create trigger zz_set_updated_at before insert or update ... execute function public.set_updated_at()` (the table list in pgTAP `091` must be updated); `create trigger zy_guard_created_at before update ... execute function public.guard_created_at()` (or an UPDATE-blocking trigger if append-only); no `deleted_at`; DELETE and TRUNCATE guards.

## Function privileges

Since `20261210000000_revoke_default_function_execute.sql` (SAN-102), a function that a migration creates is executable only by its owner (`postgres`). Its default privileges no longer grant `EXECUTE` to `PUBLIC` (in any schema) or to `anon`, `authenticated` and `service_role` (in `public`). An RPC the app calls is unreachable until the migration grants it:

```sql
grant execute on function public.my_rpc(uuid, text) to authenticated;
```

- Every new RPC needs an explicit `grant execute ... to authenticated` (or `to service_role` for server-only functions). Internal helpers and trigger functions get no grant: triggers and `SECURITY DEFINER` callers do not need one.
- Keep the explicit `revoke all on function ... from public, anon, authenticated, service_role` before the grant anyway. It documents intent and keeps working if the function already existed with other privileges (`create or replace` keeps the old ACL).
- Functions created before this migration keep the ACLs their migrations set.
- Only `postgres`'s defaults are changed. Migrations run as `postgres`, which cannot change `supabase_admin`'s defaults, so functions created by `supabase_admin` (platform internals, extensions) keep the platform defaults.
- pgTAP helpers in `pg_temp` are also created without `PUBLIC` `EXECUTE`. Grant them to the roles the test switches to (`grant execute on function pg_temp.act_as(int) to authenticated, anon;`).
- pgTAP `024_default_function_privileges.test.sql` checks the default ACLs and that a new function cannot be called without a grant.

## Main entities

### campaigns

Represents an annual campaign. Implemented in `20261116000000_campaigns.sql` (SAN-16).

Fields:

- `id` (uuid)
- `name` (text, not blank)
- `status` (text): `draft` (default), `active`, `closing`, `closed`, `annulled`
- `starts_at`, `ends_at` (timestamptz, optional; `ends_at > starts_at` when both are set)
- `simple_bond_value` (numeric(14,2), > 0, not `NaN`)
- `installment_count` (integer, > 0)
- `installment_value` (numeric(14,2), > 0, not `NaN`): derived, see rules
- `number_digits` (integer, 1 to 10, default 4)
- `max_number` (integer, default 9999)
- `associated_number_offset` (integer, default 4871)
- `associated_number_mode` (text, default `linear`; SAN-151, `20270123000000_circular_offset_mode.sql`): `linear` (`N2 = base + offset`) or `circular` (`N2 = B + ((base + offset) mod B)`, `B = (max_number + 1) / 2`)
- `overflow_policy` (text, default `reject`; only `reject` for now)
- `barcode_mode` (text, required, no default): `base_number`, `internal_code`, `external_legacy_code`, `manual_mapping` (semantics in `docs/imports.md`)
- `barcode_pattern` (text, optional, SAN-44): only for `internal_code` / `external_legacy_code`; a Postgres regular expression whose first capture group is the base number (null: the operator types the base number, like `manual_mapping`)
- `overdue_warning_threshold` (integer 1..120, default 3, SAN-142): reports warn about a sale with this many overdue installments or more. Informative only.
- `created_by` (profile, nullable for system actions, `on delete restrict`)
- `created_at`, `updated_at` (set by the database)

Constraints:

- `number_digits` between 1 and 10 (`max_number` is an integer, so at most 2147483647: 10 digits), `max_number > 0`, `associated_number_offset >= 0`.
- `simple_bond_value` and `installment_value` are not `NaN`. Postgres `numeric` accepts `'NaN'` and treats it as greater than every number and equal to itself, so it would otherwise pass `> 0` and the exact-installment check; `±Infinity` is already rejected by `numeric(14,2)`.
- `max_number` fits in `number_digits` (`max_number < 10^number_digits`); 5-digit campaigns use `number_digits = 5`, `max_number = 99999`.
- `associated_number_offset <= max_number` (otherwise no base number is valid).
- `associated_number_mode in ('linear', 'circular')` (`campaigns_associated_number_mode_check`). Circular mode (SAN-151) also needs `max_number + 1` even, so `2 x B = max_number + 1` (`campaigns_circular_max_number_even_range`), and `associated_number_offset < B` (`campaigns_circular_offset_below_block`). The mode is a rule: editable only in draft (`campaigns_guard_write`) and frozen once the campaign has bonds (`campaigns_rules_frozen_with_bonds`).
- `barcode_pattern` (SAN-44, `20261123000000_campaign_barcode_pattern.sql`): at most 200 characters, not blank, no surrounding whitespace (`campaigns_barcode_pattern_format`); null unless `barcode_mode` is `internal_code` or `external_legacy_code` (`campaigns_barcode_pattern_mode`); compiles as a Postgres (ARE) regex with at least one capture group (`campaigns_barcode_pattern_valid`, via `campaign_barcode_pattern_valid()`; embedded options such as a leading `(?i)` are not supported).
- `installment_value * installment_count = simple_bond_value` exactly. `installment_value` is a stored column, not generated: a price that does not divide evenly (60000 in 7 installments) is rejected instead of rounded.

Rules (enforced by triggers for every role, including `service_role`):

- New campaigns start in `draft`.
- Status changes only follow `docs/state-machines.md` (`draft -> active -> closing -> closed`, `draft -> annulled`, `active -> annulled`). Anything else fails with `23514`.
- Activating requires both `starts_at` and `ends_at`; once activated, neither date can be cleared (`23514`).
- Edit windows depend on the status before the update: numbering, installment, `barcode_mode` and `barcode_pattern` rules only while `draft`; dates while `draft` or `active`; name until `closed`/`annulled`. Closed and annulled campaigns are immutable. Edits outside the window fail with `55000`.
- Once a campaign has any bond (annulled ones included), its numbering, value/installment, `barcode_mode` and `barcode_pattern` rules are frozen even while `draft` (`campaigns_rules_frozen_with_bonds`, SAN-22; `55000` `campaign rules cannot be changed once the campaign has bonds`). Name and dates keep their normal windows, and the campaign can still be activated.
- `id`, `created_at` and `created_by` never change. `updated_at` is set on every update.
- Several campaigns can be `active` at the same time.
- Campaigns are never deleted (annul instead): no API role has `DELETE`/`TRUNCATE`, and a trigger blocks the owner too.

Access: `authenticated` can only `SELECT`, and RLS limits it to `campaign.view`. Writes go through permission-checked SQL functions that record the change and its audit row in one transaction (SAN-17). `service_role` has `SELECT`, `INSERT` and `UPDATE`.

Write functions (`20261117000000_campaign_rpcs.sql`, SECURITY DEFINER, executable by `authenticated` only; they act as `auth.uid()`'s active profile):

- `campaign_create(p_name, p_simple_bond_value, p_installment_count, p_number_digits, p_max_number, p_associated_number_offset, p_overflow_policy, p_barcode_mode, p_starts_at, p_ends_at, p_request_id, p_reason, p_barcode_pattern, p_associated_number_mode) returns uuid` (`campaign.create`; `p_associated_number_mode` is the last parameter, default `linear`).
- `campaign_update(p_id, p_name, p_starts_at, p_ends_at, p_expected_updated_at, p_request_id, p_reason) returns boolean` (`campaign.update`).
- `campaign_update_rules(p_id, p_simple_bond_value, p_installment_count, p_number_digits, p_max_number, p_associated_number_offset, p_overflow_policy, p_barcode_mode, p_expected_updated_at, p_request_id, p_reason, p_barcode_pattern, p_associated_number_mode) returns boolean` (`campaign.update_rules`; draft only; the mode is part of the full replacement and of the audit diff).
- `p_barcode_pattern` (SAN-44) is the last parameter, default null, so existing positional callers keep working. It is trimmed (blank = null) and validated with `22023` (`barcode pattern is only used with the internal code or external legacy code barcode modes`, `... must be at most 200 characters`, `... must be a valid regular expression with a capture group for the base number`). `campaign_update_rules` is still a full replacement: omitting the pattern clears it.
- `campaign_transition(p_id, p_to_status, p_reason, p_request_id)`: `active` needs `campaign.update_rules`; `closing`, `closed` and `annulled` need `campaign.close`; annulling needs a reason, the other transitions accept an optional one (stored in the audit log).

`installment_value` is always computed by these functions (`simple_bond_value / installment_count`, rejected with `22023` unless exact to the cent). Updates are full replacements of their fields; a call that changes nothing returns `false` and writes no audit row. Audit actions: `campaign.create` (new value: full snapshot), `campaign.update` / `campaign.update_rules` (old and new value: only the changed fields), `campaign.transition` (old and new `status`). Errors: `42501` no active profile or permission, `22023` invalid input, `P0002` not found, `23514` / `55000` from the constraints and the write guard above, `PT409` stale version (below).

Optimistic concurrency: `updated_at` is the campaign's version. `campaign_update` and `campaign_update_rules` require `p_expected_updated_at`, the `updated_at` the caller loaded (no default). After locking the row (and after the permission, input and not-found checks) they compare it exactly with the current `updated_at`; if it differs (or is null) they raise `PT409` (`campaign was modified by someone else`) and write nothing, not even an audit row. `PT409` is PostgREST's custom-status convention (HTTP 409, never retried); `40001` was ruled out because PostgREST retries serialization failures automatically and without limit, so a stale save would never return. The app keeps `updated_at` as the string PostgREST returned (microsecond precision) and sends it back unchanged in the edit forms' hidden `expectedUpdatedAt` field; a conflict is shown as a 409 asking the user to reload. `campaign_transition` takes no version: it validates the current status under the row lock.

### profiles

Represents application users linked to Supabase Auth.

Suggested fields:

- `id`
- `auth_user_id`
- `full_name`
- `email`
- `status`
- `created_at`

Rules:

- Profiles are never hard-deleted. A user is removed by setting `status = 'inactive'` (and banning the Supabase Auth user), so role assignments and audit actors are preserved.
- `auth_user_id` references `auth.users` with `on delete restrict`: deleting an auth user that has a profile (dashboard or `auth.admin.deleteUser`) fails until the profile is handled. User creation does not hard-delete profiles: `admin_provision_profile` creates the profile, roles and audit row atomically, so when provisioning fails nothing is written and the compensation path only deletes the just-created auth user (which has no profile).
- `email` mirrors `auth.users.email` and is kept in sync by a trigger on `auth.users`; uniqueness is case-insensitive (`lower(email)`).

### roles

Application roles.

Initial values:

- `admin`
- `operator`
- `treasurer`
- `collector`
- `read-only`

### permissions

Granular application permissions.

Suggested fields:

- `id`
- `code`
- `description`

Examples:

- `payment.annul`
- `settlement.close`
- `commission.adjust`
- `draw.freeze_roster`

### role_permissions

Relationship between roles and permissions.

Suggested fields:

- `role_id`
- `permission_id`

### user_roles

Relationship between users and roles.

Suggested fields:

- `user_id`
- `role_id`

Rules:

- `user_id` references `profiles` with `on delete restrict` (profiles are deactivated, not deleted).

### collectors

Collectors or sellers.

Suggested fields:

- `id`
- `display_name`
- `phone`
- `email`
- `address`
- `user_profile_id`
- `status`
- `created_at`

Implemented in SAN-49 (`20261203000000_collectors_buyers.sql`, pgTAP `019`):

- Global, not per campaign (the same people sell year after year). Never deleted: `status` is `active` or `inactive`; DELETE/TRUNCATE are rejected for every role (`23001`).
- Text is stored trimmed (empty → null); `email` lowercased and checked; limits: name 200, phone 50, email 254, address 500.
- `user_profile_id` (optional, unique) links the future collector login: that profile reads its own row without `collector.view` ("own" scope).
- Writes only through `collector_create` / `collector_update` (`collector.manage`, audited as `collector.create` / `collector.update` with the changed keys; `collector_update` takes `p_expected_updated_at`, `PT409` when stale, and returns false for a no-op).
- RLS: SELECT with `collector.view` or `collector.manage`, or the own row. `bonds.current_collector_id` and `commission_rules.applies_to_collector_id` now reference it.

### buyers

Buyers.

Suggested fields:

- `id`
- `type`
- `first_name`
- `last_name`
- `business_name`
- `document_number`
- `tax_id`
- `phone`
- `address`
- `usual_collector_id`
- `notes`
- `created_at`

Implemented in SAN-49 (same migration):

- Global and never deleted. `type` is `individual` (needs a first or last name) or `business` (needs `business_name`). Limits: names 100/200, document and tax id 30, notes 2000.
- `document_number` and `tax_id` hold ONE normalised value each (SAN-187, migration `20270137000000_buyer_identification_single_column.sql`): upper case, only ASCII `[0-9A-Z]` (dots, dashes, spaces and accents removed), `NULL` when nothing is left **or when the value has no digit** (placeholders such as `S/N`, `N/A` or `SD` are not documents and would raise false duplicate warnings; DNI, CUIT, passports, LE and LC always contain digits), enforced by the CHECK constraints `buyers_document_number_valid` / `buyers_tax_id_valid` (`^[0-9A-Z]{1,30}$`). Letters are kept so passports and old LE/LC numbers survive; a DNI or CUIT is digits only. `public.normalize_identification(text)` (immutable, no API grants) is the single SQL rule and `normalizeIdentification` in `src/lib/domain/parties.ts` mirrors it. Normalisation happens on write in `buyer_validate` (so `buyer_create` / `buyer_update`) and in `portal_sale_submit` (a collector's new buyer, document only; since SAN-200 it takes `first_name` and `last_name` apart, both required in the portal, and stores the phone as typed); an update that only changes the typing is not a change and writes no audit entry. The SAN-103 generated columns `*_normalized` and their indexes were dropped.
- Display: the repository (`mapBuyerRow`) formats the stored value with `formatIdentification` (`formatDocument` / `formatTaxId` in `src/lib/format.ts`): 7 or 8 digits are a DNI with dots (`30.111.222`), 11 digits a CUIT 2-8-1 (`30-11122233-4`), anything else as stored. The forms show the formatted text and accept any typing. CSV/xlsx exports use the stored (raw) value. The CUIT check digit (modulo 11) is a **non-blocking warning** in the buyer forms, only for values of 11 digits.
- `document_number` and `tax_id` have partial indexes but are **not unique**: legacy data has duplicate buyers that are normalised by hand, so the screens warn about possible duplicates instead. Duplicate detection (`findBuyersByIdentification`), the portal warning (`portal_buyer_duplicate_warning`) and the buyer search compare the stored document value (the search normalises each word the same way). The portal warning compares phones with `campaign_search_phone` on both sides (SAN-200), so `011 15 2345-6789` and `+54 9 11 2345 6789` are the same phone; it still answers only true or false.
- `scripts/verify-san-187-migration.sh` (run it with `pnpm db:slot`) resets a slot to the migration before this one, inserts legacy-style rows, applies the migration and asserts the result inside a rolled-back transaction. The migration converts existing rows without going through `buyer_update` (no per-row audit and `updated_at` untouched). It prints a report as NOTICEs (values where letters now count, values that become `NULL`, new duplicate groups) and writes one `buyer.identification_normalize` audit entry holding the typed and the new value of every row that changed. Earlier audit entries keep what was typed.
- `usual_collector_id` references `collectors` (any status, so it can stay as history).
- Writes only through `buyer_create` / `buyer_update` (`buyer.manage`, audited as `buyer.create` / `buyer.update`, same concurrency rule as collectors).
- RLS: SELECT with `buyer.view` or `buyer.manage` (SAN-93 gives every action permission its `.view`). `bonds.current_buyer_id` now references it.
- App layer: `src/lib/domain/parties.ts`, `src/lib/server/repositories/parties.ts` (list/search/get), `src/lib/server/services/parties.ts` (writes).

### bonds

Sellable commercial unit: simple bond or pata. Implemented in `20261119000000_bonds.sql` (SAN-22).

Fields:

- `id` (uuid)
- `campaign_id` (FK `campaigns`, `on delete restrict`)
- `kind`: `simple`, `pata`
- `origin`: `printed`, `manual_grouping`
- `internal_code`, `barcode` (text, optional; not blank and without surrounding whitespace)
- `commercial_status`: `created`, `available` (default), `delivered_to_collector`, `sold`, `returned`, `lost`, `annulled`, `closed`
- `financial_status_snapshot`: `no_payments` (default), `partial_payments`, `up_to_date`, `overdue`, `fully_paid`, `uncollectible`, `annulled`
- `current_collector_id`, `current_buyer_id` (uuid, nullable): no FK until `collectors` / `buyers` exist (Phase 5)
- `commercial_unit_count` (integer, default 1)
- `total_value` (numeric(14,2), > 0, not `NaN`)
- `annulled_at`, `annulled_by` (profile), `annul_reason`: set together, only when `annulled` (CHECK `bonds_annulment_consistent`)
- `annulled_from_status`: the status the bond was annulled from (`available` or `sold`). Set by the database when the bond is annulled (callers cannot set it), present only when `annulled` (same CHECK), immutable afterwards (`23001`). Decides whether the bond's numbers can be released (see `bond_numbers`)
- `created_by` (profile, nullable for system/import actions), `created_at`, `updated_at` (set by the database)
- A bond has no import column (SAN-193 dropped `import_session_id`, its composite FK, unique key, index and the `bonds_guard_write_import_session` guard). The import that created a bond is found through `import_session_items.created_bond_id`; the rollback of an import (SAN-47) finds its bonds through the distinct `created_bond_id` of its items.

Rules (constraints and the `bonds_guard_write` trigger, for every role):

- A simple bond is always `printed` and has `commercial_unit_count = 1`. A pata has `commercial_unit_count = N >= 2` (its number of base numbers) and is `printed` or `manual_grouping`.
- `total_value = campaigns.simple_bond_value * commercial_unit_count`, checked on insert (`23514`). The rules it depends on are frozen once the campaign has bonds.
- Bonds are created only while the campaign is `draft` or `active` (`55000` otherwise), in `available` (manual entry of simple bonds and printed patas, and every bond created by an import), with `financial_status_snapshot = no_payments`. Imported bonds are never created in `created` (reserved for future phases): only `import_session_confirm` creates them, always `available`.
- `commercial_status` changes follow `docs/state-machines.md` (Bond), including `available -> annulled` for a bond loaded by mistake (`23514` otherwise). `annulled_at` and `annulled_from_status` are set by the database.
- `id`, `campaign_id`, `kind`, `origin`, `commercial_unit_count`, `total_value`, `created_at`, `created_by` never change (`23001`).
- `annulled` and `closed` bonds are immutable except for `financial_status_snapshot` (`55000`).
- While a simple bond is an active member of a manual pata (`bond_groups`), its commercial data (status, codes, collector, buyer, annulment) cannot change (`55000`): it is operated through the pata. It keeps its own commercial status; there is no separate "grouped" status.
- A manually grouped pata is sold as a whole: it can only leave `available` (other than by annulment, after ungrouping) with all its members, i.e. `commercial_unit_count` active `bond_groups` rows (`55000` otherwise).
- `barcode` and `internal_code` are unique per campaign among bonds that hold them (partial unique indexes `bonds_campaign_barcode_key`, `bonds_campaign_internal_code_key`, `where commercial_status <> 'annulled' or annulled_from_status is distinct from 'available'`). Same rule as number release: only the codes of a bond annulled by mistake (`annulled_from_status = 'available'`) can be entered again; the codes of a bond annulled from `sold` (annulled sale) stay held (`23505`).
- Bonds are never deleted (annul instead): no API role has `DELETE`/`TRUNCATE`, and a trigger blocks the owner too.

Access: `authenticated` can only `SELECT`, and RLS limits it to `bond.view` (same for `bond_numbers` and `bond_groups`). Writes go through permission-checked, audited SQL functions (SAN-23, below): creating bonds and grouping/ungrouping manual patas need `bond.create`, annulling needs `bond.annul` (there is no `bond.update` permission). `service_role` has `SELECT`, `INSERT` and `UPDATE`.

#### Bond write functions

`20261120000000_bond_rpcs.sql` (SAN-23). SECURITY DEFINER with an empty `search_path`, executable by `authenticated` only; they act as `auth.uid()`'s active profile. Each one, in one transaction: resolves the actor (`current_profile_id()`), checks the permission (`has_permission()`), locks the campaign `FOR SHARE` (so it serializes against `campaign_update_rules` / `campaign_transition`, which lock `FOR UPDATE`) and then the bonds involved, validates, writes, and inserts exactly one `audit_log` row. A rejected call writes nothing. All four only work while the campaign is `draft` or `active` (`55000` otherwise).

- `bond_create(p_campaign_id, p_base_numbers integer[], p_internal_code, p_barcode, p_request_id, p_reason) returns uuid` (`bond.create`): one base number creates a simple bond, N >= 2 a printed pata. Kind, `commercial_unit_count = N`, the associated numbers (`base + associated_number_offset`) and `total_value = simple_bond_value * N` are computed from the campaign; the client only sends base numbers and optional codes (trimmed, blank = none). The bond starts `available`. Rejected with `22023`: no/null/negative base numbers, a number above `max_number`, an associated number above `max_number` (overflow, `reject` policy), or a number repeated inside the bond (two equal bases, a base equal to another base's associated number, or a base equal to its own associated number when the offset is 0). Audit `bond.create` (new value: snapshot with the numbers).
- `bond_group_into_pata(p_campaign_id, p_member_bond_ids uuid[], p_internal_code, p_barcode, p_request_id, p_reason) returns uuid` (`bond.create`): manual pata (`origin = manual_grouping`, no numbers of its own) from N >= 2 distinct simple bonds of that campaign that are `available` and not active members of another pata. Total `simple_bond_value * N`, status `available`, one `bond_groups` row per member. Members keep their numbers and status. Members are locked in id order. Audit `bond.group` (new value: snapshot with the members).
- `bond_ungroup_pata(p_pata_bond_id, p_reason, p_request_id)` (`bond.create`, reason required): only for an `available` manual pata. Every active membership row gets `ungrouped_at`, `ungrouped_by` and the reason (never deleted), and the pata is annulled (`available -> annulled`) with the same reason; its members are free again. Audit `bond.ungroup` (old/new: status and members).
- `bond_annul(p_bond_id, p_reason, p_request_id)` (`bond.annul`, admin only in the seed; reason required): only for an `available` simple bond or printed pata that is not an active member of a manual pata. Sets the annulment columns (the guard records `annulled_from_status = available`) and releases every live number of the bond (`released_at`, `released_by`) so they can be entered again. A manual pata is not annulled directly (`55000`, ungroup it). Annulling sold bonds is Phase 10. Audit `bond.annul` (old/new: status and the released numbers).

Duplicates: participating numbers are checked by the unique index itself (the insert is attempted and a `unique_violation` is caught and re-raised), so the check also holds under concurrent inserts. The error is `23505` with the message `number 0068 is already used by bond <id>` (the lowest conflicting number, padded to the campaign's digits) and a JSON `DETAIL` listing every conflict: `{"conflicts":[{"number":68,"formatted":"0068","bond_id":"…","number_kind":"base"}, …]}`. Duplicate codes raise `23505` `internal code X is already used by bond <id>` / `barcode X is already used by bond <id>` with `{"internal_code"|"barcode": …, "bond_id": …}` in `DETAIL`.

Errors: `42501` no active profile or permission, `22023` invalid input (above; also fewer than 2 / repeated / null members, a member of another campaign or not simple, ungrouping something that is not a manual pata, missing reason), `P0002` campaign or bond not found, `23505` duplicate number or code, `55000` campaign not draft/active, bond or pata not `available`, member already grouped, annulling a grouped member or a manual pata; the SAN-22 constraints and triggers remain as backstops (`23514`, `23001`).

App layers: `src/lib/domain/bonds.ts` (pure rules: participating numbers, intra-bond collisions, campaign conflicts, composition and value, manual grouping), `src/lib/schemas/bond.ts` (Zod form schemas), `src/lib/server/repositories/bonds.ts` (`getBondById` with numbers and active group membership, `listBondNumbersByCampaign`), `src/lib/server/services/bonds.ts` (`createBond`, `groupBondsIntoPata`, `ungroupPata`, `annulBond`; SQLSTATEs mapped to `BondServiceError` kinds with HTTP statuses, duplicate conflicts parsed from `DETAIL`).

### bond_numbers

Participating numbers associated with bonds. Implemented in `20261119000000_bonds.sql` (SAN-22).

Fields:

- `id`
- `campaign_id`, `bond_id`: composite FK to `bonds (id, campaign_id)`, so a number always belongs to its bond's campaign
- `number_value` (integer, >= 0)
- `number_kind`: `base`, `associated`, `extraordinary` (`extraordinary` is legacy only: SAN-152 stopped creating it; old rows and frozen rosters that reference it stay valid)
- `source_base_number_id`: for `associated`, the base number it derives from (required, same bond: composite FK to `bond_numbers (id, bond_id)`); null for `base`
- `created_at` (set by the database)
- `released_at`, `released_by` (profile): set together when the number is released (see below)
- `barcode` (text, optional, SAN-44): the barcode of an imported row, kept with its base number (only `base` numbers, CHECK `bond_numbers_barcode_base_only`; not blank, no surrounding whitespace). An imported pata stores its `grupo_pata` as the pata bond's `barcode` and each row's barcode here. Immutable (`23001`)

Rules (constraints and the `bond_numbers_guard_write` trigger):

- `number_value <= campaigns.max_number` (`overflow_policy = reject`), `23514` otherwise.
- `associated` number = `public.bond_associated_number(base, offset, max_number, mode)` (SAN-151): the base number + `campaigns.associated_number_offset` in `linear` mode, `B + ((base + offset) mod B)` in `circular` mode (B = (max_number + 1) / 2, bases `0..B-1`, so the associated numbers cover `B..2B-1` exactly once and, with the bases, the whole range `0..2B-1` without collisions). One immutable SQL function is the only formula: `bond_numbers_guard_write`, `bond_validate_base_numbers`, `bond_create` and the import staging/confirmation call it; `numbering.ts` (`associatedNumberFor`) mirrors it. At most one associated number per base.
- A bond has at most `commercial_unit_count` base and `commercial_unit_count` associated numbers (a simple bond: 1 + 1; a printed pata of N: N + N). Legacy extraordinary numbers (created before SAN-152) are not limited; no new ones are created.
- A manually grouped pata has no numbers of its own: its members (simple bonds) keep theirs.
- Numbers cannot be added to an annulled bond. Every column but the release is immutable (`23001`); a released number is immutable (`55000`).
- Never deleted.

Uniqueness (deviation from the original design): instead of a plain unique `(campaign_id, number_value)`, uniqueness applies to numbers that were **not released** (partial unique index `bond_numbers_campaign_number_key ... where released_at is null`). When a bond loaded by mistake is annulled, its numbers are released (`released_at`, `released_by`; allowed only once the bond is `annulled` **and** its `annulled_from_status` is `available`, `55000` otherwise): the rows stay as history and the same number can be entered again on a new bond. A bond annulled from `sold` (annulled sale, Phase 10) keeps its numbers held: they are never released and no other bond can take them. A participating number therefore still points to at most one live bond per campaign.

Barcode namespace (SAN-44): a barcode identifies at most one live thing per campaign, across `bonds.barcode` and `bond_numbers.barcode`. Live means, for a bond, not annulled from `available` (the predicate of `bonds_campaign_barcode_key`) and, for a number, not released (partial unique index `bond_numbers_campaign_barcode_key ... where barcode is not null and released_at is null`). Across the two tables the triggers `bonds_guard_write_barcode` / `bond_numbers_guard_write_barcode` (`campaign_barcode_guard()`) take a transaction advisory lock on (campaign, barcode) and look for a live holder in the other table, so concurrent writers serialize; a conflict is `23505` `barcode X is already used by bond <id>` (constraint `campaign_barcode_unique`, `DETAIL` `{"barcode": …, "bond_id": …}`). `bond_create` / `bond_group_into_pata` report it like any duplicate barcode (`bond_raise_duplicate` also looks among bond numbers). Freeing follows the number-release rule: codes of a bond annulled from `available` and of released numbers can be used again; codes of a bond annulled from `sold` stay held.

Notes:

- The visible number is derived from `number_value` and `campaign.number_digits`.
- Do not use `char(4)` or fixed length.

### bond_groups

Tracks the composition of manually assembled patas and their grouping/ungrouping history. Implemented in `20261119000000_bonds.sql` (SAN-22).

Fields:

- `id`
- `pata_bond_id`, `member_bond_id` (FK `bonds`)
- `grouped_at` (set by the database), `grouped_by` (profile, required)
- `ungrouped_at` (set by the database), `ungrouped_by` (profile)
- `reason`: the ungrouping reason. Null while the membership is active; required (not blank), together with `ungrouped_at` and `ungrouped_by`, once ungrouped (CHECK `bond_groups_ungrouping_consistent`)

Rules (constraints and the `bond_groups_guard_write` trigger):

- Only applies to patas with `kind = pata`, `origin = manual_grouping`. Members are simple bonds of the same campaign.
- Printed patas do not use this table (their composition is intrinsic: they own their numbers).
- Both the pata and the member must be `available` to group; a pata has at most `commercial_unit_count` active members.
- A member bond can only belong to one active pata at a time (partial unique index on `member_bond_id` where `ungrouped_at IS NULL`).
- Ungrouping does not delete the row; it sets `ungrouped_at`, `ungrouped_by` and `reason`. Only an `available` pata can be ungrouped (`55000` for `delivered_to_collector`, `returned`, `sold`, etc.). The guard locks the pata row (`FOR UPDATE`) before checking its status, so an ungrouping and a concurrent status change of the pata serialize: whichever commits first wins and the other fails (a pata never leaves `available` without its members). Ungrouped rows are immutable; the composition columns never change.
- Through the app (`bond_ungroup_pata`, SAN-23) ungrouping also annuls the pata with the same reason, so the members are free again.

### bond_assignments

History of bond delivery, return, and reassignment.

Suggested fields:

- `id`
- `campaign_id`
- `bond_id`
- `collector_id`
- `assignment_type`
- `status`
- `assigned_at`
- `returned_at`
- `created_by`
- `notes`

Types:

- `delivery`
- `return`
- `reassignment`
- `lost`

### delivery_notes

Delivery notes.

Suggested fields:

- `id`
- `campaign_id`
- `note_number`
- `collector_id`
- `status`
- `issued_at`
- `created_by`
- `notes`

### Delivery note bonds

There is no items table (`delivery_note_items` was dropped in SAN-191). The bonds of a note are the `bond_assignments` rows with that `delivery_note_id` (`delivery`, `reassignment` and `return` rows always carry one; a partial unique index on `(delivery_note_id, bond_id)` keeps a bond once per note). Assignments are never deleted, so a note keeps listing its original bonds after they are reassigned or returned. A hand-assembled pata appears as the pata bond alone; its legs are rebuilt from `bond_groups` at read time.

Implemented in SAN-53/54 (`20261204000000_bond_delivery.sql`, pgTAP `020`):

- `bond_assignments` is the custody history. A `delivery` or `reassignment` row is the bond's custody while `active` (at most one active row per bond, unique index); it is closed as `returned`, `reassigned` or `lost` (the only update allowed, `returned_at` set by the database). `return` and `lost` rows are events; a loss stores `responsible_party`, `lost_on` and the reason in `notes`, and its `collector_id` is null when the bond was never delivered.
- `delivery_notes` are numbered per campaign (`note_number`, serialised with an advisory lock) and record `reason` (`delivery` or `reassignment`: a reassignment issues a note for the new collector). Notes are immutable; annulling a note is Phase 10.
- Composite FKs keep notes, assignments and bonds in the same campaign. Nothing is deleted (`23001`).
- Writes only through `bond_deliver` / `bond_reassign` (`bond.assign`), `bond_return` (`bond.return`: `delivered_to_collector → returned → available`, collector cleared) and `bond_mark_lost` (`bond.mark_lost`: available or delivered → `lost`, collector cleared; responsible party, a non-future date and a reason are required). A sold bond is never returned, reassigned or marked lost here (`55000`). Each bond change audits `bond.deliver` / `bond.reassign` / `bond.return` / `bond.mark_lost`, and each note `delivery_note.issue`.
- RLS: readable with `bond.view` or a delivery permission; a collector's own login sees what was handed to it. With today's matrix the operator assigns (`bond.assign`) but returns and losses are admin-only.
- App layer: `src/lib/domain/deliveries.ts`, `src/lib/server/repositories/deliveries.ts`, `src/lib/server/services/deliveries.ts`.

### sales

Sale of a bond to a buyer.

Suggested fields:

- `id`
- `campaign_id`
- `bond_id`
- `buyer_id`
- `collector_id`
- `sold_at`
- `payment_mode`
- `total_amount`
- `status`
- `created_by`
- `uncollectible_at`, `uncollectible_by`, `uncollectible_reason`: the manual, final uncollectible
  mark (SAN-106). All three are set together by `sale_mark_uncollectible`, or all are null.

### payment_plans

Payment plan generated for a sale.

Suggested fields:

- `id`
- `sale_id`
- `installment_count`
- `total_amount`
- `status`

### installments

Installments of the payment plan.

Suggested fields:

- `id`
- `payment_plan_id`
- `installment_number`
- `due_date`
- `amount`
- `status`: `pending`, `paid` or `annulled` (SAN-194, `20270142000000_installment_status_facts_only.sql`)

Constraints:

- Unique `(payment_plan_id, installment_number)`.

Computed, never stored (SAN-194): **vencida** = `pending` and `due_date` before today in Buenos Aires
(`installment_is_overdue(status, due_date)`); **pagada por adelantado** = `paid` and the `payment_date` of its last
confirmed applied payment is before `due_date` (`installment_is_advance`, with `installment_last_payment_date`);
`installment_display_status` gives `pending | overdue | paid | paid_advance | annulled` to the readers (reports,
portal). TypeScript mirrors them in `src/lib/domain/installment-state.ts`. `installment_recompute_status(id)` is
the only writer of `status` (internal, SECURITY DEFINER, no API grants): it derives `pending`/`paid` from the
confirmed `payment_installments`. The legacy values `overdue` and `paid_advance` were migrated to `pending` and `paid`.

Rules (SAN-58, `20261205000000_sales.sql`):

- A bond has at most one `active` or `pending` sale (`sales.status`: `active`, `annulled`,
  `pending`, `rejected`, `expired`; SAN-177, SAN-195, SAN-179). Pending reserves custody while the bond stays delivered; a
  sale's bond belongs to the sale's campaign. `payment_mode` is `full_payment` (a one-installment
  plan) or `installments`. A sale has at most one `active` payment plan (1 to 120 installments).
- Staff sales start `active`; collector submissions start `pending` and may become `active` or
  `rejected` through an audited staff review, or `expired` (SAN-179).
- **Pending sale expiry (SAN-179, `20270181000000`).** Each campaign has `pending_sale_expiry_days`
  (default 14) and `pending_sale_warning_days` (default 3, shorter than the expiry), changed with
  `campaign_update_pending_sale_expiry` (`campaign.update`, draft or active, audited
  `campaign.update_pending_sale_expiry`); activation does not freeze them. A pending sale is overdue once
  `created_at` (when the collector sent it) plus the expiry days has passed. `sale_expire_overdue(campaign)`
  (`sale.create`, like rejecting) expires every overdue pending sale of the campaign through
  `sale_expire_internal`: the same locks and effects as `sale_reject_collector_submission` (bond freed,
  plan annulled, cash disposed, claims closed), but the sale ends `expired` with the system reason «Venció
  sin confirmar: pasaron N días desde que se envió.», `reviewed_by` set to who ran it, and the audit
  `sale.collector_expire`. `sale_review_internal` keeps its signature: the transaction-local flag
  `app.sale_expire` (the sale id) turns its rejection into an expiry. There is no scheduler until SAN-199:
  the office runs it from «Ventas por confirmar», which shows each sale's deadline and warns inside the
  warning days; a future job calls the same function. The collector keeps the buyer of an expired sale, as
  of a rejected one, and reads the expiry and its reason in the portal. Plans start `active`, installments `pending`.
  After confirmation only the existing audited correction/status paths apply: sale
  `active -> annulled` (reserved: no flow annuls a sale yet), plan `active -> annulled`, installments as in
  `docs/state-machines.md` "Installment". Amounts, dates and parties never change.
  Buyer and collector corrections edit the sale in place and leave it `active`; the change lives in
  the audit. There is no `corrected` sale status (removed in SAN-195: nothing wrote it).
- The uncollectible mark (`uncollectible_at/_by/_reason`) exists only on `active` sales
  (`sales_uncollectible_active_check`, SAN-195). Corrections keep it. A future annulment must clear
  it in the same audited operation, leaving the previous mark in the audit `old_value`.
- Nothing is deleted. Writes go through audited functions (`sale.create`, SAN-59; `sale.correct`,
  Phase 10). Readers: `bond.view`, `sale.create`, `sale.correct`, and a collector's own login for
  its sales.

### movement_claims (SAN-210)

A collector's typed claim of a transfer ("operation N, or amount X at date/time T, pays installments I..J of sale S"). Design: `docs/received-money-design.md` 3.3, 5.2, 5.9.

- `collector_id` comes from the session; `sale_id` must be an own sale. `operation_number` is normalised like the movement's; without it `claimed_amount` and `claimed_paid_at` are required. `installments` is a jsonb array of `{installment_id, amount}`.
- `status`: `open`, `matched`, `conflict`, `withdrawn`, `expired`. `match_kind`: `operation_number` (strong, allocation method `collector_claim`) or `amount_window` (weak, `collector_claim_window`). `match_note` records what the matcher did (`proposed`, `needs_review`, `already_allocated`, `no_allocation`, `not_applicable`, `conflict`). `ambiguous` marks a claim that stays open with several candidates, or a second claim of the same collector on the same movement.
- Unique: `(claimed_by, request_id)`; one active claim per `(collector_id, operation_number)` and per `(movement_id, collector_id)`.
- Never deleted; facts immutable; closed claims (`withdrawn`, `expired`) cannot change. Read with `movement.view` only; all writes go through audited SECURITY DEFINER functions (`movement_claim_submit`, `movement_claim_rematch`, `movement_claim_withdraw`, `movement_claim_expire`, `movement_claim_resolve`) and the matcher run by `movement_ingest`.
- `needs_review` for a weak match comes from `movement_claim_conflict_signals(movement_id, collector_id)` (the single place of the rule; S1-11 extends it with the `payer_account_buyers` check). Collectors never see payer data; a `conflict` claim is shown to them as `in_review`.
- `received_movements.review_discrepancy` (SAN-210) tracks a bank discrepancy (amount or date differ on corroboration) apart from the claim review reasons: resolving a claim conflict never clears it; only `movement_review_clear` does. `movement_claim_reevaluate_weak(movement_id)` (internal) re-checks the payer signals of pending weak proposals when payer data arrives late; `movement_ingest` calls it on corroboration and S1-11 calls it from `movement_set_payer`.
- Matching window: 24 hours (constant `movement_claim_window()` until the settings ticket S1-16). Expiry is manual in Stage 1.

### payments

SAN-204 adds nullable `received_movement_id` (restricted FK), `paid_at`, `confirmed_at` and `confirmed_by` (both set together), `rendered_at`, and `counts_from_date`; `counts_from_date_overridden` defaults to false. The Buenos Aires date of `paid_at`, when present, must equal `payment_date`. A partial unique index allows only one non-annulled, non-adjusted payment per movement and sale. Drafts require no settlement; other statuses require a settlement, an annulment, or a movement.

The transaction-local `app.movement_confirm = on` permits a confirmed movement payment without settlement and its installment applications; `app.eligibility_override = on` permits eligibility fields to change. Proposed allocations of other movements reserve installment balance. Movement facts are immutable once set; rendering can be recorded once. A confirmed movement payment can be attached to an open settlement of its collector, detached while open, and attached again; direct reassignment is forbidden. Conservatively, attachment and detachment cannot simultaneously change status. Existing correction replacements must preserve movement and confirmation facts; support for correcting movement payments remains subsequent work.

Recorded payments.

Suggested fields:

- `id`
- `campaign_id`
- `sale_id`
- `collector_id`
- `buyer_id`
- `settlement_id`
- `amount`
- `payment_method`
- `payment_date`
- `status`
- `created_by`
- `created_at`
- `annulled_by`
- `annulled_at`
- `annulment_reason`

Methods:

- `cash`
- `transfer`

States:

- `draft`
- `pending_in_settlement`
- `confirmed`
- `annulled`
- `adjusted`

Implemented in SAN-62 (`20261214000000_payments_settlements.sql`):

- A payment belongs to the same campaign as its sale and, when present, its settlement (composite
  foreign keys). Its amount, method, date, sale, buyer and collector are immutable; corrections
  annul the payment and create a replacement.
- New payments are `draft` or `pending_in_settlement`; transitions are `draft ->
 pending_in_settlement -> confirmed|annulled` and `confirmed -> annulled|adjusted`. Annulment
  requires actor, timestamp and a trimmed non-blank reason. Drafts have no settlement, while
  pending payments require an open settlement of their collector; confirmed payments retain it.
  SAN-194 CHECK `payments_draft_settlement_consistent`: `status = 'draft'` if and only if `settlement_id is null`, with one
  exception: a rejected draft is `annulled` without a settlement (it never entered one). A payment annulled or adjusted
  after its settlement keeps it.
- Payment dates default to the current date in `America/Argentina/Buenos_Aires`.
- Payments are applied to installments through `payment_installments`. An application must target
  the active payment plan of the payment's sale, is immutable, and non-annulled applications can
  never exceed the installment amount.
- Payment readers need `payment.view` (or a payment action permission), and a collector login can
  read its own payments. Direct writes are revoked; SAN-63 supplies audited write functions.

### payment_installments

Relationship between payments and covered installments.

Suggested fields:

- `payment_id`
- `installment_id`
- `amount_applied`

### settlements

Collector settlements.

Suggested fields:

- `id`
- `campaign_id`
- `settlement_number`
- `collector_id`
- `status`
- `opened_at`
- `closed_at`
- `created_by`
- `closed_by`
- `total_cash`
- `total_transfer`
- `total_amount`
- `commission_amount`
- `commission_paid_amount`
- `net_to_firefighters`
- `notes`

Rule:

- Totals can be saved as a snapshot at closing, but must be reconstructable from payments and entries.

Implemented in SAN-62:

- Settlement numbers are unique per campaign; a settlement is tied to one collector and campaign.
  Totals are non-negative and `total_amount` equals `total_cash + total_transfer`; notes are trimmed non-blank text of at most 2,000 characters, and
  changes to totals are permitted only while it is `open`. The SAN-63 write functions compute
  settlement totals from payments and applications; users do not enter totals.
- Statuses follow `open -> closed|annulled` and `closed -> corrected`; closing records `closed_at`
  and `closed_by`. Closed, annulled and corrected settlements are otherwise immutable.
- Readers need `settlement.view` (or a settlement action permission), and a collector login can
  read its own settlements. Nothing in this financial history can be deleted or truncated.
- A payment's `annulment_reason` is trimmed non-blank text of at most 1,000 characters, the same
  limit as `audit_log.reason` (SAN-97), because the audited annulment copies it there.

### commission_rules

Commission rules per campaign. Implemented in SAN-20
(`20261118000000_commission_rules.sql`; decisions in `docs/commissions.md`).

Fields:

- `id`
- `campaign_id` (FK `campaigns`)
- `rule_type`: `cash_full_payment`, `installment_first`, `installment_middle`, `installment_last`,
  `custom`
- `installment_number`: required (1..`campaigns.installment_count`) for `custom`, null otherwise
- `percentage` `numeric(5,2)` (0 < p <= 100) or `fixed_amount` `numeric(14,2)` (> 0, not `NaN`): exactly one
- `applies_to_collector_id`: null for general rules; no FK until `collectors` exists (Phase 5)
- `valid_from`, `valid_to`: calendar days, both inclusive; `valid_to` null = open-ended
- `status` (`active`, `annulled`), `annulled_at`, `annulled_by`, `annul_reason`
- `created_by`, `created_at`, `updated_at`

Rules:

- Active general rules of the same campaign + `rule_type` (+ `installment_number`) cannot overlap
  in validity (EXCLUDE constraint `commission_rules_no_overlap`, extension `btree_gist`).
- Never deleted: annulled with a reason. An annulled rule always records `annulled_at`,
  `annulled_by` and a non-blank `annul_reason`, an active one none of them (CHECK
  `commission_rules_annulment_consistent`). Annulled rules are immutable.
- Writable only while the campaign is `draft` or `active`, only through the audited
  `commission_rule_*` functions (`commission.rule_manage`); readable with `commission.view`.
- The functions reject `NaN` and `±Infinity` values with `22023` (their parameters are
  unconstrained `numeric`); the table CHECKs reject `NaN` too.
- Optimistic concurrency, same as campaigns: `commission_rule_update(p_id, p_rule_type,
p_installment_number, p_percentage, p_fixed_amount, p_valid_from, p_valid_to,
p_expected_updated_at, p_request_id, p_reason)` requires the rule's `updated_at` as loaded and
  raises `PT409` (HTTP 409 through PostgREST) without writing (no audit row) if the rule changed
  since. `p_valid_to` has no
  default (pass null for open-ended). `commission_rule_annul` takes no version.

### collector_ledger_entries

Collector current account ledger.

SAN-190: the legacy `commission_adjustments` table is dropped (`20270139000000_drop_commission_adjustments.sql`; it fails if the table has rows). A manual adjustment (`commission_adjust`) is only a ledger row (`adjustment_in_favor_of_*`) with `settlement_id`, `payment_id`, `reason` and `created_by`; `settlement_corrections` stays immutable through the generic `forbid_update_immutable`.

Suggested fields:

- `id`
- `campaign_id`
- `collector_id`
- `settlement_id`
- `payment_id`
- `entry_type`
- `direction`
- `amount`
- `status`
- `occurred_at`
- `created_by`
- `reason`

`direction` values:

- `collector_credit`
- `collector_debit`

Rule:

- Collector balance is calculated by summing non-annulled entries.
- Implemented in SAN-67 (`20261216000000_commission_ledger.sql`): entries are append-only.
  Their amount is positive `numeric(12,2)` (not `NaN`); their seven types and the three statuses
  are defined in `docs/state-machines.md`. A recorded entry can only become `annulled` (with
  actor, timestamp and a required trimmed `annul_reason`, at most 1000 characters) or `compensated`.
  The original `reason` is immutable, including during annulment; `annul_reason`, `annulled_by`
  and `annulled_at` must all be null for non-annulled entries. All historical fields are
  immutable. Optional settlement/payment references must match the entry campaign and collector.
  Readers need `collector.ledger.view` or `collector.ledger.adjust`, while a collector login can
  read only its own rows. Future SAN-68/69 audited functions own all writes.
- SAN-107/108 (`20270113000000_ledger_memo_entries.sql`): `affects_balance boolean` (false only for
  the `cash_settled` / `transfer_received_by_firefighters` reference entries and their annulments,
  which every balance leaves out) and `original_entry_id` (the entry a compensation offsets: same
  campaign and collector, opposite direction, never more than what is left of it). See
  `docs/commissions.md`.
- SAN-189 (`20270136000000_ledger_single_read_write_point.sql`): `ledger_signed_amount(...)` is the
  single read primitive for balances and `ledger_insert_entry(...)` the single (internal) write
  point that computes `affects_balance`. Removed: `portal_ledger_affects_balance_expr()` and the
  `other_movements` column of `portal_my_ledger_summary`.

### draws

Draws.

Suggested fields:

- `id`
- `campaign_id`
- `draw_type`
- `name`
- `draw_date`
- `payment_cutoff_at`
- `required_installment_number`
- `eligibility_rule`
- `status`

Types:

- `monthly`
- `extraordinary_full_payment`
- `final`
- `consolation`

### draw_rosters

#### SAN-75 storage decisions

Implemented by `20261223000000_draws.sql`, pgTAP `037`, and `src/lib/domain/draws.ts`.
No write RPC is introduced: all API roles (including service_role) lack DML; future audited
SECURITY DEFINER RPCs must write the audit row in the same transaction.

- Draw names are trimmed, non-blank, at most 200 Unicode code points. Monthly draws require
  an installment; any non-null installment is in 1..campaign.installment_count. Other types may
  supply one (notably consolation) or leave it null. Eligibility configuration is a JSON object,
  default `{}`: draw type and installment define the documented baseline, while future generation
  code interprets optional configuration for consolation exclusions. The extraordinary draw (SAN-152) uses each bond's own base and associated numbers. This
  migration does not compute eligibility, generate extra numbers, or validate a configuration schema.
- Draws start scheduled and follow exactly the Draw state machine. Only scheduled rules can be
  edited. Closed and annulled rows are wholly immutable. Scheduled annulment requires
  `annulled_at`, `annulled_by`, and a separate trimmed non-blank `annul_reason` (1000 code points).
  Dates are calendar dates; cutoff is an absolute timestamptz. No undocumented cutoff/date ordering
  or prohibition on historical draws is imposed.
- The docs do not specify roster states: choose `generated -> frozen | superseded`, both terminal.
  Regeneration supersedes the generated row and creates a new row; it never deletes history.
  A frozen roster cannot even become superseded. One frozen roster per draw is enforced by a
  partial unique index. Freeze actor and timestamp exist iff frozen. Multiple generated rows are
  allowed so a future transactional generation RPC can publish a replacement.
- Entries are editable only under a generated roster, never moved between rosters. A trigger
  verifies the bond, bond-number identity, stored number value, and draw all match one campaign
  on INSERT and UPDATE. Immutable draw/roster campaign ancestry prevents later mismatches.
  Both `(draw_roster_id, bond_number_id)` and `(draw_roster_id, number_value)` are unique:
  even a released/reused number cannot occur twice in the same historical roster. The latter
  index also serves the requested composite lookup. Snapshots are required JSON objects;
  unavailable buyer/collector information may use `{}`. Ineligibility needs a trimmed non-blank
  reason of at most 1000 code points iff not eligible.
- Entry admission/edits lock the roster FOR SHARE to serialize against freeze. Future write RPCs
  must lock draw, then roster, then entries; they must not acquire a draw lock after roster locks.
  These tables never take a financial ledger lock. Real two-session dblink tests cover freeze
  first and admission first. Delete and truncate are forbidden for all three tables.
- Campaign count reductions cannot invalidate existing draws. Draw creation/installment edits
  take a campaign SHARE lock, and the reverse campaign guard checks draws. Future rule-edit RPCs
  must acquire campaign before draw (then roster/entries); status-only draw writes do not acquire
  campaign locks. Two further dblink races cover both admission/count-reduction orderings.
- Read RLS accepts any seeded draw permission, including load_winner. The original seed has all
  six permissions: admin has all, operator has load_winner, treasurer freeze_roster/load_winner;
  later SAN-93 grants their implied draw.view. Thus admin/operator/treasurer read all three
  tables, collector and read_only read none. There is deliberately no collector-own snapshot
  exception: permissions.md reserves portfolio access for a later feature, and snapshots expose
  other buyers. The RLS helper has an explicit authenticated EXECUTE grant (SAN-102); internal
  triggers have none.
- State/roster synchronization, nonempty roster generation, campaign operational status, audit
  request context, and permission-checked write APIs belong to subsequent draw RPC tickets.
  The storage guard does not assume those future RPCs exist or introduce a fake write API.
- Existing pgTAP 008's explicit truncate dependency list now includes roster entries, because
  their new bond FK must not mask the original owner-level prohibition with a missing-table error.

Validation: local reset and `supabase test db` passed **37 files / 2323 assertions**, including
**190 assertions** in 037 and four real two-session races (no concurrency skips).
`pnpm check`: **0 errors / 0 warnings**; `pnpm lint`: passed; `pnpm test`:
**117 files / 1482 tests**; after local admin/fixture seeding, `pnpm test:integration`:
**22 files / 186 tests**. The first integration attempt lacked seeded users and failed sign-in;
seeding and rerunning passed. Run pgTAP after reset, before integration: pre-existing suites
027/028/030/032 use global financial/audit counts and fail on integration leftovers; those unrelated
assertions are not changed here. All 037 counts/denial audits are scoped to its own fixtures.
Race cleanup uses transaction-local `session_replication_role = replica` in the owner-only test
connection and exact fixture ids, avoiding ALTER TABLE locks against the local test transaction.

Draw rosters.

Suggested fields:

- `id`
- `draw_id`
- `status`
- `generated_at`
- `frozen_at`
- `generated_by`
- `frozen_by`

### draw_roster_entries

One row per participating number of a roster. **Append-only** (SAN-192).

Columns:

- `id`
- `draw_roster_id` (FK, `on delete restrict`)
- `bond_id`, `bond_number_id` (FK, `on delete restrict`), `number_value`
- `buyer_snapshot`, `collector_snapshot` (jsonb, see below)
- `eligible`, `ineligibility_reason`
- `created_at`, `created_by`

There is deliberately **no `updated_at`** (and no `set_updated_at` trigger): an entry never changes.

Rules:

- Save enough snapshots to justify historical results even if current data changes.
- Entries are only inserted, and only into a roster in `generated` status. UPDATE, DELETE and
  TRUNCATE raise `23001` for every role, the table owner included (triggers
  `draw_roster_entries_forbid_update/_delete/_truncate`). API roles hold SELECT only.
- Regenerating a roster creates a NEW roster with new entries and marks the previous roster
  `superseded`; it never modifies entries. Purging superseded rosters is out of scope (a future
  explicit, audited function would be needed).
- `buyer_snapshot` must be an object with the keys `id`, `first_name`, `last_name`,
  `business_name`, `document_number`, `tax_id`; `collector_snapshot` an object with `id`,
  `display_name`, `user_profile_id`. Every value is a string or JSON `null` (a number without a
  buyer or collector carries the keys with `null`; `{}` is invalid); `id` and `user_profile_id`,
  when strings, must look like uuids. Extra keys are tolerated. Enforced by the CHECK constraints
  `draw_roster_entries_buyer_snapshot_shape` and `draw_roster_entries_collector_snapshot_shape`.

### prizes

Draw prizes.

Suggested fields:

- `id`
- `draw_id`
- `name`
- `description`
- `position`
- `status`

### winning_numbers

Loaded winning numbers.

Suggested fields:

- `id`
- `draw_id`
- `prize_id`
- `number_value`
- `matched_roster_entry_id`
- `result_status`
- `loaded_by`
- `loaded_at`
- `notes`

Result states:

- `pending_review`
- `eligible_winner`
- `not_eligible`
- `no_match`

### prize_awards

Administrative prize results.

Suggested fields:

- `id`
- `prize_id`
- `winning_number_id`
- `bond_id`
- `buyer_id`
- `collector_id`
- `status`
- `awarded_at`
- `delivered_at`
- `created_by`
- `notes`

### SAN-80: implemented prize storage (Phase 12)

Migration `20261225000000_prizes.sql` implements the three preceding tables; pgTAP
`041_prizes.test.sql` verifies storage, authorization, immutable history and real two-session
admission races. This is **storage only**: no client write path or new RPC is exposed.
SAN-81 must supply audited `SECURITY DEFINER` functions with an empty search path, check
`draw.load_winner`, `prize.resolve` or `prize.deliver` as appropriate, and audit in the same
transaction. This migration does not change the SAN-77 consolation generation gate.

#### Columns and limits

- All three tables have UUID `id`, `created_at`, required `created_by` (profile FK) and
  `updated_at`; updates refresh `updated_at`. All FKs restrict deletion and have a full,
  leading-column index (including indexes supplied by UNIQUE constraints).
- `prizes`: required `draw_id`, `name` (1..200 code points), optional `description` (1..1000),
  positive integer `position` unique per draw, and `status` defaulting to `pending_validation`.
  `excludes_from_consolation` is a required boolean defaulting to **true**.
- `winning_numbers`: required `draw_id`, `prize_id`, integer `number_value` (0 through the
  campaign's `max_number`, inclusive), nullable `matched_roster_entry_id`, required
  `result_status`, `loaded_by` and `loaded_at` (default now), optional `notes` (1..1000).
  There is intentionally no default result: the future loading RPC must decide explicitly.
- `prize_awards`: required `prize_id`, `winning_number_id`, `bond_id`, `buyer_id`, `collector_id`,
  `status` defaulting to `awarded`, `awarded_at` defaulting to now, optional `notes` (1..1000).
  Delivery adds `delivered_at` and `delivered_by`; both are required **iff** `delivered`.
  Delivered awards also require observations in `notes`, satisfying the documented date,
  user and observations requirement.
- Both prizes and awards have separate `annulled_at`, `annulled_by`, `annul_reason` fields.
  All three are required iff annulled; reasons are 1..1000 code points. All text is trimmed
  and nonblank when present; optional text uses SQL NULL, never an empty string.
  Limits use PostgreSQL `char_length`, matching the TS code-point contract, not UTF-16 length.

#### Lifecycle and historical decisions

- Prizes start only in `pending_validation`. Exact transitions:
  `pending_validation -> awarded | unawarded`, `awarded -> pending_delivery | annulled`,
  `pending_delivery -> delivered`. Delivered, unawarded and annulled prizes are immutable,
  including same-status updates. Identity/ancestry/creation metadata never change.
  Name, description, position and consolation exclusion can change only before resolution.
- **Uniqueness decision:** one loaded winning number per prize, with no uniqueness on
  `(draw_id, number_value)`. The docs do not prohibit one participating number winning
  different positions. No correction by overwriting/reloading a resolved result is available:
  future correction requirements need an explicit audited history model, not destructive edits.
- A winner can be inserted, or a pending review updated, only for a `roster_frozen` or
  `completed` draw with an actual frozen roster. A closed draw rejects winner writes.
  Matching is determined by the exact number in that draw's frozen roster, not a caller's
  guess: `no_match` iff the entry is NULL, and an existing match cannot be hidden as no-match.
  `eligible_winner` requires `eligible = true`; `not_eligible` requires `eligible = false`.
  The prize and winning number must refer to the same draw (and therefore campaign).
- **Review decision:** pending review is allowed only with a matched frozen entry, either
  eligible or ineligible. It may resolve only to the corresponding eligibility result; it
  cannot override frozen eligibility. Loaded number, matched entry, parents, loader/time and
  creation metadata are immutable even during review. Resolved results (including no-match)
  are fully immutable. The docs list result states but no separate winning-number state graph;
  this deliberately conservative graph preserves the snapshot.
- Awards start only in `awarded`; `awarded -> delivered | annulled` are the only transitions.
  Delivered and annulled awards are immutable. Award source identities, award timestamp and
  creation metadata never change. Only one non-annulled award per prize is permitted by a
  partial unique index; annulled history remains when a replacement award is recorded.
- An award must refer to that prize's **eligible resolved winner**. Bond is the physical
  `draw_roster_entries.bond_id`, including manual-pata member ownership; buyer and collector
  use the real frozen snapshot keys `buyer_snapshot.id` / `collector_snapshot.id`.
  Current buyer/collector values are deliberately not substituted: later sales/custody changes
  must not rewrite history. Missing snapshot identities cannot receive an award.
- Prize workflow status and award workflow status are separate storage machines. SAN-81 must
  resolve/annul/deliver them atomically, including creating an award and advancing its prize.
  Cross-table existence checks tying every intermediate prize status to an award are not
  imposed here, since either insertion order would otherwise require deferred write machinery.
  There is no unaudited API path that can leave such an intermediate state committed.
- No API role (`anon`, `authenticated`, `service_role`) has INSERT/UPDATE/DELETE/TRUNCATE,
  and no write RLS policies exist. Even owner DELETE/TRUNCATE is rejected (`23001`).
  Invalid checks/transitions raise `23514`, immutable identity changes `23001`, wrong lifecycle
  `55000`, missing FK references `23503`, and duplicate positions/results/active awards `23505`.
  SAN-81 must map its RPC errors explicitly and use 42501 for permission denial.

#### Consolation contract

The flag belongs to the **prize**, not the entire draw: administrators can configure a
non-excluding position without implicitly changing every other prize in that draw.
Default true is conservative; awarded prizes freeze this choice.
An authoritative previous win is a `prize_awards` row with status `awarded` or `delivered`,
joined to a non-annulled prize with `excludes_from_consolation = true`; annulled awards/prizes
do not exclude. Consumers join `prizes -> draws` to restrict campaign and previous draws,
and identify the winning bond through the frozen roster entry/award. For manual patas,
SAN-77's existing effective-parent mapping must propagate a physical member win to the
commercial parent and its participating members, rather than assuming award bond is the parent.
No derived flag is written on bonds, no winner is inferred from prize status alone, and merely
loading an eligible winning number does not exclude until an actual award exists.
Which draws count as “previous” at equal dates remains a future generation/RPC policy;
consumers must use a documented deterministic draw ordering, never unspecified row order.

#### Locks, authorization and remaining scope

Winner admission reads the campaign id without locking, then locks **campaign FOR SHARE ->
draw FOR SHARE**, stabilizing both `max_number` and the draw lifecycle. Frozen rosters/entries
are already immutable. A new campaign guard also rejects lowering `max_number` below any
historical winning value (including no-match), so the invariant holds in both directions.
That read-only trigger helper is SECURITY DEFINER with an empty search path: legacy campaign
writers must be checked against protected winner rows without acquiring SELECT privileges on
them. It has no API EXECUTE grant and makes no writes of its own.
Future write RPCs must prelock **campaign -> draw -> prize -> winner -> award**, with ids sorted
at each level when touching multiple rows. On UPDATE, row triggers run after the target row
lock; privileged writers must prelock parents, never invert that order. There are no new
financial writes, settlement/payment/installment locks or ledger advisory locks.
The real dblink tests cover committed maximum reduction versus admission in both orders,
and draw closure versus admission in both orders.

Only authenticated gets SELECT. Select-only RLS permits `draw.view` OR `draw.load_winner` OR
`prize.resolve` OR `prize.deliver`; its SECURITY DEFINER read helper has an empty search path
and an explicit authenticated EXECUTE grant. Internal trigger functions have no API EXECUTE.
In the actual seed, admin has every permission; operator and treasurer have `draw.load_winner`,
while only admin has prize resolution/delivery. Read-only, collector and roleless users see
no prize rows. These are capability checks, not hard-coded role checks.

TS `src/lib/domain/prizes.ts` mirrors the statuses, English labels, transition graphs and text/
numeric lower limits; the upper number bound is campaign-specific, not a global constant.
There are no routes or services in SAN-80. SAN-81 owns permission checks, audited writes,
coordinated prize/award transitions, correction policy and subsequent consolation enablement.

Validation after a clean local reset: `supabase test db` passed **40 files / 2780 assertions**
(041 plan: **299**); after local admin/role-fixture seeding, `pnpm test:integration` passed
**25 files / 202 tests**; `pnpm check` reported **0 errors / 0 warnings**; `pnpm lint` passed;
`pnpm test` passed **134 files / 1629 tests** (the four new domain tests included).
The initial full DB run caught two older owner-TRUNCATE tests whose explicit table lists no
longer covered the new FK dependents; 008 and 037 now include those dependents, preserving the
same `23001` trigger assertion rather than weakening it to an FK error.
It also caught the campaign guard's need for definer read access, fixed as described above.
Integration setup initially refused an unset local environment, then lacked seeded users;
the successful run explicitly used `APP_ENV=local`, the running local CLI credentials and
`pnpm seed:admin`, without weakening the integration safety guard.

### audit_log

General audit.

Suggested fields:

- `id`
- `actor_user_id`
- `action`
- `entity_type`
- `entity_id`
- `old_value`
- `new_value`
- `reason`
- `created_at`
- `request_id`

Rules:

- Append-only: rows are never updated or deleted.
- `actor_user_id` is nullable for system actions and references `profiles` with `on delete restrict`, so a profile that appears in the audit log cannot be deleted.
- `created_at` is always set by the database (`now()`); `id` and `created_at` cannot be supplied by authenticated clients, and an authenticated insert must use the caller's own active profile as `actor_user_id`.

### import_sessions

Bond loads by barcode scan or file (CSV / Excel). Implemented in `20261124000000_import_sessions.sql` (SAN-44); decisions in `docs/imports.md`, states in `docs/state-machines.md`.

Fields:

- `id`, `campaign_id` (FK `campaigns`, `on delete restrict`; unique `(id, campaign_id)` is the target of `import_session_items`' composite FK)
- `source_type`: `barcode_scan`, `csv_file`, `excel_file` (`legacy_system_export` is post-MVP)
- `status`: `draft` (default), `validated`, `confirmed`, `rolled_back`, `cancelled`, `failed`
- `file_name`: original file name; required for `csv_file` / `excel_file`, null for `barcode_scan` (not blank, trimmed, at most 255 characters)
- `notes` (optional, not blank, at most 2000 characters)
- `created_by` (profile, required), `created_at`, `updated_at` (set by the database)
- `validated_at`, `validated_by` (set together with `validated_at`, cleared when the session goes back to `draft`); `confirmed_at`, `confirmed_by` (kept when the session is rolled back); `cancelled_at`, `cancelled_by`, `cancel_reason` (optional); `failed_at`, `failed_by` (optional: only for failures caused by a person; null for system failures. No SQL function writes `failed` today, the status is reserved for trusted server code), `failure_reason` (required when failed); `rolled_back_at`, `rolled_back_by`, `rollback_reason` (functional rollback of a confirmed import; required exactly when `status = 'rolled_back'`). The `*_at` columns are set by the database on the transition; callers set the `*_by` and reason columns. CHECKs keep them consistent with `status`.

Rules (constraints and the `import_sessions_guard_write` trigger, for every role):

- Created only in `draft`, only while the campaign is `draft` or `active` (`55000`).
- `id`, `campaign_id`, `source_type`, `file_name`, `created_by`, `created_at` never change (`23001`).
- Transitions (`23514` otherwise): `draft -> validated`, `validated -> draft`, `validated -> confirmed`, `confirmed -> rolled_back`, `draft|validated -> cancelled`, `draft|validated -> failed`.
- `-> validated` needs at least one live (not removed) item and none `pending` or `error`; `-> validated` and `-> confirmed` need the campaign `draft` or `active` (`55000`).
- `-> confirmed` needs every live item linked to the bond it created (`created_bond_id`) and that bond must be the right one: a `simple` item maps one-to-one to a simple bond whose `barcode` is the item barcode; all rows of a `grupo_pata` map to one printed pata with one row per unit and the `grupo_pata` as its barcode. Every bond must still be `available` and have its complete set of base and associated numbers (one per unit), with each row's `base_number` (and its `barcode` for a pata row) present on the base number (`55000` otherwise). A validated session that already has bonds (inside the confirming transaction) cannot go back to draft, be cancelled or fail (`55000`).
- `rolled_back`, `cancelled` and `failed` are final (`55000`). A confirmed session only moves to `rolled_back` (with `rolled_back_by` and `rollback_reason`), once, when none of its bonds is still live (all annulled). Its bonds are the distinct `created_bond_id` of its items.
- Never deleted: no API role has `DELETE`/`TRUNCATE`, and a trigger blocks the owner (`23001`).

### import_session_items

Staged rows (file) or scans of an import session (SAN-44).

Fields:

- `id`, `import_session_id` (FK, `on delete restrict`: sessions are never deleted, so no cascade)
- `row_number` (integer >= 1, unique per session): file row or scan order
- `raw_value` (required, at most 2000 characters), `parsed_value` (jsonb object, optional)
- `barcode`, `item_type` (`simple`, `pata`), `group_key` (the `grupo_pata`; required for `pata`, null for `simple`), `base_number` (>= 0)
- `status`: `pending` (default), `valid`, `warning`, `error`, `removed`; `error_code` (`snake_case`) and `error_message`: required message for `error` / `warning`, none for `pending` / `valid` / `removed`; `valid` / `warning` need `item_type` and `base_number`
- `created_bond_id`: the bond created on confirmation (a pata: the same bond for all its rows). Composite FK `(created_bond_id, campaign_id)` to `bonds (id, campaign_id)`: always a bond of the same campaign. The index on it is not unique (the rows of a pata share one bond); `import_session_items_guard_write` rejects linking a bond already linked from another session (`23505`). Set once (`23001` afterwards), only while the session is `validated`, only on a `valid`/`warning`, not removed item
- `campaign_id`: the session's campaign (set by the guard, immutable); composite FK `(import_session_id, campaign_id)` to `import_sessions`
- `removed_at` (set by the database), `removed_by`, `remove_reason` (optional): soft removal of an erroneous row. CHECK: `status = 'removed'` exactly when `removed_at` is set; a removed row has no `error_code`/`error_message`
- `created_at`, `updated_at` (set by the database)

Rules (constraints and the `import_session_items_guard_write` trigger):

- Items are added and changed only while the session is `draft` or `validated` (`55000`); the trigger locks the session row, so item writes serialize with its transitions. Adding or editing an item of a `validated` session moves the session back to `draft` (linking `created_bond_id` does not).
- `id`, `import_session_id`, `row_number`, `created_at` never change (`23001`). Removed items and items linked to a bond are immutable (`55000`).
- Never deleted (soft removal instead); a trigger blocks `DELETE`/`TRUNCATE`.

Access (both tables): `authenticated` can only `SELECT`, with `bond.import` **or** `bond.scan` (RLS). Writes go through audited SQL functions (SAN-45 staging and validation, SAN-47 confirmation and rollback). `service_role` has `SELECT`, `INSERT` and `UPDATE`; `anon` nothing.

SAN-45 write functions:

- `import_session_create(campaign_id, source_type, file_name, notes, request_id)`: creates a
  draft session. File sources require `bond.import`; `barcode_scan` requires `bond.scan`.
- `import_session_add_items(session_id, rows jsonb, request_id)`: stages up to 1,000 parsed file
  rows, revalidates them, and returns the preview summary. Payload shape errors are `22023`;
  business errors remain on their rows.
- `import_session_add_scan(session_id, barcode, group_key, base_number, raw_value, request_id)`:
  resolves the code using the campaign's barcode mode and stages one row. A scan with `group_key`
  is a pata row; otherwise it is simple.
- `import_session_remove_item(item_id, reason, request_id)`: audited soft removal, then
  revalidation.
- `import_session_validate(session_id, request_id)`: revalidates and moves `draft -> validated`
  only when every live row is valid and every pata group has at least two rows.
- `import_session_cancel(session_id, reason, request_id)`: audited cancellation of a draft or
  validated session.
- `import_session_summary(session_id)`: preview counts: simple bonds, patas, base and
  participating numbers, errors, warnings and duplicates.

File rows reach `import_session_add_items` already interpreted by the app
(`src/lib/domain/imports.ts`, `interpretImportRow`): `parsed_value` holds the four raw file fields
(`tipo_bono`, `grupo_pata`, `numero_base`, `barcode`; trimmed, blank = null), and `item_type`,
`group_key`, `base_number` and `barcode` are derived from them with the campaign's barcode rules.
A row the parser cannot interpret is staged with a `parse_*` `error_code` (kept by revalidation)
and no base number. Scans store `barcode`, `base_number`, `group_key` and `barcode_mode` in
`parsed_value`. See `docs/imports.md` ("App layer (SAN-45)").

### legacy_migration_staging

Staging area for data exported from the old system.

Suggested fields:

- `id`
- `source_file_id`
- `record_type`
- `raw_data`
- `normalized_data`
- `status`
- `error_message`

## Suggested indexes

- `bond_numbers(campaign_id, number_value)` unique where `released_at IS NULL` (numbers of annulled bonds are released).
- `bonds(campaign_id, barcode)` and `bonds(campaign_id, internal_code)` unique except for bonds annulled from `available` (codes of an annulled sale stay held).
- `bonds(campaign_id, commercial_status)`.
- `bonds(campaign_id, current_collector_id)`.
- `buyers(document_number)` when it exists.
- `buyers(tax_id)` when it exists.
- `payments(campaign_id, status)`.
- `payments(settlement_id)`.
- `installments(payment_plan_id, installment_number)` unique.
- `collector_ledger_entries(collector_id, campaign_id, occurred_at)`.
- `draw_roster_entries(draw_roster_id, number_value)`.
- `import_sessions(campaign_id, status)`.
- `import_session_items(import_session_id, status)`; also `(import_session_id, group_key)`, `(import_session_id, barcode)` and `(created_bond_id)` where not null (not unique).
- `bond_numbers(campaign_id, barcode)` unique where `barcode IS NOT NULL AND released_at IS NULL`.
- `bond_groups(pata_bond_id)`.
- `bond_groups(member_bond_id)`.
- `bond_groups(member_bond_id)` where `ungrouped_at IS NULL` (active memberships only).

## Critical integrity rules

- Do not duplicate participating numbers per campaign.
- Do not sell an annulled or lost bond.
- Do not directly reassign a sold bond.
- Do not directly edit closed settlements.
- Do not directly edit confirmed payments.
- Do not recalculate frozen rosters.
- Do not calculate balances from editable manual fields.
- Do not confirm imports with blocking errors.
- Do not apply commission adjustments without reason and audit.

## Maximum text lengths (SAN-97)

Free-text columns written by the audited functions have a `char_length(col) <= N` CHECK with the
same N as the Zod schema that validates the field, so a caller that skips the app cannot save
longer text. Migration `20261213000000_text_length_checks.sql` lists every column with its source
constant; pgTAP `026_text_length_checks` covers each limit (over-length fails with 23514, the
boundary value succeeds). New text columns written by an RPC must get a CHECK and a Zod `.max()`
with the same number.

- `audit_log.reason` (1000) is shared by every audited function, so it takes the largest per-function
  limit. The tighter ones (500 for rule changes and imports) stay in Zod and in the per-column CHECKs.
- `bonds.internal_code`, `bonds.barcode` and `bond_numbers.barcode` take 200: manual entry is limited
  to 100 by Zod, but an import carries codes of up to 200 characters.

## Received money (SAN-203)

Received movements, their allocations and ingestion events follow [the received money design](received-money-design.md). An installment allocation identifies its payment plan as well as its sale, so composite foreign keys enforce the existing installment → plan → sale relationship. Payer account links and write RPCs are introduced in later stages. Source references are trimmed and limited to 1000 characters; receiving accounts to 200. Operation numbers are uppercase ASCII letters and digits. Ingestion payload hashes use lowercase hexadecimal SHA-256. Verification levels cannot decrease and reversal details cannot be erased.

A movement with a positive remainder, no applied installment or proposed allocation, and at least one active return or not-applicable disposition is `partially_applied` and remains in the inbox. When dispositions fill the movement without applied installments or proposed allocations, the status is `returned` if any active disposition is a return; otherwise it is `not_applicable`.

### Movement ingestion (SAN-205)

Manual transfers with a normalized operation number and no receiving account use `BOMBEROS`, the single institutional account pending Q11. A source without an operation number is never automatically merged by amount or date. Amount or Buenos Aires calendar-day disagreement flags the existing movement for review, preserving its original facts and any existing review reason. Unsupported currency fails the event; unsupported direction is ignored (currency takes precedence when both are unsupported). Failed and ignored events also replay idempotently. The JSON result contains `movement_id` (null when no movement), `event_id`, `created`, `replay` and `needs_review`. Manual payloads record the submitted fields and the resolved account; their actor is the current profile corresponding to the authenticated user.

### Movement allocations and identification (SAN-206)

`movement_allocate` reserves open installments; `movement_allocation_release` releases a suggested or proposed allocation; `movement_dispose` records a return or a not-applicable disposition; `movement_review_clear` clears an ingestion conflict. Each records an audit entry with the request id. Open balance deducts non-annulled, non-adjusted payments and proposed allocations without payments. Movement rows are locked first, then installments in UUID order.

On a newly ingested movement, `movement_identify_deterministic` matches digit runs in the concept to unreleased bond numbers in active campaigns. Leading zeros are ignored. Exactly one sale with open installments must match; installments are ordered by due date, installment number and UUID, and their positive open balances must have a prefix summing exactly to the gross amount. This includes a single oldest installment or the whole open balance. No match or more than one matching sale leaves the movement untouched. Existing collector values are retained, and proposals do not confirm payments. Ingest replays and corroborations do not rerun the rule; operation-number matching against claims awaits S1-9. The movement creation audit includes the resulting allocations.

### Manual movement confirmation

`movement_confirm(movement_id, request_id)` confirms proposed installment allocations, creating one confirmed payment per sale and auditing each payment and the movement with the same request ID. A replay for the same movement and request returns the original result. Installment balances include other movements' reservations. A pending sale additionally requires `sale.create` and uses the existing sale review. Confirmation creates no ledger entry; commission is recorded at settlement. Multiple allocation rows may refer to the same payment. Each confirmation batch creates its own payment per sale (SAN-221, design 5.8), so a later batch can apply the movement's remainder to another installment of a sale it already paid.

Transfer eligibility starts on the Buenos Aires payment date; cash eligibility starts on the later of that date and the Buenos Aires registration date. Draw generation and dashboard projections pass `coalesce(counts_from_date, payment_date)` to the cutoff predicate. Null legacy eligibility dates retain the historical payment-date behavior; the cutoff day is inclusive in Buenos Aires. Existing settlement payment creation does not check campaign status for an already active sale, so confirmation follows that behavior; pending sale review independently requires an active campaign. A bank payment before the sale date is retained because the movement date is immutable and the design leaves that case open.

Confirmed movement payments can be attached to an open settlement for the same campaign and collector. Cash custody belongs to the movement: all of its confirmed, still unsettled payments must be attached in the same request (payments of an earlier tranche already in another settlement do not block), and detaching any one detaches all its payments in that settlement. Transfers can be attached or detached independently. The attachable-payment list uses the lowest base bond number when a bond has more than one base number. Attaching moves cash still held by the collector to Bomberos (`movement.cash_received`); cash already with Bomberos keeps its custody and collector. Detaching returns custody to the collector only when an attach took it and no live payment of the movement remains in any settlement (`movement.cash_returned`). A movement whose recorded collector differs from the settlement's is rejected. Lock order: settlement, movements, payments. A confirmed movement payment attached to an open settlement cannot be corrected (`payment_apply_correction`, 55000) until it is detached: its commission is not in the ledger yet.

### Collector cash and eligibility overrides (SAN-209)

`portal_payment_submit` and the optional initial collection in `portal_sale_submit` share `portal_payment_submit_internal`. Cash creates a `collector_cash` movement through `movement_ingest`, with collector custody, declared verification, a Buenos Aires date-only payment instant and server registration time. It creates one proposed installment allocation per application. `manual` is the conservative identification method: the collector chose the installments, and no deterministic rule verified that choice. The collector note is trimmed, at most 500 Unicode code points, and stored in `received_movements.collector_note`. The existing immutable `registered_at` guard and `paid_at <= registered_at` check remain authoritative. API callers cannot supply registration time; owner-created historical fixtures are not an API write path.

The `payment.collector_submit` audit identifies the movement and retains the effective `payment_date`. A request replay returns the same movement ID. Transfers directly delegate to S1-9 `movement_claim_submit`, using the declared amount and the start of the Buenos Aires day, without inventing an operation number. They return a claim ID. The portal retains transfer notes in the submission audit and returns only the own note through its narrow reader; the S1-9 claim signature stays unchanged. Pending-sale initial transfers use the same path. Without an explicit request ID, the internal claim call generates one; replay guarantees require callers to retain their request ID.

Portal submissions of one sale (cash and transfer) are serialized by a per-sale transaction advisory lock taken before any row lock, so two concurrent reservations cannot oversubscribe an installment; direct `movement_claim_submit` callers outside the portal are a S1-9 follow-up (SAN-221). Cash submissions lock campaign (SHARE), bond (KEY SHARE, so `settlement_close`'s snapshot update never waits on them), sale, their new movement and installments in order; installment locks use UUID order. They deduct non-annulled/non-adjusted payments, unpaid proposed allocations and open/conflicting claims. Matched claims reserve through their allocations and are not counted again. `portal_installment_pending` is the shared own-scope reader: portal installment summaries include drafts, pending settlement payments, proposed allocations and open claims. The collection form's reserved read excludes pending settlement payments, and the displayed SQL balance already deducts all reservations. Both portal collection entry points use that balance directly.

Confirmation retains S1-11's `movement_confirm`: pending sales require `sale.create`, cash counts from the later of declaration and registration, and transfers count from their payment date. Cash can be confirmed while still held by the collector. The portal derives Enviado, En rendición, Confirmado and Rechazado from movement/payment state; confirmed cash attached to an open settlement displays En rendición. The submitted-payments dashboard includes cash proposed against active or pending sales (SAN-179). FF156 counts unresolved cash movements as well as legacy submitted drafts, scoped to the settlement's collector and campaign. Unresolved means identified, unidentified (a declaration whose only proposal was released still blocks until confirmed or disposed) or partially applied with proposals; a partially applied movement without proposals is a later tranche (S1-7) and does not block. The dashboard queue uses the same rule.

Rejecting a whole unconfirmed cash declaration uses `movement_dispose(..., 'not_applicable', ...)` with `movement.reject`: it atomically releases installment proposals and records the disposition, preserving the allocations as history. Confirmed cash requires the corrections path. Rejection replays use the disposition audit. Rejecting a pending sale that contains cash needs only `sale.create`: the cash is discarded through `movement_dispose_internal`, which skips the `movement.reject` check and keeps the same audit (Santi, #236). Cash and claim movements are locked before the sale's payments and the sale-review locks, matching confirmation. The collector's submission list and the custody report count only live (proposed or applied) allocations; a fully released declaration stays listed as annulled with its gross amount. A cash eligibility override on a payment whose settlement is closed needs `movement.override_eligibility_date_closed` (admin only); the settlement is share-locked before the payment. Open initial-transfer claims expire with a rejected sale; matched or conflicting claims are withdrawn and their proposals released, so the bank movement returns to unidentified for re-identification (it is never disposed). Their movements are locked before the claims and before the sale-review locks. Legacy drafts retain their previous attach/reject path until S1-17.

`payment_override_eligibility_date` requires `movement.override_eligibility_date` (already granted only to admin and treasurer). It accepts only a confirmed collector-cash payment, a nonblank reason up to 1000 Unicode code points, and a date between declaration and registration. It locks the payment, affected draws and their rosters for share, rejects any affected frozen roster with 55000, sets the existing guard exception only for the update, restores it, and audits both dates and the override flag. A cutoff is affected when it is at or after the earlier date and before the later date; the later endpoint already includes the payment on either date. Request replay returns the original result.

The override returns `stale_draw_ids`, emits a SQL warning for generated rosters and retains the IDs in its audit, so clients can request regeneration. It does not mutate a roster. The stale-roster warning itself is S1-14 (below). `payment_eligibility_date_changes(campaign)` requires `movement.view` and returns the payment, bond numbers, collector, previous/new dates, reason, actor name and timestamp through a narrow definer read, without exposing general profile or audit access. TypeScript reads deterministic pages of 100 with an exact count.

`portal_my_cash_in_custody()` requires `movement.view_own` and returns only own cash; `movement_cash_in_custody(campaign, collector)` requires `movement.view` and can read every collector. They cover cash in collector custody regardless of source, exclude returned, reverted and not-applicable movements, and contain no buyer or payer data. Each row includes amount, declared day, registration instant, Buenos Aires days held, Enviado/Confirmado status and base bond numbers. Multiple bond numbers remain on one movement row so totals do not double count. Overdue means more than 30 Buenos Aires days after registration; `movement_cash_overdue_days()` is the private constant pending S1-16 settings. Custody/report screens remain S1-12/S1-13; these contracts add no admin screen.

### Corrections and reversals of movement payments (SAN-211)

`payment_apply_correction` stays the one audited path for every correction (`20270158000000_movement_corrections.sql`, from the 20270153 definition). For a payment with `received_movement_id`:

- **Locks:** settlement, then movement (the S1-7 attach order), then payment and installments. The movement is locked before the installments, as in `movement_confirm`, because its allocation changes recompute its status.
- **Ledger:** an unsettled confirmed payment (`settlement_id` null) never generated commission, so no compensation is written and `generated_compensatory_movements` is empty. Settled payments compensate as before. A payment attached to an open settlement is still refused (55000, S1-7): it is detached first.
- **Annul:** the applied allocation is released with the reason; the movement goes back to `unidentified` (or `partially_applied`) in the inbox and the money is identified again (5.11).
- **Reassociation:** allowed for transfer payments and for any movement payment, cash included; the replacement keeps the original method. Settled cash is refused (22023): it also carries the retained commission (`commission_settled`), which re-pointing would leave uncompensated, so it is annulled and registered again. It copies `received_movement_id`, `paid_at`, `confirmed_at/by`, `rendered_at` and `counts_from_date` (with its override flag). The old allocation is released and one `applied` allocation per destination installment points at the replacement (method `manual`); the movement stays `confirmed`. The destination must have room after live payments **and** unpaid proposed allocations (`movement_installment_open`). Since SAN-221 (5.8) the destination may be a sale the movement already paid.
- **Method correction:** refused for movement payments (22023). The method is a movement fact (`received_movements` guard), and a cash/transfer mix-up means the movement itself is wrong: annul or revert it and register the right one. Legacy payments keep the SAN-71/SAN-110 behaviour. Decision taken at implementation (design 3.6 item 4 was a proposal).
- The audit keeps the nine minimum correction fields; its `new_value` adds `released_allocations`, and the payment snapshot already names the movement.

`movement_revert(movement, reason, request_id)` (`movement.revert`: admin and treasurer) implements 5.7: it locks the settlements of the live payments, the movement, every live payment and the union of their installments (so no annulment holds the collector advisory lock while another still waits for installments), refuses a payment attached to an open settlement (55000), refuses up front (42501) a caller without `payment.annul` when the movement has live payments, annuls every live payment through `payment_apply_correction`, releases the remaining suggested/proposed allocations and any applied return or not-applicable disposition, records `reversed_at/by` and `reversal_reason`, and the derived status becomes `reverted`. Any status may be reverted (returned, not applicable, or without payments; Santi, #237). Replays by request id return the stored result; a reverted movement cannot be reverted again. The impact list judges a replacement payment by the times of the root of its `replaces_payment_id` chain, so a payment that replaced one counted by a roster is still listed. A reassociation destination counts the payment's own movement proposals as reserved (stricter than `payment_installments_guard_insert`), so those proposals can still be confirmed later. The result and the `movement.revert` audit carry the annulled payment ids, the impact list and `stale_draw_ids` (generated rosters, also raised as the SAN-182 SQL warning).

**Impact list** (4.3, 5.11): `payment_correction_impact(payment, new_sale default null)` (`payment.annul`) and `movement_revert_impact(movement)` (`movement.revert`) preview it through the internal `payment_draw_impact`. Source rows: every generated or frozen roster that lists as eligible a physical bond covered by the payment's sale (the bond or the members of its pata, as `draw_generate_roster` maps them) and that counted the payment: confirmed, on or before the cutoff, already present when the roster was generated, and applied to an installment the draw rule needs (1..N for monthly and consolation draws, any for final and full-payment draws). For a reassociation, destination rows list every entry, eligible or not, of the destination sale's bonds. Each row has the bond's live awards in that draw and an `action`: `regenerate` (generated roster), `review_prize` (frozen roster with a live award: administración decides with `prize.annul` or keeps it with a reason), `delivered` (no automatic action) or `none`. No roster entry or award is ever changed automatically (Q3).

### Administración readers for received movements (SAN-213)

`20270159000000_movement_inbox_readers.sql` adds four `SECURITY DEFINER` readers shaped for the screens, so pages never join protected tables from the client:

- `movement_inbox(campaign, filter, limit, offset)` and `movement_inbox_counts(campaign)` (`movement.view`): pending movements (`unidentified`, `identified`, `partially_applied`, not reverted) of the campaign **plus the ones with no campaign yet**, because unidentified money is not tied to a campaign until it is identified. Oldest first by `paid_at`. Each row has the remainder (gross minus proposed and applied allocations, dispositions included), the Buenos Aires days waiting, the bond numbers of its live allocations, whether a weak window match is proposed and whether there is a suggestion. Filters: `pending`, one status, or `review` (`needs_review`).
- `movement_detail(movement)` (`movement.view`): facts, remainder, every allocation with its installment, bond numbers and collector, the claims that matched it, and the payer account only with `payer.view`; buyer names only with `buyer.view`. The page checks that the movement belongs to the route's campaign or has none.
- `movement_sale_lookup(campaign, bond_number)` (`movement.identify`): the active or pending sale that covers a bond number (a pata member maps to its pata, as the roster does), with its pending installments and what is still open on each (`movement_installment_open`: live payments and unpaid proposals deducted).

Review and release reasons are stored in English by the matcher (20270154, 20270155). The service maps them to Spanish before any page sees them (`reviewReasonText`, `releaseReasonText` in `src/lib/domain/movements.ts`). The weak-match reason and the payer-driven release reasons reveal a payer link: without `payer.view` they read the generic «Hay que revisarlo antes de confirmarlo.» / «Liberada automáticamente para revisarla.» (Santi, review of #239). Allocating a movement that has no campaign yet: `movement_allocate` does not compare it with the route's campaign (the 20270147 trigger only compares once the movement has one), so the `?/allocate` action checks that the sale belongs to the route's campaign before calling the RPC.

### Collector portal: transfer notices and «A rendir» (SAN-214)

`20270160000000_portal_transfer_claims.sql`:

- `portal_transfer_claim_submit(sale, amount, applications, operation_number, paid_at, request_id)` (`payment.create_own` and `movement.claim_own`, active collector): the portal's «Cobrar» with «Transferencia». It notifies the transfer with what the receipt shows, the operation number (preferred) or the instant of the transfer; without a number the instant is required. Same reservation rules as `portal_payment_submit_internal`: the per-sale advisory lock `portal_sale_reserve:<sale>` before any row lock, own active sale, active campaign, pending installments of the active plan, each amount within `movement_installment_open − portal_installment_claimed`, items adding up to the amount, the instant not in the future nor before the sale day. A replay by request id answers with the claim already created, before those checks (that claim already reserves the balance). It then calls `movement_claim_submit`, which stores the claim, audits it and runs the matcher. The older path (`portal_payment_submit` with `transfer`, amount and day only) stays for the pending-sale initial payment.
- `portal_my_transfer_claims(campaign)` (`movement.view_own`): the collector's own notices of one campaign, newest first, with operation number, amount, instant, bond and installment numbers. `conflict` reads `in_review`; a matched notice whose allocation was applied to a live payment reads `confirmed`. Nothing about the movement, the payer or another claimant.

The «A rendir» page reads `portal_my_cash_in_custody()` filtered by campaign (every row: the page shows the total) and `portal_my_transfer_claims`. The open settlement reads `settlement_attachable_payments` and includes the chosen ones with one `settlement_attach_confirmed_payments` call («Incluir todo lo pendiente», preselected, decision Q14); an included confirmed payment leaves an open settlement with `settlement_detach_confirmed_payment` and a reason.

### Draw integration of received money (SAN-215, S1-14)

`20270163000000_draw_movement_integration.sql`:

- **One eligibility rule.** `draw_roster_evaluate(draw)` holds the evaluation that `draw_generate_roster` used inline (20270152), unchanged: participants, coverage with `draw_payment_before_cutoff(status, coalesce(counts_from_date, payment_date), cutoff)`, and the ineligibility reason. `draw_generate_roster` is redefined to read it; its locks, checks, writes and audit are the same. The function is internal (no API execute).
- **Stale roster (SAN-182).** `draw_roster_staleness(draw)` (same audience as the draw screen, `draw_can_read()`) compares the draw's **generated** roster with the rule now, number by number. A number that appears or disappears, changes eligibility or reason, or changes buyer marks its bond as changed. It returns `{roster_id, generated_at, changed_bonds, now_eligible, no_longer_eligible}`, counts only, or null when there is no generated roster (none yet, or frozen: a frozen roster is never recalculated). It covers everything that changes eligibility (sales, payments confirmed or annulled, corrections, uncollectible marks and reversals, annulled bonds, eligibility overrides), and regenerating turns it off. It does not block freezing. The draw screen shows the warning and repeats it in the freeze confirmation.
- **Late reported cash (SAN-178).** `draw_late_reported_rows(draw)` (internal) returns collector cash declared on or before the draw's cutoff day but counting after it: confirmed cash payments not enabled (`coalesce(counts_from_date, payment_date)` after the cutoff day), and `collector_cash` movements not reversed, still `unidentified`, `identified` or `partially_applied`, with a proposed installment allocation on a sale of the campaign, whose Buenos Aires `paid_at` day is on or before the cutoff day and `registered_at` day after it (one row per movement and sale, `sale_pending` when that sale is pending). `draw_late_reported_payments(draw)` (`draw_can_read()`) returns `{payments, unconfirmed, detail, amount, items}`: counts for every draw reader; `amount` and up to 50 `items` (payment, movement, days, amount, collector, bond base numbers, `confirmed`, `sale_pending`) only with `report.view_financial` or `movement.view` (`detail` says which). `draw_freeze_roster(draw, request_id, reason)` requires a reason from the Buenos Aires `draw_date` on, or while `draw_late_reported_rows` is not empty; the audit row keeps it with `on_or_after_draw_day` and `late_reported`.
- **Collector who reported a movement and inbox filters (SAN-254, `20270183000000`).** `received_movements.reported_by_collector_id` (nullable, FK to `collectors`) records the collector who told administración about the money: collectors usually hear of a transfer first. It is informational only: identification never reads it, and `collector_id` keeps its meaning (set at identification from the sale, or for cash from the start), so a wrong report never assigns money. `movement_set_reported_collector(movement, collector, request_id)` (`movement.create` or `movement.identify`) sets or clears it on a live incoming movement (not reverted, `55000` otherwise; unknown collector or movement `P0002`), returns false when nothing changed and audits `movement.set_reported_collector`. «Cargar transferencia» offers it as «Cobrador que avisó», and the movement page shows and changes it. `movement_inbox` and `movement_inbox_counts` take optional filters, applied to the list and its counts through `movement_inbox_matches` (internal): **collector** (the reported one, the one it was identified for, or one whose `matched`/`conflict` claim points at it), **bond number** (a live proposal or application to a sale of that bond, or a matched claim for one) and **search** (part of the operation number compared on letters and digits only, part of the concept, or the exact amount, which the app reads from the same text in Argentine format). `movement_detail` returns `reported_collector_id` and `reported_collector_name`; the inbox rows return `reported_collector_name`. The inbox keeps the tab and the filters in the query string (`estado`, `cobrador`, `bono`, `q`).
- **Inbox and dashboard alerts.** `movement_draw_alerts(campaign)` (`movement.view` or `report.view_operational`) uses the inbox scope (the campaign's pending movements plus the ones with no campaign). `before_cutoff` lists, per draw of the campaign that is `scheduled` or `roster_generated` and has no frozen roster, the pending movements whose eligibility day is on or before the cutoff day. The eligibility day is the Buenos Aires day of `paid_at`, and for collector cash `greatest(declared day, registration day)`, the day they would count from once confirmed (Decision 6). `pending_sale` (SAN-179) counts the pending movements with a proposed allocation on a **pending** sale of the campaign: they cannot be confirmed until the sale is, so they do not count for draws meanwhile. It returns counts, amounts and the oldest registration, and no payer data. The inbox shows both alerts; the campaign home lists them in «Para resolver» with a link to the inbox or to «Ventas por confirmar». A failure there only leaves the alerts out.
- **Eligibility override UI (SAN-178).** The movement detail of confirmed collector cash shows the day it counts from, the declared day and the registration day. With `movement.override_eligibility_date` it offers the override between those two days (in a closed settlement only with `movement.override_eligibility_date_closed`). «Cambios de fecha de elegibilidad» (`/campaigns/[id]/movimientos/fechas-de-elegibilidad`, `movement.view`) lists `payment_eligibility_date_changes`.

### Legacy payments in the register (SAN-218, S1-17)

`20270164000000_legacy_payment_backfill.sql`, design 8.7 and `docs/legacy-payments-cutover.md`:

- `movement_settings.legacy_payments_enabled` (default `true`), `legacy_cutover_at`, `legacy_cutover_by`: the feature flag of the legacy settlement path. `settlement_add_payment` share-locks the row and refuses with `55000` (`legacy payments are disabled: register the money as a received movement`) when it is off. Nothing else in the function changed.
- `movement_backfill_payment(payment, actor)` (internal) gives one confirmed payment of an open campaign a `legacy` movement (`source_ref = 'legacy:<payment id>'`, `date_only` at the start of the payment's Buenos Aires day, `unverified`, custody `bomberos`) with one `applied` allocation per `payment_installments` row, then sets `payments.received_movement_id` and `paid_at`. Lock order: settlement (share), payment (update). A payment whose applications do not add up to its amount aborts with `23514`. `movement_backfill_legacy_internal(actor)` runs it for every eligible payment, oldest first. The migration runs it once and audits one `movement.legacy_backfill` row. `movement_backfill_legacy(request_id)` (`movement.settings`) runs it again and audits each run.
- `movement_legacy_reconcile()` (`movement.settings`), per campaign that is not closed or annulled: confirmed payments and amount, applied amount (allocations to those payments), confirmed payments without a movement, `mismatched` (applied allocations not equal to the payment), payments pending in a settlement, collector drafts, and `ok` when all of those are zero and the amounts match.
- `movement_legacy_cutover(enabled, reason, request_id)` (`movement.settings`): `false` requires every campaign `ok` (checked under the settings row lock) and records who and when; `true` (rollback) is always allowed. Audited as `movement.legacy_cutover` with the reason; a retried request id is answered from its audit row.

### Hardening of the received-money core (SAN-221)

From the reviews of #226 to #233; none closes a bug reachable today.

- **`20270166000000_movement_guards_hardening.sql`:**
  - `ingestion_events` keeps `source`, `source_ref`, `received_at` and `payload_hash` immutable; `payer_purge` can still scrub the payload.
  - `movement_allocations`:
    - an allocation is born `suggested` or `proposed`; it is born `applied` only for the payment of the same movement and sale that is a correction's replacement (only an audited correction creates one) or that the legacy backfill names (`app.legacy_backfill`, SAN-218);
    - a `released` row is frozen;
    - nothing new is reserved or applied on a reverted movement;
    - `payment_id` only on `installment` allocations.
  - `payments`:
    - `received_movement_id`, `paid_at` and `confirmed_at/by` are born in `movement_confirm` (or copied by a correction) and go from null to a value only in the legacy backfill;
    - no insert is born with `counts_from_date_overridden`.
- **`20270167000000_movement_intake_hardening.sql`:**
  - `movement_ingest` refuses an operation number that normalizes to nothing or has more than 60 characters.
  - A failed check of an automated source (`bank_statement`, `email`, `mercadopago`) keeps the event as `failed` with its error (design 7.4). Manual entry and collector cash still raise, so the person sees the error.
  - The event never stores the third-party payer keys (`payer`, `payer_cuil`, `payer_cuit`, `payer_tax_id`), whatever its outcome: they are removed at insert. Before, a failed or ignored event kept them, out of reach of `payer_purge` because it has no movement. The hash is still computed from the original payload.
  - The same `(source, source_ref)` with another payload hash is refused (`source reference reused with different content`) instead of being answered as a replay. Superseded for a `failed` event by SAN-228 (below): a failed event is reprocessed.
  - `movement_create_manual` normalizes the receiving account: trimmed, single spaces, upper case.
  - The concept rule reads bond numbers through `movement_concept_bond_numbers(concept)`:
    - a number counts only after `bono(s)`, `nro(s)`, `n°`, `num`, `número(s)` or `#`, and a list joined by «,», «y» or «e» after the word counts too («bonos 12 y 15»); «-» and «/» do not join (dates and ranges);
    - a concept that is the number alone also counts;
    - a year, an amount or «cuota 2» proposes nothing.
  - `movement_dispose` refuses a disposition larger than the remainder with its own message.
- **`20270173000000_ingestion_reprocess_failed.sql` (SAN-228):** a `failed` event is not terminal.
  - `movement_ingest` receiving a `(source, source_ref)` whose event is `failed` reprocesses it, with the same or other content. If it passes, it creates (or corroborates) the movement like any ingest and the event becomes `processed` and linked; if it fails again it stays `failed` with the new error. `processed` and `ignored` events are unchanged: an identical resend is a replay, other content is refused.
  - Every reprocess writes an `ingestion.reprocess` audit row with the request id, the previous `payload_hash`, status, error and `processed_at`; the same request id is a replay. Neither the event nor the audit rows ever hold the payer keys.
  - The event row is locked `FOR UPDATE` before any movement (settlement, movements, payments, installments, advisory, ledger), so two simultaneous resends create one movement.
  - `ingestion_events.intake` keeps the normalized arguments of the call (amount, currency, dates, operation number, account, concept, verification level, ...), never payer data. The inbox shows the amount and the operation number from it.
  - There is no manual reprocess: every failure cause of `movement_ingest` depends on the call arguments, so reprocessing the stored intake would fail again. The source resends the corrected event, or a person loads the transfer by hand.
  - `ingestion_events_failed(limit)` lists the failed events (source, reception time, error, amount and operation number from the intake; no payer data) for the movements inbox, section «Ingresos automáticos que fallaron», for `ingestion.view` + `movement.identify` (admin). An event has no campaign (`movement_ingest` receives none), so every campaign inbox lists them all.
  - The `ingestion_events` guard keeps `source`, `source_ref` and `received_at` immutable always, and `payload_hash` and `intake` immutable unless the old status is `failed`.
- **`20270175000000_ingestion_dismiss_failed.sql` (SAN-229):** the admin can dismiss a `failed` event that will never be fixed.
  - New `ingestion_events.status` value `dismissed` (check constraint extended), terminal. A status was chosen over `dismissed_*` columns: every reader already filters by status, so a dismissed event can never be mistaken for a failed one, and the guard makes it final with one rule. The reason and the actor live in the audit row.
  - `ingestion_event_dismiss(event, reason, request_id)` (SAN-231: `request_id` is `text`, 1 to 1000 chars trimmed, 22023 `invalid request id`; the uuid overload was dropped) (`ingestion.view` + `movement.identify`; definer, `search_path = ''`, granted to `authenticated`): only a `failed` event (55000), unknown event P0002, reason non-blank and at most 500 characters (22023), event row `FOR UPDATE`. Writes `ingestion.dismiss` audit with `request_id`, the reason in the `audit_log.reason` column (SAN-231; no longer in `new_value`), and the previous status and error; never the payload or the intake. The same request id is a replay.
  - Guard: `dismissed` is reachable only from `failed` and never left (55000); `source`, `source_ref` and `received_at` stay immutable.
  - `movement_ingest`: a resend of a `dismissed` event (same `source` + `source_ref`, any content) is a replay with no movement (`dismissed: true`); it is never reprocessed, so it cannot duplicate money the admin loaded by hand.
  - `movement_ingest`: a reprocess retried with the same request id compares the `payload_hash` stored in the `ingestion.reprocess` audit `new_value`. Same hash is a replay; a different hash is refused with 22023 «request id reused with different content» (an idempotency key never covers two payloads; the source resends with a new request id).
  - `ingestion_events_failed(limit)` also returns `total_count` (all failed events, before the limit), so the inbox says «Se muestran N de M ingresos que fallaron.».
- **`20270168000000_bond_installment_lock_order.sql`:** one lock order for bonds and installments.
  - `movement_confirm` locks bond, then sale, then installments.
  - `settlement_close` and `payment_apply_correction` used to lock installments first and update the bond snapshot last, so a confirmation and a close or correction on the same installment could deadlock (40P01). Both now lock the affected bonds (`for no key update`, ordered by id) before any installment, and so does `movement_revert`, which locks its payments' installments before calling the correction.
  - `112b` covers it: while a confirmation holds the bond, the close and the correction wait on it without having locked the installment.
  - It also covers the S1-7 races. Attach and annul on the same payment: the annulment waits and then asks to detach. Attach and a second confirmation batch of the same movement: attaching a transfer locks only its payment, so both complete.
- **`20270169000000_movement_batches_and_campaign_clear.sql`:**
  - Design 5.8, decided by Juan and confirmed by Santi on #50: one payment per confirmation batch. The index `payments_movement_sale_live_key` and the checks in `movement_confirm` and in the reassociation of `payment_apply_correction` go away, so the remainder of a movement can be applied later to another installment of a sale it already paid. What limits it is the installment's open balance.
  - `movement_campaign_clear(movement, reason, request_id)` (`movement.identify`, audited as `movement.campaign_clear`) gives a movement back to the inbox of every campaign (`campaign_id` back to null).
    - Used when a released allocation left the campaign fixed: a wrong claim or a manual allocation.
    - Only while the movement has no live allocation, no live payment, is not reverted and has no matched or conflicting claim. Who may clear it (`movement.identify`, operator included) and the claims rule were decided by Juan on #252: a claim is resolved or withdrawn first, so it never points at a sale of the old campaign.
    - `received_movements_guard` allows that change only under its flag, which names the movement.
    - The movement detail offers «Quitar de esta campaña».
  - Reports reviewed (the review of #233 asked): none reads a `confirmed` payment with `settlement_id` as already settled. The portal uses `rendered_at`, the settlement print lists pending and confirmed while the settlement is open, and `report_settlements_by_collector` groups by settlement status.

### Lock order of bond and sale (SAN-226)

`20270172000000_sale_bond_lock_order.sql` (follow-up of the review of #247).

- `movement_confirm` locks bond, then sale, then installments.
- Before this change, `sale_apply_correction` (behind `sale_correct_buyer` and `sale_correct_collector`) locked sale, installments and only then the bond, and `sale_mark_uncollectible` / `sale_revert_uncollectible` locked sale and then bond. Each could deadlock (40P01) with a confirmation on the same sale.
- All three now lock the sale's bond first. A sale's bond never changes, so reading `bond_id` without a lock is safe.
- `117b` covers the four entry points: while a confirmation holds the bond, each waits on it without having locked the sale, and completes once the bond is free.

### Campaign home: unprocessed collector cash listed once

`20270174000000_draw_alerts_collector_cash.sql` (Santi's Playwright run on #50: the home measured 2.76 screens at 375 px).

- Each `before_cutoff` entry of `movement_draw_alerts` also returns `cash_movements` and `cash_amount`: the part that is a collector cash declaration still unprocessed, with the same rule as `dashboard_submitted_payments` (the campaign's `collector_cash` movements that are `unidentified`, `identified`, or `partially_applied` with a proposed installment allocation).
- The campaign home leaves that part out of the cutoff item, because «cobro enviado sin procesar» already lists it. That item now says that, if the money is not processed before the roster of the nearest such draw is frozen, it does not count in that draw. Decided by Juan on #50. The inbox keeps showing every movement.
- The cutoff item is a single one, for the draw with the nearest cutoff. It counts the other draws instead of repeating one item per open draw.
- pgTAP `119`.

### Members of a manual pata count through the pata (SAN-180)

`20270176000000_bond_reports_count_patas_once.sql`.

- A member of an active manual pata keeps its own stored status (`available`), because the bonds trigger does not let it move while grouped. Counting it made the inventory show it as available, with its value, and the pata again with the value of all its members.
- `report_bonds_by_status` and `report_bonds_by_collector` leave out the active members of a manual pata. The campaign home totals read `report_bonds_by_status`. Once ungrouped, each bond counts on its own again.
- The bonds list leaves the members out when it is filtered by commercial status, financial status or collector. Each member shows «En pata · <status of the pata>» with a link to the pata, and «Quién lo tiene» is the pata's holder. The member's record shows the same and offers no delivery, sale or payment: those happen on the pata.
- Other places that count bonds were reviewed and need no change:
  - the collector monthly summary, the buyer bond counts and the at-risk bonds count by collector, buyer or sale, which a grouped member never has;
  - the groupable-bonds search and the import rollback already exclude active members.
