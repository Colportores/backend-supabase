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
   que borran datos») y que el respaldo esté en marcha (§ «Respaldo»).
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
   5. si hay migraciones pendientes, `supabase db push --linked --yes --skip-vault` y comprueba que no quede nada
      pendiente. **Un release sin migraciones nuevas no toca la base**;
   6. publica las Edge Functions (`supabase functions deploy --use-api`, sin `--prune`) y avisa, por nombre, qué
      secretos de función faltan.
6. El job **etiquetar** suma al GitHub Release una sección «Despliegue en producción» con el **rango de migraciones
   aplicadas** (p. ej. `0207 → 0209 (20261124130000 … 20261126100000), 3 migraciones`, o `ninguna`), la fecha y el
   link a la corrida. Si el deploy falla o se cancela, igual anota «INCOMPLETO» con el rango del plan y si las
   migraciones llegaron a quedar aplicadas: el redeploy a mano solo ve lo que falta.
7. **Backport**: nada que hacer si todo vino de develop. Un hotfix sí (§ «Hotfix»).

Si el deploy se frenó o falló, el release ya existe: arreglá lo que haga falta y redesplegá a mano (abajo).

### Disparo manual (redesplegar un tag)

Actions → **Release** → *Run workflow* sobre `production` (desde otra rama el job no corre: el environment solo acepta
`production`):

| Input | Para qué |
|---|---|
| `tag` | `vX.Y.Z` ya publicado. Tiene que estar en la historia de `production` y tener un CI verde de push. |
| `dry_run` (por defecto **sí**) | Simulacro: link, plan, revisión de destructivas y secretos; no aplica ni publica. Correlo siempre primero. |
| `aprobar_destructivas` | Aprueba todas las migraciones que borran datos en este deploy (queda escrito en el resumen). Solo con el respaldo. |
| `solo_funciones` | No toca la base: publica las funciones del tag. Sirve para volver las funciones a un tag anterior. |

### El primer deploy

La base de producción está vacía: el primer release aplica **todas** las migraciones (171 al 30/11), y 16 frenan
(`DROP COLUMN`, un `DROP TABLE` y `DELETE`; sobre una base vacía no se pierde nada, pero el freno no lo sabe). Entonces:

1. El deploy automático del primer release se va a frenar en «Migraciones que borran datos». Es lo esperado.
2. Disparo manual con `tag=v0.1.0`, `dry_run` = sí: revisá el plan (las 171, en orden) y el resumen.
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
anteriores ya quedaron aplicadas. Decisión de Cristian (30/11): **el deploy hace solo un volcado cifrado a R2 antes de
migrar** (#329, PR #336). **Hasta que #336 esté mergeado no se corre el primer release con migraciones.** Un volcado
a mano, desde una máquina de confianza (nunca como artefacto de GitHub: tiene datos de personas), sirve de respaldo
extra:

```bash
supabase link --project-ref tiybkoltyxqzjoxmkqtt          # pide la contraseña de la base
supabase db dump --linked -f respaldo-vX.Y.Z-esquema.sql
supabase db dump --linked --data-only -f respaldo-vX.Y.Z-datos.sql
supabase db dump --linked --role-only -f respaldo-vX.Y.Z-roles.sql
```

Guardalo cifrado y fuera del repo. **Con el plan Free (el de hoy) Supabase no guarda respaldos diarios: este volcado es
el único respaldo.** Si el proyecto pasa a Pro (diarios; PITR aparte), verificá además en Database → Backups que el
último sea de hoy antes de aprobar el deploy.

## Rollback y hotfix

- **Funciones**: disparo manual con el tag anterior y `solo_funciones` = sí.
- **Base**: no se «des-aplica» una migración. Se corrige hacia adelante con una migración nueva (hotfix). Si se
  perdieron datos, se restaura el respaldo (Supabase: Database → Backups / PITR; o `psql` con el volcado) y se avisa
  antes de volver a desplegar.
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
