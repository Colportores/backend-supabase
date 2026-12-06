#!/usr/bin/env bash
# Controles del deploy (sin Docker, sin red, sin secretos): los corre CI en el job de migraciones.
#
# Lo que tiene que seguir siendo cierto aunque alguien edite un workflow (docs/releases.md):
#   1. ningún workflow que toca un proyecto remoto resetea, siembra, corre supabase/ops/ ni usa --include-all;
#   2. release.yml solo despliega al proyecto de producción y frena el de la demo; deploy.yml frena producción;
#   3. `[db.seed] enabled = false` en config.toml (un `db reset --linked` no siembra el catálogo ficticio);
#   4. las acciones de los workflows del deploy y del release están fijadas por SHA;
#   5. los scripts que arman el plan y frenan las destructivas pasan sus pruebas;
#   6. el respaldo cifrado de producción (backend-supabase#329): release.yml lo hace ANTES de aplicar las migraciones,
#      las migraciones dependen de que haya salido bien, los volcados no pasan por artefactos ni por caché y las
#      pruebas del respaldo (scripts/respaldo_test.sh) pasan.
#   7. producción sin datos de la demo (backend-supabase#345): ninguna migración lleva marcas de la demo, el chequeo de solo
#      lectura existe, release.yml lo corre al final del despliegue y ni él ni el listado escriben nada.
set -euo pipefail

cd "$(dirname "$0")/.."

PRODUCCION=tiybkoltyxqzjoxmkqtt
DEMO=ohdsavwpasfpapbyutrv
fallas=0
falla() { echo "::error::$*" >&2; fallas=1; }

# Sin las líneas de comentario: los comentarios pueden nombrar lo prohibido para explicarlo.
# Con `| grep -q` el lector cierra el caño en la primera coincidencia y este grep muere por SIGPIPE (141): con pipefail
# eso era una falla al azar. Se tolera solo el 141; un archivo que falta (2) sigue fallando.
codigo() { local rc=0; grep -v -E '^[[:space:]]*#' "$1" || rc=$?; [ "$rc" -le 1 ] || [ "$rc" -eq 141 ]; }

for wf in .github/workflows/deploy.yml .github/workflows/release.yml; do
  [ -f "$wf" ] || { falla "falta $wf"; continue; }
  if codigo "$wf" | grep -n -i -E 'db reset|db-reset|db-seed|seed\.sql|seed-demo|--include-seed|--include-all|--include-roles|supabase/ops|retirar-demo|migration repair' >&2; then
    falla "$wf corre algo prohibido en un proyecto remoto (reset, seed, ops, --include-all o repair): ver líneas de arriba"
  fi
  if codigo "$wf" | grep -n -E 'uses:[[:space:]]*[^.[:space:]][^@[:space:]]*@' | grep -v -E '@[0-9a-f]{40}([[:space:]]|$)' >&2; then
    falla "$wf usa una acción sin fijar por SHA: ver líneas de arriba"
  fi
  codigo "$wf" | grep -q -E '^permissions:' || falla "$wf no declara permissions: a nivel de workflow"
done

for wf in .github/workflows/pr-titulo.yml; do
  if codigo "$wf" | grep -n -E 'uses:[[:space:]]*[^.[:space:]][^@[:space:]]*@' | grep -v -E '@[0-9a-f]{40}([[:space:]]|$)' >&2; then
    falla "$wf usa una acción sin fijar por SHA"
  fi
  if codigo "$wf" | grep -q 'pull_request_target'; then
    falla "$wf no puede usar pull_request_target (correría con secretos en PRs de forks)"
  fi
done

rel=.github/workflows/release.yml
codigo "$rel" | grep -q -E "^  PROYECTO_PRODUCCION: ${PRODUCCION}\$" || falla "$rel tiene que fijar PROYECTO_PRODUCCION: ${PRODUCCION}"
codigo "$rel" | grep -q -E "^  PROYECTO_DEMO: ${DEMO}\$" || falla "$rel tiene que fijar PROYECTO_DEMO: ${DEMO}"
codigo "$rel" | grep -q 'supabase link --project-ref "$PROYECTO_PRODUCCION"' || falla "$rel tiene que vincular el proyecto fijo, no el del secreto"
codigo "$rel" | grep -q 'supabase db push --linked --dry-run' || falla "$rel tiene que mostrar el plan (db push --dry-run) antes de aplicar"
codigo "$rel" | grep -q 'scripts/deploy-revisar-migraciones.py' || falla "$rel tiene que frenar las migraciones destructivas"
codigo .github/workflows/deploy.yml | grep -q -E "^  PROYECTO_PRODUCCION: ${PRODUCCION}\$" || falla "deploy.yml tiene que frenar el proyecto de producción"
if codigo .github/workflows/deploy.yml | grep -q -E 'options: \[.*production'; then
  falla "deploy.yml no despliega production: eso es release.yml"
