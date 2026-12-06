# Releases y deploy a producción

Producción es el proyecto Supabase **`tiybkoltyxqzjoxmkqtt`** (environment `production` de GitHub). Llega a producción
solo lo que pasa por un **release**: un tag `vX.Y.Z` con su GitHub Release, creado por
[release-please](https://github.com/googleapis/release-please) a partir de los commits de la rama `production`. El
release dispara el deploy (`.github/workflows/release.yml`): migraciones con `supabase db push` y Edge Functions.

La demo / staging (`ohdsavwpasfpapbyutrv`) **nunca** es destino de `release.yml`, y `deploy.yml` (develop y staging)
**nunca** toca producción: los dos workflows lo verifican antes de llamar al CLI. `deploy.yml` corre solo con cada
push a `develop` (si `DEPLOY_DEVELOP` vale `true`); staging es **solo a mano** (decisión del 30/11).

El check «Supabase Preview» de los PR es la integración GitHub de Supabase del proyecto de staging, que sigue la rama
`staging` (Cristian, 30/11): no despliega nada desde `production`.

## Cómo se versiona

SemVer calculado desde los commits que llegan a `production`, con [Conventional Commits](https://www.conventionalcommits.org/es/v1.0.0/):

| Commit | Sube | En el CHANGELOG |
|---|---|---|
| `feat: …` | minor (`0.1.0` → `0.2.0`) | «Funcionalidades» |
| `fix: …` · `perf: …` | patch (`0.2.0` → `0.2.1`) | «Correcciones» · «Rendimiento» |
| `feat!: …` o cuerpo con `BREAKING CHANGE: …` | mayor; **mientras sea `0.x`, minor** (`bump-minor-pre-major`) | arriba, «⚠ BREAKING CHANGES» |
| `revert: …` | patch | «Reversiones» |
| `docs`, `ci`, `chore`, `test`, `refactor`, `build`, `style` | nada | no aparecen |

- **Versión inicial: `0.1.0`** (el repo no tenía tags). La versión vigente queda en `version.txt` y el historial en
  `CHANGELOG.md`; los dos los escribe release-please en el Release PR, no a mano.
- **El título del PR es el commit.** Los PR a `develop` se mergean con squash: el título es lo único que llega. El
  workflow `pr-titulo.yml` (check «título · Conventional Commits») frena un título que no sea `tipo(alcance): asunto`.
  Tipos válidos: `feat fix perf revert docs refactor test build ci chore style`; alcance opcional; el asunto no
  termina en punto.
- Configuración: `release-please-config.json` (tipo `simple`, secciones en español, tags `vX.Y.Z` sin componente) y
  `.release-please-manifest.json` (vacío hasta el primer release; después lo mantiene release-please).

### Cómo se ve un commit en el CHANGELOG

Un PR mergeado con el título `feat: la cuenta muestra el saldo por pedido (0164)` aparece así en las notas del release:

```markdown
## [0.2.0](https://github.com/Colportores/backend-supabase/compare/v0.1.0...v0.2.0) (2026-12-10)

### Funcionalidades

* la cuenta muestra el saldo por pedido (0164) ([#250](…/pull/250)) ([1a2b3c4](…/commit/1a2b3c4))
```

Por eso el asunto se escribe para quien lee el release: qué cambia para el usuario o para la base, no cómo.

## Cortar un release, paso a paso

1. **develop → production.** PR de `develop` a `production`, con CI verde y la aprobación del ruleset. Se mergea
   **solo con merge commit** (decisión de Cristian del 30/11; el ruleset de `production` queda solo con `merge`): así
   release-please ve cada commit de develop y el CHANGELOG lista cada funcionalidad.
2. **CI corre sobre el push a `production`** y, al terminar en verde, `release.yml` corre release-please: abre (o
   actualiza) el **Release PR** `chore(production): release X.Y.Z` con el CHANGELOG y `version.txt`. Revisá ahí la
   versión y las notas; si algo no corresponde, se corrige el título del commit en un PR nuevo, no el CHANGELOG.
   El Release PR lo abre el `GITHUB_TOKEN` (bot `github-actions`), así que **no corre CI** sobre él: no traba nada,
   porque el ruleset de `production` no exige checks, y CI corre igual sobre el push del merge antes de crear el
   release. Sí pide **1 aprobación** (ruleset de `production`): la da Cristian, que no es el autor.
3. **Antes de mergear el Release PR, si el release trae migraciones:** mirá si alguna borra datos (§ «Migraciones
   que borran datos»). El respaldo no se hace a mano: lo hace el deploy solo, antes de aplicar (§ «Respaldo»).
4. **Mergeá el Release PR.** CI corre otra vez sobre ese commit; al terminar en verde, release-please crea el tag
   `vX.Y.Z` y el GitHub Release, y en el mismo run arranca el job **deploy**, que espera tu aprobación (environment
   `production`, revisor requerido).
5. **Aprobá el deploy** en Actions. El job, en orden:
   1. verifica que el commit del release sea exactamente el que CI acaba de probar;
   2. verifica que estén los tres secretos y que `SUPABASE_PROJECT_ID` sea `tiybkoltyxqzjoxmkqtt` (y no la demo);
      vincula el CLI al proyecto fijo del workflow y comprueba que quedó vinculado a ese;
   3. muestra el historial del destino y el plan (`supabase db push --dry-run`); frena si el destino tiene migraciones
      que el commit no tiene, si una pendiente quedó con timestamp anterior a la última aplicada (en producción no se
      usa `--include-all`) o si el dry-run no coincide con el historial (`scripts/deploy-plan-migraciones.py`);
   4. frena si hay migraciones que borran datos sin aprobar (`scripts/deploy-revisar-migraciones.py`; el reporte,
      con lo que frena y lo que solo se lista, queda en el resumen del run);
   5. si hay migraciones pendientes, hace el **respaldo cifrado a R2** (§ «Respaldo»); **si el respaldo falla, no se
      aplica ninguna migración**;
   6. con el respaldo hecho, `supabase db push --linked --yes --skip-vault` y comprueba que no quede nada
      pendiente. **Un release sin migraciones nuevas no toca la base ni vuelca nada**;
   7. publica las Edge Functions (`supabase functions deploy --use-api`, sin `--prune`) y avisa, por nombre, qué
      secretos de función faltan.
6. El job **etiquetar** suma al GitHub Release una sección «Despliegue en producción» con el **rango de migraciones
   aplicadas** (p. ej. `0207 → 0209 (20261124130000 … 20261126100000), 3 migraciones`, o `ninguna`), la **carpeta del
   respaldo previo** en el bucket, la fecha y el link a la corrida. Si el deploy falla o se cancela, igual anota
   «INCOMPLETO» con el rango del plan, la carpeta del respaldo y si las migraciones llegaron a quedar aplicadas: el
   redeploy a mano solo ve lo que falta.
7. **Backport**: nada que hacer si todo vino de develop. Un hotfix sí (§ «Hotfix»).

Si el deploy se frenó o falló, el release ya existe: arreglá lo que haga falta y redesplegá a mano (abajo).

### Disparo manual (redesplegar un tag)

Actions → **Release** → *Run workflow* sobre `production` (desde otra rama el job no corre: el environment solo acepta
`production`):

| Input | Para qué |
|---|---|
| `tag` | `vX.Y.Z` ya publicado. Tiene que estar en la historia de `production` y tener un CI verde de push. |
| `dry_run` (por defecto **sí**) | Simulacro: link, plan, revisión de destructivas, secretos y **respaldo** (sube a una carpeta que termina en `-simulacro`); no aplica ni publica. Correlo siempre primero. |
| `aprobar_destructivas` | Aprueba todas las migraciones que borran datos en este deploy (queda escrito en el resumen). El respaldo previo lo hace el mismo deploy. |
| `solo_funciones` | No toca la base: publica las funciones del tag. Sirve para volver las funciones a un tag anterior. |

### El primer deploy

La base de producción está vacía: el primer release aplica **todas** las migraciones (171 al 30/11), y 16 frenan
(`DROP COLUMN`, un `DROP TABLE` y `DELETE`; sobre una base vacía no se pierde nada, pero el freno no lo sabe). Entonces:

1. El deploy automático del primer release se va a frenar en «Migraciones que borran datos». Es lo esperado.
2. Disparo manual con `tag=v0.1.0`, `dry_run` = sí: revisá el plan (las 171, en orden) y el resumen. **El simulacro
   también corre el respaldo** (la base está vacía, el volcado es chico): es la prueba de que las variables, la clave
   y el bucket andan. Verificá la carpeta `produccion/v0.1.0/…-simulacro/` en el bucket y **probá abrir un archivo con
   la clave privada** (§ «Restaurar un respaldo») antes de seguir.
3. Disparo manual con `tag=v0.1.0`, `dry_run` = no, `aprobar_destructivas` = sí.
4. Después: cargar los secretos de las funciones y el Vault (abajo), la configuración de Auth (no viaja con
   `db push`: `site_url`, redirecciones, contraseña mínima 8, ver README) y, si corresponde, los mapas (`tiles.yml`).
   **Nunca** el seed ni `scripts/db-seed-demo.sh` ni `supabase/ops/`: producción arranca sin datos de prueba.

## Migraciones que borran datos

Decisión de Cristian (30/11): **frena solo lo que borra datos**.

| Frena (pide aprobación) | Solo se lista en el reporte |
|---|---|
| `DROP TABLE / SCHEMA / TYPE / DOMAIN / SEQUENCE / EXTENSION / MATERIALIZED VIEW / OWNED …` | `DROP FUNCTION / PROCEDURE / TRIGGER / POLICY / INDEX / VIEW` |
| `ALTER TABLE … DROP [COLUMN] [IF EXISTS] col` (COLUMN es opcional) | `ALTER … DROP CONSTRAINT / DEFAULT / NOT NULL / EXPRESSION / IDENTITY` |
| **cualquier DROP con `CASCADE`** (un `drop function … cascade` se lleva la columna generada que la usa) | `UPDATE … SET` sin `WHERE` y `ALTER … TYPE … USING` (pisan valores de todas las filas; decisión del 30/11 en la revisión de #322) |
| `DELETE FROM`, el `THEN DELETE` de un `MERGE`, `TRUNCATE` | |
| un DROP de algo que no reconoce (ante la duda) | |

Cómo busca `scripts/deploy-revisar-migraciones.py`: normaliza el SQL (comentarios `--` y `/* */` como espacios,
literales e identificadores entre comillas respetados, sin importar saltos de línea ni mayúsculas), así que
`DROP -- c⏎ TABLE t` o `alter table t drop "monto"` frenan, y `comment on … is 'drop table'` o `select 1 as "drop"` no.
Revisa además, como SQL, los bloques `do $$ … $$`, los cuerpos de funciones (una migración puede crear una función y
llamarla) y los literales que se ejecutan (`execute`, `cron.schedule`, `dblink_exec`). Un falso positivo cuesta una
línea; un falso negativo, datos.

Para aprobar una, en el PR que la trae (revisable, queda en la historia), una línea de comentario con el motivo:

```sql
-- deploy: destructiva aprobada: la columna se copió a la tabla nueva en esta misma migración
```

La marca aprueba solo ese archivo. Sin motivo no vale. Para un deploy puntual (como el primero), el input
`aprobar_destructivas` del disparo manual.

## Respaldo

`db push` es forward-only y no hay rollback automático: cada migración corre en su transacción y, si una falla, las
anteriores ya quedaron aplicadas. **Con el plan Free (el de hoy) Supabase no guarda respaldos diarios para bajar: el
único respaldo es el que hace este deploy.** Por eso el deploy lo hace solo, sin depender de que alguien se acuerde
(decisión de Cristian, 30/11: volcado automático a R2).

### Qué hace el deploy

- **Cuándo:** en el job deploy, después del plan y del freno de destructivas y **antes de `db push`**, solo si hay
  migraciones pendientes. Un release sin migraciones (o con `solo_funciones`) no vuelca nada. En un simulacro
  (`dry_run`) también corre y sube a una carpeta `-simulacro`: así se prueba la cadena entera sin aplicar nada.
- **Qué:** tres `supabase db dump --linked` contra `tiybkoltyxqzjoxmkqtt`: **roles**, **esquema** (los esquemas del
  proyecto: `public`, `ruteo`, `auditoria`, `sync`, `push`) y **datos** (`--data-only --use-copy`: las tablas del
  proyecto más las filas de `auth` —las personas con cuenta—, de `storage` y de `vault`). Al lado, la lista de
  migraciones que el destino tenía antes (`historial-migraciones.json`: el volcado no trae `supabase_migrations`) y un
  `manifiesto.txt` con release, commit que se despliega, **hasta qué migración llegaba la base** (`migraciones_hasta`),
  fecha, tamaños y huellas SHA-256.
- **Cifrado antes de salir del runner:** cada volcado pasa por una tubería `supabase db dump → age → archivo.age`. En
  claro no toca el disco, ni los logs, ni el resumen, ni los artefactos (el workflow no usa artefactos ni caché para
  esto: `scripts/check-deploy.sh` lo verifica). Se cifra con la clave **pública** de [age](https://age-encryption.org):
  el runner no puede abrir lo que sube, ni aunque se filtre todo lo que ve GitHub.
- **A dónde:** un **bucket privado de R2 solo para respaldos de producción**, en
  `produccion/<tag>/<AAAAMMDDTHHMMSSZ>[-simulacro]/`: `roles.sql.age`, `esquema.sql.age`, `datos.sql.age`,
  `historial-migraciones.json` y, **último**, `manifiesto.txt`. Una carpeta sin manifiesto es una subida cortada: no es
  un respaldo. Cada archivo se verifica contra el bucket (tamaño) al subirlo.
- **Si algo falla** (variables, bucket, volcado, cifrado, subida o verificación), el paso termina en rojo con un
  `::error::` y **el paso «Aplicar migraciones» no corre** (depende de `steps.respaldo.outputs.hecho == 'true'`). Se
  arregla y se redespliega a mano (§ «Disparo manual»). Ningún volcado queda subido a medias en GitHub.

### Qué carga Cristian (el repo no crea recursos ni carga valores)

1. **Un bucket de R2 solo para esto**, privado (sin dominio público ni `r2.dev`), distinto del de las fotos de tickets,
   con la palabra «respaldo» en el nombre (el script lo exige): por ejemplo `colportores-respaldos-produccion`.
2. **Un token de API de R2** con *Object Read & Write* **solo sobre ese bucket** (nada de «todos los buckets»).
3. **Un par de claves de age**, en una máquina de confianza (con `age-keygen` instalado):
   ```bash
   age-keygen -o respaldos-produccion.key      # imprime «Public key: age1…»
   ```
   La **pública** (`age1…`) va a GitHub. La **privada** (el archivo `.key`) **no sale de ahí**: guardala en el gestor
   de contraseñas y en una segunda copia fuera de línea. **Sin la privada, los respaldos no se abren** (nadie puede
   recuperarlos). Para rotar la clave: par nuevo, se cambia la pública en GitHub y los respaldos viejos se abren con
   la privada vieja (guardala).
4. **Cargarlos** en el environment `production` (Settings → Environments → production):

   | Nombre | Tipo | Qué es |
   |---|---|---|
   | `RESPALDO_R2_CUENTA` | secreto | Account ID de Cloudflare (32 caracteres hexadecimales) |
   | `RESPALDO_R2_CLAVE_DE_ACCESO` | secreto | Access Key ID del token de R2 |
   | `RESPALDO_R2_CLAVE_SECRETA` | secreto | Secret Access Key del token de R2 |
   | `RESPALDO_R2_BUCKET` | variable (o secreto) | nombre del bucket de respaldos |
   | `RESPALDO_CLAVE_PUBLICA` | variable (o secreto) | clave **pública** de age (`age1…`) |

**Validación al inicio.** Antes de llamar al CLI, el deploy (salvo `solo_funciones`) corre
`scripts/respaldo-produccion.sh validar`: frena si falta alguno de los cinco, si la cuenta no parece un Account ID, si
el bucket no tiene la forma o no dice «respaldo», o si `RESPALDO_CLAVE_PUBLICA` no es una clave pública que age
acepte. **Si pusieron la clave PRIVADA, lo dice y frena** (sin imprimir el valor). Los mensajes nombran las variables,
nunca sus valores. Con el bucket y el token mal cargados, el respaldo falla antes de volcar nada.

### Cuánto tiempo se guardan

**Un mes, rotativo** (decisión de Cristian, 30/11, «Guardar resp.»): se conservan los respaldos de los últimos 31
días y los más viejos se borran. No se guarda ningún respaldo mensual por más tiempo; si hiciera falta, se pide aparte.

La regla vive **en el bucket**, no en el workflow: el workflow nunca borra respaldos (así un error del deploy no puede
borrar el único respaldo que hay) y su token de R2 no necesita permiso de borrado. La carga una sola vez Cristian:

1. Cloudflare → R2 → el bucket de respaldos → **Settings** → **Object lifecycle rules** → **Add rule**.
2. Nombre `rotar-produccion`; prefijo `produccion/`; acción **Delete uploaded objects after this many days**: **31**.
3. Guardar. R2 aplica la regla solo (puede tardar hasta un día en borrar lo vencido).

**Mientras la regla no esté cargada no se borra nada**: ante la duda, el respaldo sobra, no falta.

**Ojo con un mes sin releases con migraciones.** Se respalda solo cuando un release trae migraciones. Si pasan más de 31
días sin ninguno, la regla borra también el último respaldo, y el siguiente se toma recién en el release que vuelva a
tener migraciones. Es lo que implica «un mes rotativo»: si se quiere conservar siempre el último, hay que cambiar la
regla (un paso del workflow que borre solo después de subir uno nuevo) y eso se decide aparte.

### Qué NO incluye el respaldo

Se rehace aparte, después de restaurar: los **archivos** de Storage (mapas: se republican con `tiles.yml`; el volcado
trae solo las filas de `storage.objects`), el **Vault** (`push_fcm_url`, `push_fcm_clave`: el contenido va cifrado con
una clave raíz de Supabase que no viaja; se vuelven a cargar), la **configuración de Auth** (README § CI/CD), los
**secretos de las Edge Functions** (README de cada función) y las **fotos de tickets** (están en R2, no en la base).

### Restaurar un respaldo

Hace falta: la clave privada de age, `age` y `psql` (cliente de PostgreSQL 15 o más). Nunca sobre producción viva sin
avisar: el script se niega a escribir en `tiybkoltyxqzjoxmkqtt` salvo `RESTAURAR_EN_PRODUCCION=si`.

1. **Bajar la carpeta** del respaldo (la de la fecha que se quiere; la más reciente antes del release que falló) desde
   el bucket, con cualquier cliente S3 apuntado a `https://<RESPALDO_R2_CUENTA>.r2.cloudflarestorage.com`, o desde el
   panel de Cloudflare. Tiene que estar el `manifiesto.txt`.
2. **Una base nueva y vacía**: un proyecto Supabase nuevo, o la local (`docker compose -f compose.dev.yml up -d db`).
3. **Aplicar las migraciones HASTA la que tenía la base cuando se tomó el respaldo, ni una más.** El respaldo se toma
   *antes* de aplicar las migraciones del release: sus datos tienen el esquema de las migraciones anteriores. Si se
   aplican también las del release, una que saque o renombre una columna hace fallar la carga (`column "…" does not
   exist`). La versión está en el `manifiesto.txt` (`migraciones_hasta=`; `commit_que_se_despliega=` es el del release
   nuevo, **no** el de la base). Con el repo en cualquier commit que tenga esas migraciones (el de `develop` sirve):
   ```bash
   bash scripts/respaldo-migraciones-hasta.sh <migraciones_hasta> /tmp/restaurar
   (cd /tmp/restaurar && supabase db push --db-url "<url-de-la-base>" --yes)
   ```
   El script copia a `/tmp/restaurar` solo las migraciones con versión menor o igual. El paso 4 verifica que la base
   tenga justo esas (`supabase_migrations.schema_migrations`) y se niega si tiene de más o de menos.
4. **Cargar los datos**:
   ```bash
   bash scripts/respaldo-restaurar.sh <carpeta-del-respaldo> respaldos-produccion.key "<url-de-la-base>"
   ```
   Verifica las huellas del manifiesto y las migraciones de la base, descifra a una carpeta temporal privada, vacía las tablas que trae el volcado
   (las filas que sembraron las migraciones vienen también en el respaldo) y carga los datos en una sola transacción
   con los triggers apagados. Si algo falla, no queda nada a medias; se puede repetir.
5. **Lo que falta**: § «Qué NO incluye el respaldo». Y, si la restauración es en un proyecto nuevo, apuntar las apps
   y las Edge Functions al proyecto nuevo.

`--completo` restaura roles + esquema + datos del respaldo en una base sin migraciones: sirve si hace falta el esquema
**tal como estaba** y no el de las migraciones. **Ojo**: `supabase db dump` no emite los `REVOKE` sobre `anon` y
`service_role` y un proyecto nuevo les da `EXECUTE` por defecto sobre cada función nueva; en una restauración
completa, `anon` queda con permisos que producción no tiene. Antes de abrir la base a las apps, corré las pruebas
de permisos (`supabase/tests/0001_*`) y revocá lo que sobre.

**Prueba de restauración (30/11, base local, #329).** Con el volcado hecho por los mismos tres `supabase db dump`
(secuencia `--dry-run` del CLI 2.116 ejecutada con `pg_dump` 17 contra la base local con las 171 migraciones y datos del
seed): la tubería cifró los tres archivos, el script los descifró con la clave privada y los cargó en una base nueva
con las migraciones aplicadas (hasta la misma versión). Resultado: **mismos conteos en las 71 tablas, mismo contenido (huella idéntica del
volcado `--inserts` de los cinco esquemas) y esquema y permisos idénticos**. La restauración se repitió sobre la misma
base (idempotente). El modo `--completo`, en una base sin migraciones, dejó datos idénticos y el esquema equivalente
salvo los `EXECUTE` de `anon` descriptos arriba. Lo que **no** se pudo probar sin las credenciales de Cristian es
`supabase db dump --linked` contra el proyecto real y la subida a R2: eso lo prueba el primer simulacro (§ «El primer
deploy»), con una restauración de verificación al final.

## Rollback y hotfix

- **Funciones**: disparo manual con el tag anterior y `solo_funciones` = sí.
- **Base**: no se «des-aplica» una migración. Se corrige hacia adelante con una migración nueva (hotfix). Si se
  perdieron datos, se restaura el último respaldo previo al release (§ «Restaurar un respaldo») y se avisa antes de
  volver a desplegar.
- **Hotfix**, para no llevar a producción lo que hay en develop:
  1. `git checkout -b hotfix/<descripcion> origin/production` (el ruleset de nombres acepta `hotfix/…`);
  2. el arreglo, con título `fix: …` (y su migración, con timestamp mayor que la última de `production`);
  3. PR a `production` (**merge commit**, como todo PR a `production`) → CI → el Release PR pasa a `X.Y.(Z+1)` →
     mergearlo → deploy como arriba;
  4. **backport obligatorio** a `develop` (y a `staging`): PR de cherry-pick del mismo commit.
  5. Si el hotfix trajo una migración, las de develop que todavía no están en producción y tienen un timestamp
     **menor** que la del hotfix quedarían fuera de orden en el próximo release (el plan lo frena: «timestamp anterior
     a la última aplicada»). Antes de ese release, renombrales el timestamp en develop (solo el nombre del archivo,
     el contenido no cambia) a uno mayor que el del hotfix. En un proyecto que ya las tenga aplicadas con el nombre
     viejo (la demo), eso pide un `supabase migration repair` a mano.

## Producción sin datos de la demo

Decisión de Cristian (03/12, backend-supabase#345): la demo (`ohdsavwpasfpapbyutrv`) y producción son bases distintas, y
producción tiene que estar **limpia, sin nada de la demo**: ni filas de datos simulados ni archivos de la demo en sus
buckets. Cómo se cuida (todo es de solo lectura):

| Qué | Dónde | Cuándo |
|---|---|---|
| El chequeo `supabase/chequeos/produccion-sin-demo.sql` falla (SQLSTATE `PD001`) si alguna tabla de la aplicación (`public`, `sync`, `auditoria`, `ruteo`, `push` y `auth`) tiene una fila con una marca de la demo | último paso del deploy de `release.yml` («Producción sin datos de la demo») | en cada despliegue, también en el simulacro y en «solo funciones»; el deploy queda en rojo y el mensaje nombra la tabla y la cantidad |
| El mismo chequeo sobre una base recién migrada | `ci.yml` («Ninguna migración carga datos de la demo») | en cada PR: si una migración carga filas de la demo, falla |
| Ninguna migración lleva las marcas | `scripts/check-deploy.sh` (en CI) | en cada PR |
| Que el chequeo y el listado no escriban nada, y que `release.yml` lo corra | `scripts/check-deploy.sh` | en cada PR |
| El chequeo detecta cada tipo de marca y no señala lo que no la tiene | `supabase/tests/ops_produccion_sin_demo_test.sql` (pgTAP) | en cada PR |

Las **marcas** son las de las cargas de `supabase/seed-demo/` y `supabase/seed.sql`, que son ficticias a propósito:
ids `5eed0000-0000-7000-…` (demo-datos, volumen, listas), `dede0000-0000-7000-…` (la demo de Libertador San Martín) y
`09990000-0000-7000-…` (seed de ejemplo), y los correos `@example.com`. Se busca en el texto de cada fila, así que
también aparece una clave foránea o un campo `jsonb` que nombre una fila de la demo. Las semillas siguen entrando solo por
`scripts/db-seed.sh` (que rechaza una base remota) y `scripts/db-seed-demo.sh` (solo la local y la demo); `release.yml` y
`deploy.yml` no las corren (lo verifica `check-deploy.sh`), y `[db.seed] enabled = false`.

**Qué no ve el chequeo**: los archivos de los buckets. Un archivo de la demo no lleva ninguna marca, así que se
clasifica a mano con el listado.

### Qué tiene producción (a mano, con el acceso que autorice Cristian)

```bash
scripts/produccion-limpia.sh listar     # tablas con filas, buckets, carpetas de Storage y tamaños
scripts/produccion-limpia.sh chequear   # el mismo chequeo del deploy, a mano (como SELECT: --read-only no acepta el DO)
```

El listado (`supabase/chequeos/produccion-listar.sql`, un solo `SELECT`) devuelve una fila por tabla con filas
(`filas`, `con_marcas`, `bytes`), por bucket y por carpeta de Storage, el tamaño de la base y el total de Storage. Ese
total, sumado al de la demo, es lo que cuenta la cuota de 1 GB del plan gratis de la organización (backend-supabase#68).
El proyecto está fijo en producción: el script nunca consulta la demo. Una base recién migrada solo trae cuatro tablas con
filas (`sync.entidad`, `public.parametro_global`, `public.rol` y el historial de migraciones de Auth): todo lo demás que
aparezca en producción lo cargó alguien.

## Lo que no hace el release

- **Mapas**: los publica `tiles.yml` (a mano o cada hora para las zonas, si la variable de repo
  `MAPAS_ZONAS_PRODUCTION` vale `true`), con los mismos secretos del environment. Ver [`mapas-tiles.md`](./mapas-tiles.md).
  Ojo: `tiles.yml` empieza a correr cada hora en cuanto llegue a `production` (es la rama por defecto).
- **Configuración del proyecto** (`supabase/config.toml`): no viaja con `db push`. Auth, redirecciones y plantillas se
  cargan a mano en el panel (README § CI/CD y § Redirecciones).
- **Secretos de las funciones y del Vault**: se cargan una vez (README de cada función).

## Secretos y variables

Estado al 30/11 (leído con `gh api …/environments/production/secrets`, solo nombres). Los valores no van en el repo, ni
en logs, ni en mensajes.

| Nombre | Dónde | Lo usa | Para qué | Quién lo carga | ¿Está? |
|---|---|---|---|---|---|
| `SUPABASE_ACCESS_TOKEN` | env `production` (secreto) | release.yml, tiles.yml | token de gestión del CLI (link, push, funciones, secretos) | Cristian | sí |
| `SUPABASE_DB_PASSWORD` | env `production` (secreto) | release.yml | contraseña de la base para `db push` / `migration list` | Cristian | sí |
| `SUPABASE_PROJECT_ID` | env `production` (secreto) | release.yml, tiles.yml | ref del proyecto; release.yml exige que sea `tiybkoltyxqzjoxmkqtt` | Cristian | sí |
| `SUPABASE_SERVICE_ROLE_KEY` | env `production` (secreto, opcional) | tiles.yml | si falta, se pide al CLI con el token | Cristian | no (opcional) |
| `SUPABASE_URL` | env `production` (secreto, opcional) | tiles.yml | solo si el proyecto tiene dominio propio | Cristian | no (opcional) |
| `MAPAS_ZONAS_PRODUCTION` | repo (variable) | tiles.yml | publicar cada hora los mapas de las zonas en producción | Cristian | sí |
| `DEPLOY_DEVELOP` | repo (variable) | deploy.yml | deploy automático de develop (no afecta producción) | Cristian | no (apagado) |
| `RESPALDO_R2_CUENTA`, `RESPALDO_R2_CLAVE_DE_ACCESO`, `RESPALDO_R2_CLAVE_SECRETA` | env `production` (secretos) | release.yml | token de R2 con alcance solo al bucket de respaldos (§ «Respaldo») | Cristian | **no** |
| `RESPALDO_R2_BUCKET`, `RESPALDO_CLAVE_PUBLICA` | env `production` (variables o secretos) | release.yml | bucket privado solo para respaldos; clave **pública** de age para cifrar | Cristian | **no** |
| `R2_CUENTA`, `R2_CLAVE_DE_ACCESO`, `R2_CLAVE_SECRETA`, `R2_BUCKET` | secretos de función en Supabase | foto-ticket | fotos de tickets en Cloudflare R2 | Cristian (`supabase secrets set`) | sin verificar¹ |
| `PUSH_CLAVE`, `FCM_CUENTA_DE_SERVICIO` | secretos de función en Supabase | push-fcm | avisos push por FCM (proyecto Firebase `colportores-66b3b`) | Cristian | sin verificar¹ |
| `push_fcm_url`, `push_fcm_clave` | Vault de la base | `push.despertar()` | a qué función llamar y con qué clave | Cristian (SQL) | sin verificar¹ |

¹ El job deploy avisa por nombre cuáles faltan en cada release (`::warning::`); sin ellos la función contesta 503.

**release-please con el `GITHUB_TOKEN`** (decisión de Cristian del 30/11; no hay token propio). Hace falta, en la
configuración del repo (lo deja el orquestador con la cuenta admin):
- Settings → Actions → General → *Workflow permissions*: **«Allow GitHub Actions to create and approve pull requests»**
  prendido (hoy apagado);
- ruleset **«nomenclatura de ramas»**: sumar `refs/heads/release-please--**` a las exclusiones (la rama del Release PR,
  `release-please--branches--production`, no cumple `^(feature|fix|hotfix|chore|docs|refactor|test)/…` y el único
  bypass es OrganizationAdmin).

El Release PR queda a nombre de `github-actions`, sin CI (ver «Cortar un release», paso 2) y con 1 aprobación pedida
por el ruleset de `production`, que da Cristian. Con un token personal de Cristian el PR sería suyo y no podría
aprobarlo. Sin esos dos ajustes, el job `release` falla al abrir el PR o al pushear su rama, y no toca nada más.
