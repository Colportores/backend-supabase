#!/usr/bin/env bash
# Arma una carpeta de proyecto Supabase con las migraciones HASTA una versión (inclusive): las que tenía la base de
# producción cuando se tomó un respaldo (`migraciones_hasta` del manifiesto.txt). Con esa carpeta se prepara la base donde
# se restaura (docs/releases.md § «Restaurar un respaldo»); no se aplica nada acá.
#
# uso: scripts/respaldo-migraciones-hasta.sh <version-de-14-digitos> <carpeta-destino>
#      cd <carpeta-destino> && supabase db push --db-url "<url-de-la-base-nueva>"
set -euo pipefail

[ $# -eq 2 ] || { echo "uso: $0 <version-de-14-digitos> <carpeta-destino>" >&2; exit 2; }
hasta="$1"; destino="$2"
[[ "$hasta" =~ ^[0-9]{14}$ ]] || { echo "La versión tiene que ser de 14 dígitos (migraciones_hasta del manifiesto); recibí «${hasta}»." >&2; exit 2; }

raiz="$(cd "$(dirname "$0")/.." && pwd)"
[ ! -e "$destino/supabase/migrations" ] || { echo "${destino}/supabase/migrations ya existe: usá una carpeta nueva." >&2; exit 1; }
mkdir -p "$destino/supabase/migrations"
cp "$raiz/supabase/config.toml" "$destino/supabase/config.toml"
# El CLI valida config.toml al arrancar y esa config apunta a las plantillas de correo.
[ ! -d "$raiz/supabase/templates" ] || cp -r "$raiz/supabase/templates" "$destino/supabase/templates"

copiadas=0
ultima=""
for f in "$raiz"/supabase/migrations/*.sql; do
  nombre="$(basename "$f")"
  v="${nombre%%_*}"
  if [[ "$v" =~ ^[0-9]{14}$ ]] && [ "$v" -le "$hasta" ]; then
    cp "$f" "$destino/supabase/migrations/$nombre"
    copiadas=$((copiadas + 1))
    ultima="$v"
  fi
done
[ "$copiadas" -gt 0 ] || { echo "Ninguna migración de este checkout llega hasta ${hasta}." >&2; exit 1; }
if [ "$ultima" != "$hasta" ]; then
  echo "Aviso: la última migración copiada es ${ultima}, no ${hasta}: este checkout no tiene la ${hasta}. Usá el checkout del tag del release anterior." >&2
fi
echo "Copiadas ${copiadas} migraciones (hasta ${ultima}) en ${destino}/supabase/migrations."