fi

# El respaldo: existe, va antes de aplicar y las migraciones dependen de él. Los volcados con datos de personas no
# viajan por artefactos ni por la caché de Actions: cifrados o no, no hay razón para dejarlos ahí.
n_resp="$(codigo "$rel" | grep -n -E 'respaldo-produccion\.sh hacer' | head -n 1 | cut -d: -f1 || true)"
n_aplic="$(codigo "$rel" | grep -n -E 'supabase db push --linked --yes' | head -n 1 | cut -d: -f1 || true)"
if [ -z "$n_resp" ]; then
  falla "$rel tiene que hacer el respaldo (scripts/respaldo-produccion.sh hacer) antes de aplicar las migraciones"
elif [ -z "$n_aplic" ] || [ "$n_resp" -ge "$n_aplic" ]; then
  falla "$rel tiene que hacer el respaldo ANTES de «supabase db push»"
fi
codigo "$rel" | grep -q -E "steps\.respaldo\.outputs\.hecho == 'true'" || falla "$rel: «Aplicar migraciones» tiene que depender de steps.respaldo.outputs.hecho == 'true'"
codigo "$rel" | grep -q 'respaldo-produccion.sh validar' || falla "$rel tiene que validar al inicio las variables del respaldo"
for wf in .github/workflows/deploy.yml "$rel"; do
  if codigo "$wf" | grep -n -i -E 'upload-artifact|actions/cache' >&2; then
    falla "$wf no puede usar artefactos ni caché (los volcados no se guardan en GitHub): ver líneas de arriba"
  fi
done
if codigo scripts/respaldo-produccion.sh | grep -n -E 'dump .*(-f|--file)[ =]|>[[:space:]]*"?\$dir/[a-z]+\.sql"?([[:space:]]|$)' >&2; then
  falla "scripts/respaldo-produccion.sh no puede escribir un volcado en claro: tiene que pasar por age"
fi

# Producción sin datos de la demo (#345). Las marcas de lo que es de la demo (supabase/seed-demo/, supabase/seed.sql):
# ids 5eed0000-/dede0000-/09990000-0000-7000- y correos @example.com. Una migración corre en producción: no puede traerlas.
if grep -n -i -E '(5eed0000|dede0000|09990000)-0000-7000-|@example\.com' supabase/migrations/*.sql >&2; then
  falla "una migración lleva marcas de la demo (ids de las cargas de demo o correos @example.com): producción tiene que quedar sin datos de la demo (#345)"
fi
for chq in supabase/chequeos/produccion-sin-demo.sql supabase/chequeos/produccion-sin-demo-consulta.sql supabase/chequeos/produccion-listar.sql; do
  if [ ! -f "$chq" ]; then
    falla "falta $chq (#345)"
    continue
  fi
  # Solo lectura: sin una sola sentencia que escriba (los comentarios del SQL pueden nombrarlas).
  if grep -v -E '^[[:space:]]*--' "$chq" | grep -n -i -E '\b(insert|update|delete|truncate|drop|alter|create|grant|revoke|copy|vacuum|reindex)\b' >&2; then
    falla "$chq tiene que ser de solo lectura: ver líneas de arriba"
  fi
done
codigo "$rel" | grep -q 'supabase db query --linked -f supabase/chequeos/produccion-sin-demo.sql' \
  || falla "$rel tiene que correr supabase/chequeos/produccion-sin-demo.sql al final del despliegue (#345)"

# [db.seed] enabled = false
seed="$(awk '/^\[db\.seed\]/{s=1;next} /^\[/{s=0} s && /^[[:space:]]*enabled[[:space:]]*=/{gsub(/[[:space:]]/,""); print; exit}' supabase/config.toml)"
[ "$seed" = "enabled=false" ] || falla "supabase/config.toml: [db.seed] tiene que quedar enabled = false (está «${seed:-sin definir}»)"

if salida="$(python3 -I scripts/deploy_test.py 2>&1)"; then
  echo "$salida" | tail -n 1
else
  echo "$salida" >&2
  falla "scripts/deploy_test.py falló"
fi

# Respaldo: con age de verdad si está (CI lo instala: RESPALDO_EXIGIR_AGE=1), si no con un simulacro.
if salida="$(bash scripts/respaldo_test.sh 2>&1)"; then
  echo "$salida" | tail -n 1
else
  echo "$salida" >&2
  falla "scripts/respaldo_test.sh falló"
fi

if [ "$fallas" -ne 0 ]; then
  exit 1
fi
echo "OK: controles del deploy"
