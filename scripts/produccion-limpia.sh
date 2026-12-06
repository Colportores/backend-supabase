#!/usr/bin/env bash
# Producción sin datos de la demo (backend-supabase#345). SOLO LECTURA: no escribe nada en ningún proyecto.
#
#   scripts/produccion-limpia.sh listar     qué tiene producción: tablas con filas, buckets, tamaños (supabase/chequeos/produccion-listar.sql)
#   scripts/produccion-limpia.sh chequear   falla (código 1) si hay datos de la demo; código 3 si no se pudo comprobar
#                                           (supabase/chequeos/produccion-sin-demo-consulta.sql: el mismo chequeo que corre release.yml, como SELECT)
#
# Con el CLI de Supabase 3.x logueado con el acceso de Cristian (o SUPABASE_ACCESS_TOKEN en el entorno). El proyecto está fijo:
# producción, nunca el de la demo. Es el mismo chequeo que corre release.yml al final de cada despliegue.
set -euo pipefail

PRODUCCION=tiybkoltyxqzjoxmkqtt
DEMO=ohdsavwpasfpapbyutrv

cd "$(dirname "$0")/.."

modo="${1:-}"
case "$modo" in
  listar) sql=supabase/chequeos/produccion-listar.sql ;;
  chequear) sql=supabase/chequeos/produccion-sin-demo-consulta.sql ;;
  *) echo "uso: $0 listar|chequear" >&2; exit 2 ;;
esac

command -v supabase >/dev/null || { echo "Falta el CLI de Supabase (supabase)." >&2; exit 1; }

# Nunca la demo: ni por el entorno (el destino de abajo es siempre producción).
if [ "${SUPABASE_PROJECT_ID:-}" = "$DEMO" ]; then
  echo "SUPABASE_PROJECT_ID es el proyecto de la DEMO; este script es solo para producción." >&2
  exit 1
fi

# Hace falta un CLI 3.x: `db query --read-only` corre la consulta en una transacción de solo lectura y es la única forma de que
# el CLI no pida confirmación (--yes autoriza escribir) en modo agente o sin terminal. El CLI 2.x no tiene esa opción.
if ! supabase db query --help 2>&1 | grep -q -- '--read-only'; then
  echo "Este CLI de Supabase no tiene 'db query --read-only' (hace falta 3.x; instalado: $(supabase --version 2>/dev/null))." >&2
  echo "No se consulta nada: sin --read-only no hay garantía de solo lectura." >&2
  exit 1
fi

# El destino va explícito (--remote=<ref>): no se vincula el checkout a producción y no se depende de un vínculo anterior.
if [ "$modo" = listar ]; then
  supabase db query --remote="$PRODUCCION" --read-only -f "$sql"
  exit 0
fi

# chequear: `--read-only` solo acepta SELECT, así que se corre la versión SELECT del chequeo (la misma lógica que el DO de
# release.yml). El resultado se lee del texto: «SIN DATOS DE LA DEMO» o «PRODUCCION CON DATOS DE LA DEMO: …». Cualquier otra
# cosa (error del CLI, sin red, sin acceso) es «no se pudo comprobar» y también falla.
salida="$(supabase db query --remote="$PRODUCCION" --read-only -f "$sql" 2>&1)" && rc=0 || rc=$?
printf '%s\n' "$salida"
if [ "$rc" -eq 0 ] && printf '%s' "$salida" | grep -q 'PRODUCCION CON DATOS DE LA DEMO'; then
  echo "FALLA: producción tiene datos de la demo (ver arriba)." >&2
  exit 1
fi
if [ "$rc" -ne 0 ] || ! printf '%s' "$salida" | grep -q 'SIN DATOS DE LA DEMO'; then
  echo "No se pudo comprobar producción (el CLI falló o la salida no es la esperada)." >&2
  exit 3
fi
echo "OK: producción sin datos de la demo."
