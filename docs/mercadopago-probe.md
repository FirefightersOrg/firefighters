# Mercado Pago probe (2026-12-21)

Method: personal Mercado Pago account, production access token, 3 real payments, read-only (`scripts/mp-probe.ts` and the `settlement_report`, re-checked on 2026-12-22 with a report covering 2026-12-21, which includes both third-party payments). Nothing was written to any database. All values below are described, not quoted; no real ids, emails or tax ids are recorded. Related: SAN-197, `docs/movement-sources.md`.

## What arrives, per case

|                                                            | A. Bank → CVU (third party)                                                                                                                                                    | B. Mercado Pago → Mercado Pago (third party)                                                                                                                                                               | D. Store card payment / automatic investment                                                         |
| ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `operation_type` / `payment_type_id` / `payment_method_id` | `account_fund` / `bank_transfer` / `cvu`                                                                                                                                       | `money_transfer` / `account_money` / `account_money`                                                                                                                                                       | `regular_payment` / `credit_card` (INSTORE); `investment` with status `authorized` (pending capture) |
| `point_of_interaction`                                     | `PSP_TRANSFER`, sub type `INTER_PSP`                                                                                                                                           | `PSP_TRANSFER`, sub type `INTRA_PSP`                                                                                                                                                                       | `INSTORE`; n/a                                                                                       |
| Top-level `payer.*`                                        | The **receiving account itself** (id, email, CUIT equal to `collector_id`)                                                                                                     | The **sender** (id, email, identification type CUIT + number); no first/last name                                                                                                                          | n/a                                                                                                  |
| `bank_info.payer` / `bank_info.collector`                  | All null or empty; origin bank/wallet ids null                                                                                                                                 | Not present                                                                                                                                                                                                | n/a                                                                                                  |
| Concept (`description`)                                    | "Bank Transfer", although the sender chose the interbank concept "Varios"                                                                                                      | "Varios" (Mercado Pago's default)                                                                                                                                                                          | Store text; investment is not a payment received                                                     |
| Ids                                                        | `bank_transfer_id` (12-digit integer) and `transaction_data.e2e_id` (19-digit numeric string)                                                                                  | `e2e_id` is a uuid; no `bank_transfer_id`                                                                                                                                                                  | n/a                                                                                                  |
| Fee (`fee_details`)                                        | None                                                                                                                                                                           | None                                                                                                                                                                                                       | `mercadopago_fee` on the card payment                                                                |
| Latency in `payments/search`                               | Seconds                                                                                                                                                                        | Seconds                                                                                                                                                                                                    | n/a                                                                                                  |
| `settlement_report` (re-checked 2026-12-22)                | `SETTLEMENT` row, `cvu` / `bank_transfer`, fee 0, taxes 0. `PAYER_NAME`, `PAYER_ID_TYPE`, `PAYER_ID_NUMBER`, `DESCRIPTION` and `POI_BANK_NAME` all **empty**, despite the docs | `SETTLEMENT` row, `available_money` / `available_money`, fee 0. `PAYER_NAME` (sender's full name), `PAYER_ID_TYPE` CUIT and `PAYER_ID_NUMBER` (not the receiving account) **present**; `DESCRIPTION` empty | Not re-checked                                                                                       |

## Case D: search results are not only money received

- `/v1/payments/search` with the account's token returned a `regular_payment` / `credit_card` / `INSTORE` payment whose `collector_id` is **not** the account: it was a purchase the account owner made in a store. It is absent from the account's `settlement_report`. The `collector_id === accountUserId` check is therefore required, not optional.
- The `settlement_report` also contains small `SETTLEMENT` rows without a payment method (investment yields, cents). They are not payments from buyers, and they never come through `payments/search` as `account_fund` or `money_transfer`.

## Conclusion

- Mercado Pago confirms the money (amount, date, status) and gives a reliable operation number: `provider_confirmed`.
- It does **not** identify the payer of a bank → CVU transfer: the payer block is the receiving account (a trap) or empty, and the interbank concept is not passed. Confirmed for both the API and the settlement report: Mercado Pago gives no payer identification for bank transfers.
- A Mercado Pago → Mercado Pago transfer gives the sender's CUIT through the API (no name); the settlement report adds the sender's **name**.
- The settlement report lags: same-day operations appear the next day.
- Not covered here: webhook delivery (see [Webhook (SAN-232)](#webhook-san-232)).

## Consequences for the design

- `accountUserId` is required: a payment collected by another user is `direction: 'out'`, and without the setting `normalize` refuses the payment.
- `normalize` accepts only `account_fund`, `money_transfer` and `regular_payment` with status `approved`; an `investment` (even `authorized`) is never a movement.
- The payer is mapped only from top-level `payer` for `INTRA_PSP`/`money_transfer` (CUIT/CUIL, digits only, no name), dropped if its id equals `collector_id`, and never for `account_fund`/`INTER_PSP`. `bank_info.payer` is read only if it ever carries values.
- Generic descriptions ("Bank Transfer", "Varios", "Transferencia") are not stored as the concept.
- Operation number: `e2e_id` first (most likely to match bank statements and emails), then `bank_transfer_id`; both are kept in `verification_result`.
- Identification of who paid still comes from the collector's claim, the bank notification email and the statement. For `INTRA_PSP` the sender's CUIT feeds a `payer_accounts` suggestion.
- Option, **not implemented**: a daily reconciliation job over the settlement report could enrich `INTRA_PSP` movements with the sender's name (next day).

## Webhook (SAN-232)

Objetivo: saber si Mercado Pago envía un webhook cuando llega una transferencia (banco → CVU, Mercado Pago → Mercado Pago, QR), con qué topic, cuánto tarda, si la firma valida y si los reintentos repiten `data.id`.

### Ruta y modos

`POST /api/webhooks/mercadopago` (`src/routes/api/webhooks/mercadopago/+server.ts`). Es pública (sin sesión): la única autenticación es la firma `x-signature`.

| `MP_WEBHOOK_MODE`       | Qué hace                                                                                                                         | Variables                                                                                                       |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------- |
| `observe` (por defecto) | Verifica la firma y escribe una línea de log. No toca la base de datos ni llama a la API de Mercado Pago.                        | `MP_WEBHOOK_SECRET`                                                                                             |
| `ingest`                | Verifica la firma, consulta el pago por id con el token del servidor y lo registra como movimiento recibido (`movement_ingest`). | además `MP_ACCESS_TOKEN`, `MP_ACCOUNT_USER_ID`, `SUPABASE_SERVICE_ROLE_KEY` y, opcional, `MP_RECEIVING_ACCOUNT` |

El modo por defecto es `observe` porque la prueba corre en el entorno de demostración, con una cuenta personal y con testers: no debe escribir datos ni requiere el access token en el servidor.

| Respuesta | Cuándo                                                                                   |
| --------- | ---------------------------------------------------------------------------------------- |
| 200       | Notificación válida: observada, registrada, duplicada, omitida o de otro topic.          |
| 401       | Firma ausente, inválida o vencida (más de 300 segundos).                                 |
| 413       | Cuerpo de más de 64 KB.                                                                  |
| 500       | Solo en `ingest`: error transitorio (API o base de datos). Mercado Pago reintenta.       |
| 503       | Falta configuración (`MP_WEBHOOK_SECRET` o, en `ingest`, el token o el id de la cuenta). |

### Configuración en Mercado Pago

1. En [Tus integraciones](https://www.mercadopago.com.ar/developers/panel/app), abrir la aplicación y entrar en **Webhooks** → **Configurar notificaciones**.
2. En **Modo productivo**, cargar la URL `https://<host>/api/webhooks/mercadopago`.
3. Seleccionar el evento **Pagos** y guardar.
4. Copiar la **clave secreta** y cargarla como `MP_WEBHOOK_SECRET` en el entorno donde corre la app. Volver a desplegar para que tome la variable. No guardar la clave en el repositorio ni en comentarios.

El host debe ser accesible sin autenticación: con la protección de despliegues de Vercel activa, Mercado Pago no llega a la ruta.

### Cómo leer los resultados

```sh
vercel logs <url-del-despliegue> | grep mp_webhook
```

Cada notificación genera una línea JSON:

| Campo                                                    | Significado                                                                                                         |
| -------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `outcome`                                                | `observed`, `inserted`, `duplicate`, `skipped`, `ignored`, `bad_signature`, `not_configured`, `error`, `too_large`. |
| `reason`                                                 | Motivo, si corresponde (por ejemplo `signature_mismatch`).                                                          |
| `topic`, `action`, `dataId`                              | Qué se notificó.                                                                                                    |
| `requestId`                                              | `x-request-id` enviado por Mercado Pago.                                                                            |
| `signatureTs`, `receivedAt`                              | `ts` de la firma y hora de recepción.                                                                               |
| `lagSeconds`                                             | `receivedAt - ts`: demora de la entrega, **no** desde la transferencia.                                             |
| `dateCreated`, `userAgent`, `attempts`, `attemptHeaders` | Datos del envío, si vienen.                                                                                         |

Para medir la demora desde la transferencia, anotar la hora en que se hizo y compararla con `receivedAt`.

Para probar los reintentos hace falta una respuesta distinta de 200: quitar `MP_WEBHOOK_SECRET`, volver a desplegar y hacer un pago. La ruta responde 503 y registra `not_configured` con `dataId` y `requestId` (sin validar la firma). Restaurar la variable y comparar con los envíos siguientes. Si un reintento conserva el `ts` original y llega después de 300 segundos, aparece como `bad_signature` con `reason: stale_timestamp`.

Las notificaciones de QR no vienen firmadas, según la documentación de Mercado Pago: se esperan como `bad_signature`, y la línea igual muestra `topic` y `dataId`.

### Resultados

Prueba del 22/12/2026 con la cuenta personal de Santi, la demo de Vercel en modo `observe` y el evento **Pagos** configurado en modo productivo.

| Caso                                           | ¿Llegó?                          | Topic / action              | Demora                          | Firma  | Reintentos                             |
| ---------------------------------------------- | -------------------------------- | --------------------------- | ------------------------------- | ------ | -------------------------------------- |
| Banco → CVU (`account_fund`)                   | No (más de 10 minutos de espera) | —                           | —                               | —      | —                                      |
| Mercado Pago → Mercado Pago (`money_transfer`) | No (más de 6 minutos de espera)  | —                           | —                               | —      | —                                      |
| QR                                             | Sin probar (SAN-233)             |                             |                                 |        |                                        |
| Simulación desde el panel                      | Sí                               | `order` / `order.processed` | 0,9 s desde el `ts` de la firma | Válida | Header `x-retry: 0` en el primer envío |

- Los dos pagos aparecieron en `payments/search` en segundos, aprobados, **sin `application_id` ni `notification_url`**: no son transacciones de la aplicación.
- El panel lo dice: notifica «cada vez que ocurra un evento relacionado con las transacciones de esta aplicación». Una transferencia recibida en la cuenta no lo es, así que no genera aviso.
- La simulación confirma que la ruta es accesible, que la clave secreta del panel valida la firma y que la entrega tarda menos de un segundo. Para ver los reintentos hace falta un pago real de la aplicación (SAN-233).

### Decisión

- **Transferencias recibidas (banco → CVU y Mercado Pago → Mercado Pago):** el webhook no sirve. Se detectan con la consulta periódica a `payments/search` (`list()` de la fuente, ventanas de un día) y se concilian con el reporte de liquidaciones.
- **Cobros generados por la app** (QR o link por bono o cuota, SAN-233): ahí el webhook sí aplica. Se usa en modo `ingest` junto con la consulta periódica, que cubre los avisos perdidos.
- La ruta queda desplegada en modo `observe` hasta que exista un cobro generado por la app.
