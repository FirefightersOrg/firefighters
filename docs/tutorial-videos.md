# Videos tutoriales (SAN-240)

Videos cortos y sin voz (el texto va en pantalla) que muestran cómo usar la app, empezando por el
rol administrador y desde una base vacía. Se guardan en `static/tutorial/` y se versionan.

## Grabar

```bash
pnpm tutorial:record
```

**Borra la base local.** Toma un slot como los demás comandos de base (`scripts/with-db-lock.sh`),
hace `supabase db reset` de ese stack, crea un usuario por rol y graba los guiones en orden. Se niega
a correr si no es `APP_ENV=local` con Supabase en `localhost` / `127.0.0.1`. Para fijar un slot:
`DB_SLOT=2 pnpm tutorial:record`.

Requisitos: Docker, la CLI de Supabase, Chromium de Playwright (`pnpm exec playwright install
chromium`) y **ffmpeg** (`brew install ffmpeg`), que convierte el WebM que graba Playwright a MP4
(H.264, `yuv420p`, `faststart`, sin audio) para que se vea en Safari de iOS.

La grabación completa tarda varios minutos y la máquina no puede suspenderse en el medio (en macOS:
`caffeinate -dims pnpm tutorial:record`).

Después de grabar, revisar los videos y commitear los `.mp4` y `.jpg`. El WebM queda en
`test-results/tutorial-raw/` (ignorado por git).

**Nunca se graba con datos reales.** Los videos quedan en `static/`, que se sirve sin iniciar sesión, así que solo pueden mostrar datos inventados.

**Tiempos de los pasos.** En `/ayuda` cada paso salta a su momento del video (`times` en `src/lib/domain/help-tasks.ts`, en segundos). Al regrabar un video hay que mirar en qué segundo aparece cada texto y actualizarlos.

## Archivos

| Archivo                           | Qué es                                                                         |
| --------------------------------- | ------------------------------------------------------------------------------ |
| `tests/tutorial/data.ts`          | Usuarios, nombres, montos y números. Todo inventado.                           |
| `tests/tutorial/NN-*.tutorial.ts` | Un guion por video; corren en orden de nombre.                                 |
| `tests/tutorial/recorder.ts`      | Ritmo, textos en pantalla, sesión sin grabar y MP4.                            |
| `tests/tutorial/overlay.ts`       | Cursor y clics visibles y la barra de texto.                                   |
| `playwright.tutorial.config.ts`   | es-AR, hora de Buenos Aires, 1280×720 (cobrador: 390×844). No es la suite E2E. |
| `scripts/tutorial-record.sh`      | Controles, reset, usuarios y grabación.                                        |

El recorrido es el seed común: cada guion continúa con los datos que dejó el anterior. Las fechas son
relativas al día en que se graba, así que dos grabaciones de días distintos difieren solo en eso.

## Agregar un video

Crear `tests/tutorial/02-….tutorial.ts` que llame a `record(browser, { slug, title, role }, …)`. Usar
`t.caption`, `t.click`, `t.type` y `t.set` para que se pueda seguir. Los textos, en español neutro.
Para regrabar uno solo hay que grabar todo: cada video depende de los anteriores.

## Peso

Los videos no se cargan con la app: nada los enlaza fuera de quien los reproduce, y el service worker
excluye `/tutorial/` del precache (`src/lib/pwa/cache-policy.ts`). Objetivo: 20 a 45 s y menos de
2 MB por video.

## Videos

Cada uno es `static/tutorial/<slug>.mp4` con su portada `<slug>.jpg` (el último cuadro). El número
está solo en el nombre del guion y define el orden.

| Slug                     | Duración | Tamaño |
| ------------------------ | -------- | ------ |
| `crear-campana`          | ~35 s    | 0,9 MB |
| `activar-campana`        | ~21 s    | 0,3 MB |
| `cargar-bonos`           | ~29 s    | 0,6 MB |
| `cobradores`             | ~36 s    | 0,7 MB |
| `entregar-bonos`         | ~28 s    | 0,5 MB |
| `venta`                  | ~35 s    | 0,7 MB |
| `pagos`                  | ~29 s    | 0,6 MB |
| `rendicion`              | ~25 s    | 0,6 MB |
| `transferencia`          | ~35 s    | 1,0 MB |
| `sorteo`                 | ~30 s    | 0,6 MB |
| `padron`                 | ~27 s    | 0,7 MB |
| `ganadores`              | ~34 s    | 1,2 MB |
| `cobrador-mis-bonos`     | ~20 s    | 0,1 MB |
| `cobrador-vender`        | ~30 s    | 0,4 MB |
| `cobrador-cobrar`        | ~25 s    | 0,3 MB |
| `cobrador-transferencia` | ~24 s    | 0,3 MB |
| `cobrador-rendir`        | ~21 s    | 0,2 MB |

Los videos `cobrador-*` son el portal del cobrador en un teléfono (390×844, vertical), con el usuario
cobrador vinculado a su ficha. `tests/tutorial/portal.ts` tiene los pasos comunes. El portal no tiene
una acción para rendir (la rendición la abre y la cierra la oficina): `cobrador-rendir` muestra qué
hay que entregar.
