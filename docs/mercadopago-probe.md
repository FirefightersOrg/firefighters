# Mercado Pago probe (2026-12-21)

Method: personal Mercado Pago account, production access token, 3 real payments, read-only (`scripts/mp-probe.ts` and the `settlement_report`). Nothing was written to any database. All values below are described, not quoted; no real ids, emails or tax ids are recorded. Related: SAN-197, `docs/movement-sources.md`.

## What arrives, per case

|                                                            | A. Bank → CVU (third party)                                                                                                                      | B. Mercado Pago → Mercado Pago (third party)                                      | D. Store card payment / automatic investment                                                         |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `operation_type` / `payment_type_id` / `payment_method_id` | `account_fund` / `bank_transfer` / `cvu`                                                                                                         | `money_transfer` / `account_money` / `account_money`                              | `regular_payment` / `credit_card` (INSTORE); `investment` with status `authorized` (pending capture) |
| `point_of_interaction`                                     | `PSP_TRANSFER`, sub type `INTER_PSP`                                                                                                             | `PSP_TRANSFER`, sub type `INTRA_PSP`                                              | `INSTORE`; n/a                                                                                       |
| Top-level `payer.*`                                        | The **receiving account itself** (id, email, CUIT equal to `collector_id`)                                                                       | The **sender** (id, email, identification type CUIT + number); no first/last name | n/a                                                                                                  |
| `bank_info.payer` / `bank_info.collector`                  | All null or empty; origin bank/wallet ids null                                                                                                   | Not present                                                                       | n/a                                                                                                  |
| Concept (`description`)                                    | "Bank Transfer", although the sender chose the interbank concept "Varios"                                                                        | "Varios" (Mercado Pago's default)                                                 | Store text; investment is not a payment received                                                     |
| Ids                                                        | `bank_transfer_id` (12-digit integer) and `transaction_data.e2e_id` (19-digit numeric string)                                                    | `e2e_id` is a uuid; no `bank_transfer_id`                                         | n/a                                                                                                  |
| Fee (`fee_details`)                                        | None                                                                                                                                             | None                                                                              | `mercadopago_fee` on the card payment                                                                |
| Latency in `payments/search`                               | Seconds                                                                                                                                          | Seconds                                                                           | n/a                                                                                                  |
| `settlement_report`                                        | Row exists (`SETTLEMENT`, cvu/bank_transfer) but payer name, payer id type/number, description and bank name are all **empty**, despite the docs | Same-day payments are not in the report yet (lag)                                 | Same-day: not in the report yet                                                                      |

## Conclusion

- Mercado Pago confirms the money (amount, date, status) and gives a reliable operation number: `provider_confirmed`.
- It does **not** identify the payer of a bank → CVU transfer: the payer block is the receiving account (a trap) or empty, and the interbank concept is not passed.
- A Mercado Pago → Mercado Pago transfer gives the sender's CUIT, no name.
- Not covered: webhook delivery (untested), and the settlement report for same-day operations (to be re-checked 2026-12-22).

## Consequences for the design

- `normalize` accepts only `account_fund`, `money_transfer` and `regular_payment` with status `approved`; an `investment` (even `authorized`) is never a movement.
- The payer is mapped only from top-level `payer` for `INTRA_PSP`/`money_transfer` (CUIT/CUIL, digits only, no name), dropped if its id equals `collector_id`, and never for `account_fund`/`INTER_PSP`. `bank_info.payer` is read only if it ever carries values.
- Generic descriptions ("Bank Transfer", "Varios", "Transferencia") are not stored as the concept.
- Operation number: `e2e_id` first (most likely to match bank statements and emails), then `bank_transfer_id`; both are kept in `verification_result`.
- Identification of who paid still comes from the collector's claim, the bank notification email and the statement. For `INTRA_PSP` the sender's CUIT feeds a `payer_accounts` suggestion.
