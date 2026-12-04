#!/usr/bin/env bash
# Restaura un respaldo cifrado de producción (el que sube scripts/respaldo-produccion.sh) en una base NUEVA.
# Paso a paso y qué esperar: docs/releases.md § «Restaurar un respaldo».
#
# uso: scripts/respaldo-restaurar.sh [--completo] <carpeta-del-respaldo> <clave-privada-de-age> <url-de-la-base>
#   <carpeta-del-respaldo>   la carpeta bajada del bucket: manifiesto.txt, roles.sql.age, esquema.sql.age, datos.sql.age
#   <clave-privada-de-age>   el archivo con la clave privada (AGE-SECRET-KEY-…), el que guarda Cristian fuera de GitHub
#   <url-de-la-base>         postgresql://usuario:clave@host:puerto/base de un proyecto Supabase NUEVO o de la base local
#
# Dos modos:
#   · por defecto (RECOMENDADO), «solo datos»: la base ya tiene las migraciones aplicadas (supabase db push / migration
#     up sobre la base vacía). Vacía las tablas que trae el volcado (las filas que sembraron las migraciones vienen
#     también en el respaldo) y carga los datos con los triggers apagados. El esquema y los permisos quedan EXACTOS: son
#     los de las migraciones. Probado en local: esquema y datos idénticos a los del origen.
#   · --completo: roles + esquema + datos del respaldo sobre una base sin migraciones. Ojo: `supabase db dump` no
#     emite los REVOKE sobre `anon` y `service_role`, y un proyecto nuevo les da EXECUTE por defecto sobre cada función
#     nueva: después hay que repasar los permisos (docs/releases.md). Por eso no es el modo recomendado.
#
# Verifica las huellas del manifiesto, descifra a una carpeta temporal privada (se borra al salir) y aplica todo en UNA
# transacción. Se niega a escribir sobre el proyecto de producción, salvo RESTAURAR_EN_PRODUCCION=si.
set -euo pipefail

modo=datos
if [ "${1:-}" = "--completo" ]; then modo=completo; shift; fi
[ $# -eq 3 ] || { echo "uso: $0 [--completo] <carpeta-del-respaldo> <clave-privada-de-age> <url-de-la-base>" >&2; exit 2; }
carpeta="$1"; clave="$2"; url="$3"
PRODUCCION=tiybkoltyxqzjoxmkqtt

for c in age psql sha256sum; do
  command -v "$c" >/dev/null 2>&1 || { echo "Falta el comando ${c}." >&2; exit 1; }
done
[ -s "$carpeta/manifiesto.txt" ] || { echo "No hay manifiesto.txt en ${carpeta}: no es un respaldo completo (la subida se cortó)." >&2; exit 1; }
[ -s "$clave" ] || { echo "No encuentro la clave privada ${clave}." >&2; exit 1; }
if [[ "$url" == *"$PRODUCCION"* ]] && [ "${RESTAURAR_EN_PRODUCCION:-}" != "si" ]; then
  echo "La URL apunta al proyecto de producción. Una restauración ahí pisa datos vivos: hacela solo a propósito (RESTAURAR_EN_PRODUCCION=si)." >&2
  exit 1
fi

# Huellas: lo que se bajó es lo que se subió.
while read -r _ archivo sha; do
  esperado="${sha#sha256=}"
  [ -f "$carpeta/$archivo" ] || { echo "Falta ${archivo} en la carpeta." >&2; exit 1; }
  real="$(sha256sum "$carpeta/$archivo" | cut -d' ' -f1)"
  [ "$real" = "$esperado" ] || { echo "La huella de ${archivo} no coincide con el manifiesto: archivo dañado." >&2; exit 1; }
done < <(grep -E '^archivo ' "$carpeta/manifiesto.txt" | sed -E 's/ +bytes=[0-9]+( en_claro=[0-9]+)?//')

# Solo datos: el esquema de la base tiene que ser EXACTAMENTE el del respaldo. Se toma ANTES de aplicar las migraciones
# del release, así que sus datos tienen el esquema de las migraciones hasta `migraciones_hasta` del manifiesto (no el del
# commit del release): aplicar de más (un DROP COLUMN, un rename) hace fallar el COPY. scripts/respaldo-migraciones-hasta.sh
# arma esa carpeta.
if [ "$modo" = datos ]; then
  hasta="$(sed -n 's/^migraciones_hasta=//p' "$carpeta/manifiesto.txt" | head -n 1)"
  if [ -z "$hasta" ] || [ "$hasta" = "desconocida" ]; then
    echo "Aviso: el manifiesto no dice hasta qué migración llegaba la base: no puedo comprobar que las de la base destino coincidan." >&2
  else
    actual="$(psql "$url" -X -At -c "select coalesce(max(version), 'ninguna') from supabase_migrations.schema_migrations" 2>/dev/null || true)"
    actual="${actual:-ninguna}"
    if [ "$actual" != "$hasta" ]; then
      echo "La base destino tiene migraciones hasta ${actual} y el respaldo se tomó con migraciones hasta ${hasta}. Tienen que ser las mismas:" >&2
      echo "armá una base con las migraciones hasta ${hasta} (bash scripts/respaldo-migraciones-hasta.sh ${hasta} <carpeta>; docs/releases.md § «Restaurar un respaldo») y volvé a correr esto." >&2
      exit 1
    fi
  fi
fi

tmp="$(umask 077 && mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
descifrar() { age -d -i "$clave" -o "$tmp/$1.sql" "$carpeta/$1.sql.age"; }

if [ "$modo" = completo ]; then
  for n in roles esquema datos; do descifrar "$n"; done
  # El orden y la bandera son los de la guía de restauración de Supabase.
  psql "$url" -X -q -o /dev/null --single-transaction -v ON_ERROR_STOP=1 \
    --file "$tmp/roles.sql" \
    --file "$tmp/esquema.sql" \
    --command 'SET session_replication_role = replica' \
    --file "$tmp/datos.sql"
  echo "Restaurado (completo): roles, esquema y datos. Falta repasar permisos y lo de docs/releases.md § «Qué no incluye el respaldo»."
else
  descifrar datos
  # Las tablas del volcado, tal cual salen de sus COPY: se vacían (con CASCADE) antes de cargarlas.
  tablas="$(grep -o '^COPY [^ ]*' "$tmp/datos.sql" | sed 's/^COPY //' | sort -u | paste -sd, -)"
  [ -n "$tablas" ] || { echo "El volcado de datos no trae ninguna tabla: respaldo vacío, no se restaura." >&2; exit 1; }
  {
    echo 'SET session_replication_role = replica;'
    echo "TRUNCATE ${tablas} CASCADE;"
    cat "$tmp/datos.sql"
  } > "$tmp/carga.sql"
  psql "$url" -X -q -o /dev/null --single-transaction -v ON_ERROR_STOP=1 --file "$tmp/carga.sql"
  echo "Restaurado (solo datos): $(tr ',' '\n' <<< "$tablas" | wc -l | tr -d ' ') tablas cargadas. Falta lo de docs/releases.md § «Qué no incluye el respaldo»."
fi
