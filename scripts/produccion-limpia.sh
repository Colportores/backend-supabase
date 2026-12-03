#!/usr/bin/env bash
# Producción sin datos de la demo (backend-supabase#345). SOLO LECTURA: no escribe nada en ningún proyecto.
#
#   scripts/produccion-limpia.sh listar     qué tiene producción: tablas con filas, buckets, tamaños (supabase/chequeos/produccion-listar.sql)
#   scripts/produccion-limpia.sh chequear   falla (código 1) si hay datos de la demo (supabase/chequeos/produccion-sin-demo.sql)
#
# Con el CLI de Supabase logueado con el acceso de Cristian (o SUPABASE_ACCESS_TOKEN en el entorno). El proyecto está fijo:
# producción, nunca el de la demo. Es el mismo chequeo que corre release.yml al final de cada despliegue.
set -euo pipefail

PRODUCCION=tiybkoltyxqzjoxmkqtt
DEMO=ohdsavwpasfpapbyutrv

cd "$(dirname "$0")/.."

modo="${1:-}"
case "$modo" in
  listar) sql=supabase/chequeos/produccion-listar.sql ;;
  chequear) sql=supabase/chequeos/produccion-sin-demo.sql ;;
  *) echo "uso: $0 listar|chequear" >&2; exit 2 ;;
esac

command -v supabase >/dev/null || { echo "Falta el CLI de Supabase (supabase)." >&2; exit 1; }

# Nunca la demo: ni por el entorno ni por un vínculo anterior.
if [ "${SUPABASE_PROJECT_ID:-}" = "$DEMO" ]; then
  echo "SUPABASE_PROJECT_ID es el proyecto de la DEMO; este script es solo para producción." >&2
  exit 1
fi

supabase link --project-ref "$PRODUCCION" >&2
vinculado="$(cat supabase/.temp/project-ref 2>/dev/null || true)"
if [ "$vinculado" != "$PRODUCCION" ]; then
  echo "El CLI quedó vinculado a «${vinculado}», no a ${PRODUCCION}. No se consulta nada." >&2
  exit 1
fi

supabase db query --linked -f "$sql"
if [ "$modo" = chequear ]; then
  echo "OK: producción sin datos de la demo."
fi
