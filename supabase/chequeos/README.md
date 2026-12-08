# Chequeos de solo lectura

SQL que **solo lee**. No son migraciones (`db push` no los aplica) ni operaciones de datos (`supabase/ops/`): se corren contra
una base para comprobar algo, y no cambian nada. `scripts/check-deploy.sh` verifica en CI que no contengan ninguna sentencia que escriba.

| Archivo | Para qué |
|---|---|
| `produccion-sin-demo.sql` | Falla (`PD001`) si alguna tabla de la aplicación tiene filas con marcas de la demo. Lo corre `release.yml` al final de cada despliegue a producción, `ci.yml` sobre la base recién migrada. A mano: `scripts/produccion-limpia.sh chequear` (versión SELECT, abajo). |
| `produccion-sin-demo-consulta.sql` | El mismo chequeo como un solo `SELECT` (`SIN DATOS DE LA DEMO` o `PRODUCCION CON DATOS DE LA DEMO: …`): el CLI 3.x con `--read-only` no acepta el `DO`. Lo corre `scripts/produccion-limpia.sh chequear`; el pgTAP comprueba que dice lo mismo que el `DO`. |
| `produccion-listar.sql` | Qué tiene una base: tablas con filas, buckets y carpetas de Storage, tamaños. Para decidir qué es de producción y qué de la demo (`scripts/produccion-limpia.sh listar`). |

Contexto, marcas y qué no ve el chequeo: [`docs/releases.md` § Producción sin datos de la demo](../../docs/releases.md).
Test: `supabase/tests/ops_produccion_sin_demo_test.sql`.
