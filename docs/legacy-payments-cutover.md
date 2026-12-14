# Legacy payments: cutover to the received-money register (SAN-218, S1-17)

Design: `docs/received-money-design.md` 8.7 (Decision Q6). Migration `20270164000000_legacy_payment_backfill.sql`.

## What the migration does at deploy

- Adds the feature flag `movement_settings.legacy_payments_enabled` (default `true`, the legacy path stays on) with
  `legacy_cutover_at` and `legacy_cutover_by`.
- Runs the backfill once: every **confirmed** payment without a movement, of a campaign that is not `closed` or
  `annulled`, gets a `legacy` movement (`source_ref = 'legacy:<payment id>'`, gross = amount, method = payment
  method, `paid_at` = start of the payment's Buenos Aires day, `date_only`, `unverified`, custody `bomberos`) with one
  `applied` allocation per `payment_installments` row. The payment gets `received_movement_id` and `paid_at`.
  Amount, status, dates, installments, settlements, draws, commissions and the ledger do not change. One audit row
  `movement.legacy_backfill` with the count.
- Not converted: `pending_in_settlement` (closes the legacy way, then the next backfill run gives it a movement),
  `draft` collector submissions (they block the cutover until they are included or rejected; 8.7 point 3, second
  option), `annulled` and `adjusted` payments, and every payment of a closed or annulled campaign (pre-register,
  `received_movement_id` stays null).

## Checklist

Before deploying:

1. `pnpm db:slot scripts/verify-san-218-migration.sh` passes (legacy-shaped data, rolled back), then `pnpm db:reset`.
2. A backup export of every open campaign (`docs/backup-operations.md`).

After deploying (dual run, one settlement cycle):

3. Configuración → Movimientos → «Registro anterior de pagos». Every open campaign is listed with its confirmed
   payments and what is left.
4. During the cycle both paths work: «Registrar pago» inside a settlement (legacy) and the register (portal cash,
   Movimientos recibidos, «Incluir todo lo pendiente»). New money should go through the register.
5. Close the settlements of the cycle. Include or reject every collector submission («Enviados sin procesar»).
6. «Completar el registro» (repeatable) gives a movement to the payments the closes confirmed.
7. Every campaign shows «Cuadra»: no confirmed payment without a movement, every movement's applied allocations add
   up to its payment, no payment pending in a settlement, no collector draft, and the confirmed amount equals the
   applied amount.
8. «Cerrar el camino anterior», with a reason. The database checks the reconciliation again under a lock that
   serializes with `settlement_add_payment` and refuses if anything is left.

After the cutover, «Registrar pago» inside a settlement answers with the way to register the money instead.

## Rollback

- **Reopen the legacy path:** «Volver a habilitar el camino anterior», with a reason (`movement_legacy_cutover(true,
…)`). Always allowed, audited. «Registrar pago» works again. The movements already created stay: they are a
  faithful copy of the payments and nothing reads them as the only source of a payment.
- **Data:** the backfill writes only new rows (movements, allocations) and two null-to-value payment fields
  (`received_movement_id`, `paid_at`), which the guards make immutable once set. There is no automatic undo. A
  wrong legacy movement is corrected with the normal tools: `movement_revert` (through the audited corrections flow)
  or a payment correction, which re-points or releases its allocation.
- **Reconciliation fails after deploy:** nothing is blocked except the cutover. A `mismatched` payment is reviewed
  one by one (its movement's applied allocations do not add up to it); it is not corrected automatically.
