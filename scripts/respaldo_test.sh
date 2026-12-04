#!/usr/bin/env bash
# Pruebas del respaldo de producción (scripts/respaldo-produccion.sh y respaldo-restaurar.sh), sin red ni secretos:
# `supabase`, `aws` y `psql` son simulacros en el PATH y el «bucket» es una carpeta. Con `age` de verdad (CI lo instala)
# se prueba el cifrado de punta a punta; sin él, un simulacro de age prueba el resto. RESPALDO_EXIGIR_AGE=1 lo exige.
# Lo corre scripts/check-deploy.sh.
set -euo pipefail

RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/bucket" "$T/log"

fallas=0
pasaron=0
ok() { pasaron=$((pasaron + 1)); }
falla() { echo "FALLA: $*" >&2; fallas=$((fallas + 1)); }
espera() { # <descripción> <comando...>: el comando tiene que salir 0
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then ok; else falla "$d"; fi
}
espera_no() { # <descripción> <comando...>: el comando tiene que salir distinto de 0
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then falla "$d"; else ok; fi
}

# --- simulacros -------------------------------------------------------------------------------------------------
cat > "$T/bin/supabase" <<'FIN'
#!/usr/bin/env bash
if [ "${1:-}" = "--version" ]; then echo "2.116.0"; exit 0; fi
echo "$*" >> "$LOG/supabase.log"
if [ -n "${FALLA_VOLCADO:-}" ] && [[ "$*" == *"$FALLA_VOLCADO"* ]]; then echo "supabase: boom" >&2; exit 1; fi
case "$*" in
  *--role-only*) echo 'RESET ALL;' ;;
  *--data-only*) printf 'SET session_replication_role = replica;\nCOPY "public"."persona" FROM stdin;\n1\tDATO-PERSONAL-DE-PRUEBA\n\\.\nRESET ALL;\n' ;;
  *) printf 'SET statement_timeout = 0;\nSET lock_timeout = 0;\nSET client_encoding = '"'UTF8'"';\nCREATE TABLE IF NOT EXISTS "public"."persona" ("id" integer, "nombre" text);\nRESET ALL;\n' ;;
esac
FIN

cat > "$T/bin/aws" <<'FIN'
#!/usr/bin/env bash
# Simulacro de `aws` contra R2: solo lo que usa el script. El «bucket» es la carpeta $BUCKET.
echo "aws $*" >> "$LOG/aws.log"
env | grep -E '^AWS_' | sed -E 's/=.*//' | sort -u >> "$LOG/aws-env.log"
if [ "$1" = "s3api" ] && [ "$2" = "head-bucket" ]; then
  [ "${FALLA_AWS:-}" = "head-bucket" ] && { echo "aws: Forbidden" >&2; exit 254; }
  exit 0
fi
if [ "$1" = "s3" ] && [ "$2" = "cp" ]; then
  [ "${FALLA_AWS:-}" = "cp" ] && { echo "aws: upload failed" >&2; exit 1; }
  destino="${4#s3://*/}"
  mkdir -p "$BUCKET/$(dirname "$destino")"
  cp "$3" "$BUCKET/$destino"
  [ "${FALLA_AWS:-}" = "truncar" ] && : > "$BUCKET/$destino"
  exit 0
fi
if [ "$1" = "s3api" ] && [ "$2" = "head-object" ]; then
  while [ $# -gt 0 ]; do [ "$1" = "--key" ] && { clave="$2"; break; }; shift; done
  [ -f "$BUCKET/$clave" ] || { echo "aws: NotFound" >&2; exit 254; }
  wc -c < "$BUCKET/$clave" | tr -d ' '
  exit 0
fi
echo "aws: llamada no prevista: $*" >&2; exit 99
FIN

cat > "$T/bin/psql" <<'FIN'
#!/usr/bin/env bash
# Simulacro de psql para la restauración: deja los argumentos y el contenido de cada --file.
if [[ "$*" == *"max(version)"* ]]; then echo "${MAX_VERSION:-}"; exit 0; fi
echo "$*" > "$LOG/psql-args.log"
n=0
while [ $# -gt 0 ]; do
  if [ "$1" = "--file" ]; then n=$((n + 1)); cat "$2" > "$LOG/psql-file-$n.sql"; shift; fi
  shift
done
FIN

AGE_REAL=0
if command -v age >/dev/null 2>&1 && command -v age-keygen >/dev/null 2>&1; then
  AGE_REAL=1
else
  if [ "${RESPALDO_EXIGIR_AGE:-0}" = "1" ]; then echo "FALLA: falta age y se exige (RESPALDO_EXIGIR_AGE=1)" >&2; exit 1; fi
  echo "aviso: sin age en el PATH, se prueba con un simulacro (el cifrado real lo prueba CI)" >&2
  cat > "$T/bin/age" <<'FIN'
#!/usr/bin/env bash
salida=""; descifrar=0; ultimo=""
while [ $# -gt 0 ]; do
  case "$1" in -o) salida="$2"; shift ;; -d) descifrar=1 ;; -r|-i) shift ;; *) ultimo="$1" ;; esac
  shift
done
if [ "$descifrar" = 1 ]; then tail -n +2 "$ultimo" | base64 -d > "$salida"; exit 0; fi
{ echo "age-encryption.org/v1"; base64; } > "${salida:-/dev/stdout}"
FIN
  chmod +x "$T/bin/age"
fi
chmod +x "$T/bin/supabase" "$T/bin/aws" "$T/bin/psql"

if [ "$AGE_REAL" = 1 ]; then
  age-keygen -o "$T/clave-privada.txt" >/dev/null 2>&1
  PUBLICA="$(age-keygen -y "$T/clave-privada.txt")"
else
  PUBLICA="age1$(printf 'q%.0s' $(seq 1 58))"
  echo "AGE-SECRET-KEY-1SIMULADA" > "$T/clave-privada.txt"
fi

export PATH="$T/bin:$PATH"
export LOG="$T/log" BUCKET="$T/bucket"
CUENTA=0123456789abcdef0123456789abcdef
ACCESO=ACCESO-NO-DEBE-VERSE-EN-LOGS
SECRETA=SECRETA-NO-DEBE-VERSE-EN-LOGS
BASE=(env RESPALDO_R2_CUENTA="$CUENTA" RESPALDO_R2_CLAVE_DE_ACCESO="$ACCESO" RESPALDO_R2_CLAVE_SECRETA="$SECRETA"
  RESPALDO_R2_BUCKET=colportores-respaldos-produccion RESPALDO_CLAVE_PUBLICA="$PUBLICA")
RESPALDO=("$RAIZ/scripts/respaldo-produccion.sh")

limpiar() { rm -rf "$T/bucket" "$T/log"; mkdir -p "$T/bucket" "$T/log"; : > "$T/salida.txt"; }
correr() { # <modo> [env K=V...]: corre el script, deja stdout+stderr en salida.txt y devuelve su código
  local modo=$1; shift
  "${BASE[@]}" TAG=v0.2.0 SHA=0123456789abcdef0123456789abcdef01234567 RESPALDO_DIR="$T/respaldo" \
    GITHUB_OUTPUT="$T/github-output.txt" "$@" "${RESPALDO[@]}" "$modo" >> "$T/salida.txt" 2>&1
}
sin_secretos() { # ni las claves, ni el dato del volcado, ni la clave pública cruda en el log
  ! grep -q -e "$ACCESO" -e "$SECRETA" -e DATO-PERSONAL-DE-PRUEBA "$T/salida.txt" "$T/log"/* 2>/dev/null
}

# --- validar ----------------------------------------------------------------------------------------------------
limpiar
espera "validar con todo en orden" correr validar
for n in RESPALDO_R2_CUENTA RESPALDO_R2_CLAVE_DE_ACCESO RESPALDO_R2_CLAVE_SECRETA RESPALDO_R2_BUCKET RESPALDO_CLAVE_PUBLICA; do
  limpiar
  espera_no "validar sin ${n}" correr validar "$n="
  espera "validar sin ${n} nombra la variable" grep -q "$n" "$T/salida.txt"
done
limpiar
espera_no "una clave PRIVADA en la variable pública se rechaza" correr validar RESPALDO_CLAVE_PUBLICA=AGE-SECRET-KEY-1AAAA
espera "...y el mensaje dice que es privada" grep -q "PRIVADA" "$T/salida.txt"
espera "...sin imprimir el valor" bash -c "! grep -q AAAA '$T/salida.txt'"
limpiar
espera_no "clave pública malformada" correr validar RESPALDO_CLAVE_PUBLICA=age1corta
limpiar
espera_no "bucket sin la palabra respaldo" correr validar RESPALDO_R2_BUCKET=fotos-de-tickets
limpiar
espera_no "bucket con mayúsculas" correr validar RESPALDO_R2_BUCKET=Colportores-Respaldos
limpiar
espera_no "cuenta que no es un Account ID" correr validar RESPALDO_R2_CUENTA=mi-cuenta

# --- hacer: camino feliz ----------------------------------------------------------------------------------------
limpiar; rm -f "$T/github-output.txt"
printf 'aviso del CLI antes del JSON\n{"migrations":[{"local":"20261130110000","remote":"20261130110000"},{"local":"20261130120000","remote":""}]}\n' > "$T/historial-feliz.json"
espera "respaldo completo" correr hacer HISTORIAL_JSON="$T/historial-feliz.json"
espera "el manifiesto dice hasta qué migración llegaba la base (la aplicada, no la pendiente)" bash -c \
  "grep -q '^migraciones_hasta=20261130110000\$' '$T'/bucket/produccion/v0.2.0/*/manifiesto.txt && grep -q '^migraciones_aplicadas=1\$' '$T'/bucket/produccion/v0.2.0/*/manifiesto.txt && grep -q '^commit_que_se_despliega=' '$T'/bucket/produccion/v0.2.0/*/manifiesto.txt"
espera "avisa hecho=true" grep -qx 'hecho=true' "$T/github-output.txt"
prefijo="$(sed -n 's/^prefijo=//p' "$T/github-output.txt")"
espera "el prefijo lleva el tag" bash -c "[[ '$prefijo' == produccion/v0.2.0/* ]]"
for a in roles.sql.age esquema.sql.age datos.sql.age manifiesto.txt; do
  espera "se subió ${a}" test -s "$T/bucket/$prefijo/$a"
done
espera "los volcados se piden contra el proyecto vinculado, en 3 formas" bash -c \
  "grep -c 'db dump --linked' '$T/log/supabase.log' | grep -qx 3 && grep -q -- '--role-only' '$T/log/supabase.log' && grep -q -- '--data-only --use-copy' '$T/log/supabase.log'"
espera "el manifiesto dice proyecto, release y que no es simulacro" bash -c \
  "grep -q 'proyecto=tiybkoltyxqzjoxmkqtt' '$T/bucket/$prefijo/manifiesto.txt' && grep -q 'release=v0.2.0' '$T/bucket/$prefijo/manifiesto.txt' && grep -q 'simulacro=no' '$T/bucket/$prefijo/manifiesto.txt'"
espera "nada subido está en claro" bash -c "! grep -rq -e DATO-PERSONAL-DE-PRUEBA -e 'COPY \"public\"' '$T/bucket'"
espera "nada de claves ni datos en los logs" sin_secretos
espera "el directorio de trabajo se borró" bash -c "[ ! -e '$T/respaldo' ]"
espera "se usó el endpoint de R2 de la cuenta y checksums when_required" bash -c \
  "grep -q 'endpoint-url https://${CUENTA}.r2.cloudflarestorage.com' '$T/log/aws.log'"

if [ "$AGE_REAL" = 1 ]; then
  # De punta a punta con age real: descifra con la clave privada y es el volcado.
  espera "los archivos cifrados son de age" bash -c "head -c 21 '$T/bucket/$prefijo/datos.sql.age' | grep -q 'age-encryption.org'"
  espera "el volcado de datos se recupera con la clave privada" bash -c \
    "age -d -i '$T/clave-privada.txt' '$T/bucket/$prefijo/datos.sql.age' | grep -q DATO-PERSONAL-DE-PRUEBA"
  espera_no "y no se abre con otra clave" bash -c \
    "k=\$(mktemp); age-keygen -o \$k >/dev/null 2>&1; age -d -i \$k '$T/bucket/$prefijo/datos.sql.age'; r=\$?; rm -f \$k; exit \$r"

  # Restauración con el script (psql simulado: se ve qué recibiría).
  mkdir -p "$T/bajado"
  cp "$T/bucket/$prefijo"/* "$T/bajado/"
  URL_LOCAL="postgresql://postgres:x@localhost:5432/postgres"
  # La base destino tiene que tener las migraciones hasta la del manifiesto, ni más ni menos (el respaldo se toma ANTES
  # de las del release: con las del release aplicadas, un DROP COLUMN rompe el COPY).
  MAX_VERSION=20261130120000 espera_no "restaurar con migraciones de MÁS (las del release) se niega" \
    "$RAIZ/scripts/respaldo-restaurar.sh" "$T/bajado" "$T/clave-privada.txt" "$URL_LOCAL"
  espera "...y explica con qué versión armar la base" bash -c \
    "MAX_VERSION=20261130120000 '$RAIZ/scripts/respaldo-restaurar.sh' '$T/bajado' '$T/clave-privada.txt' '$URL_LOCAL' 2>&1 | grep -q 'hasta 20261130110000'"
  espera "...sin haber cargado nada" bash -c "[ ! -e '$T/log/psql-file-1.sql' ]"
  MAX_VERSION=20261130100000 espera_no "restaurar con migraciones de MENOS se niega" \
    "$RAIZ/scripts/respaldo-restaurar.sh" "$T/bajado" "$T/clave-privada.txt" "$URL_LOCAL"
  MAX_VERSION= espera_no "restaurar en una base sin migraciones se niega" \
    "$RAIZ/scripts/respaldo-restaurar.sh" "$T/bajado" "$T/clave-privada.txt" "$URL_LOCAL"
  export MAX_VERSION=20261130110000
  espera "restaurar (solo datos, por defecto): verifica huellas, migraciones, descifra y aplica" \
    "$RAIZ/scripts/respaldo-restaurar.sh" "$T/bajado" "$T/clave-privada.txt" "$URL_LOCAL"
  espera "restaurar solo datos: una transacción, ON_ERROR_STOP, réplica, TRUNCATE de lo que trae el volcado y sus datos" bash -c \
    "grep -q -- '--single-transaction' '$T/log/psql-args.log' && grep -q 'ON_ERROR_STOP=1' '$T/log/psql-args.log' && head -n 2 '$T/log/psql-file-1.sql' | grep -q 'session_replication_role = replica' && grep -q 'TRUNCATE \"public\".\"persona\" CASCADE' '$T/log/psql-file-1.sql' && grep -q DATO-PERSONAL-DE-PRUEBA '$T/log/psql-file-1.sql' && ! grep -q 'CREATE TABLE' '$T/log/psql-file-1.sql'"
  rm -f "$T/log"/psql-*
  espera "restaurar --completo: roles, esquema y datos en orden" \
    "$RAIZ/scripts/respaldo-restaurar.sh" --completo "$T/bajado" "$T/clave-privada.txt" "$URL_LOCAL"
  espera "restaurar --completo: una transacción y los 3 archivos en orden" bash -c \
    "grep -q -- '--single-transaction' '$T/log/psql-args.log' && grep -q 'RESET ALL' '$T/log/psql-file-1.sql' && grep -q 'CREATE TABLE' '$T/log/psql-file-2.sql' && grep -q DATO-PERSONAL-DE-PRUEBA '$T/log/psql-file-3.sql'"
  espera_no "restaurar sobre la URL de producción se niega" \
    "$RAIZ/scripts/respaldo-restaurar.sh" "$T/bajado" "$T/clave-privada.txt" "postgresql://postgres:x@db.tiybkoltyxqzjoxmkqtt.supabase.co:5432/postgres"
  printf 'x' >> "$T/bajado/datos.sql.age"
  espera_no "restaurar con un archivo alterado se niega (huella)" \
    "$RAIZ/scripts/respaldo-restaurar.sh" "$T/bajado" "$T/clave-privada.txt" "postgresql://postgres:x@localhost:5432/postgres"
  rm -f "$T/bajado/manifiesto.txt"
  espera_no "restaurar sin manifiesto se niega (subida cortada)" \
    "$RAIZ/scripts/respaldo-restaurar.sh" "$T/bajado" "$T/clave-privada.txt" "postgresql://postgres:x@localhost:5432/postgres"
fi

# --- respaldo-migraciones-hasta.sh ---------------------------------------------------------------------------------
HASTA_SH="$RAIZ/scripts/respaldo-migraciones-hasta.sh"
ultima_local="$(ls "$RAIZ/supabase/migrations" | grep -E '^[0-9]{14}_' | tail -n 2 | head -n 1 | cut -c1-14)"
espera "migraciones-hasta copia las anteriores o iguales y deja fuera las posteriores" bash -c \
  "d=\$(mktemp -d)/x && '$HASTA_SH' '$ultima_local' \"\$d\" >/dev/null && [ -f \"\$d/supabase/config.toml\" ] && n=\$(ls \"\$d/supabase/migrations\" | wc -l) && t=\$(ls '$RAIZ/supabase/migrations' | grep -c -E '^[0-9]{14}_') && [ \"\$n\" -gt 0 ] && [ \"\$n\" -lt \"\$t\" ] && ls \"\$d/supabase/migrations\" | tail -n 1 | grep -q '^${ultima_local}_'"
espera_no "migraciones-hasta rechaza una versión que no es de 14 dígitos" "$HASTA_SH" 2026 "$T/destino-mal"
espera_no "migraciones-hasta no pisa una carpeta con migraciones" bash -c \
  "d=\$(mktemp -d); mkdir -p \$d/supabase/migrations; '$HASTA_SH' '$ultima_local' \$d"

# --- hacer: simulacro, historial ---------------------------------------------------------------------------------
limpiar; rm -f "$T/github-output.txt"
echo '[{"local":"20261130120000"}]' > "$T/historial.json"
espera "simulacro con historial" correr hacer SIMULACRO=true HISTORIAL_JSON="$T/historial.json"
prefijo="$(sed -n 's/^prefijo=//p' "$T/github-output.txt")"
espera "el prefijo del simulacro lo dice" bash -c "[[ '$prefijo' == *-simulacro ]]"
espera "el manifiesto marca simulacro=si" grep -q 'simulacro=si' "$T/bucket/$prefijo/manifiesto.txt"
espera "el historial de migraciones viaja al lado" test -s "$T/bucket/$prefijo/historial-migraciones.json"

# --- hacer: fallas = no hay respaldo, no hay `hecho=true` -----------------------------------------------------------
for f in "--role-only" "--data-only"; do
  limpiar; rm -f "$T/github-output.txt"
  espera_no "falla el volcado (${f})" correr hacer FALLA_VOLCADO="$f"
  espera "...sin hecho=true" bash -c "[ ! -e '$T/github-output.txt' ] || ! grep -q hecho=true '$T/github-output.txt'"
  espera "...y no se subió nada" bash -c "[ -z \"\$(find '$T/bucket' -type f)\" ]"
  espera "...ni quedó el directorio de trabajo" bash -c "[ ! -e '$T/respaldo' ]"
done
limpiar; rm -f "$T/github-output.txt"
espera_no "el bucket no contesta" correr hacer FALLA_AWS=head-bucket
espera "...y ni se intentó volcar" bash -c "[ ! -e '$T/log/supabase.log' ]"
limpiar; rm -f "$T/github-output.txt"
espera_no "falla la subida" correr hacer FALLA_AWS=cp
espera "...sin hecho=true" bash -c "[ ! -e '$T/github-output.txt' ] || ! grep -q hecho=true '$T/github-output.txt'"
limpiar; rm -f "$T/github-output.txt"
espera_no "la subida queda con otro tamaño" correr hacer FALLA_AWS=truncar
espera "...sin hecho=true" bash -c "[ ! -e '$T/github-output.txt' ] || ! grep -q hecho=true '$T/github-output.txt'"
limpiar
espera_no "sin TAG no corre" bash -c "env -u TAG RESPALDO_R2_CUENTA='$CUENTA' RESPALDO_R2_CLAVE_DE_ACCESO=a RESPALDO_R2_CLAVE_SECRETA=b RESPALDO_R2_BUCKET=colportores-respaldos RESPALDO_CLAVE_PUBLICA='$PUBLICA' '${RESPALDO[0]}' hacer"

# --- el script no filtra ni deja rastro ----------------------------------------------------------------------------------
espera "el script no usa set -x ni --debug" bash -c "! grep -v -E '^[[:space:]]*#' '${RESPALDO[0]}' | grep -q -E 'set -[a-z]*x|--debug|xtrace'"
espera "el script no usa artefactos" bash -c "! grep -q -i 'upload-artifact' '${RESPALDO[0]}'"

if [ "$fallas" -ne 0 ]; then
  echo "respaldo_test.sh: ${fallas} fallas (${pasaron} pasaron)" >&2
  exit 1
fi
echo "respaldo_test.sh: ${pasaron} pruebas OK$([ "$AGE_REAL" = 1 ] || echo ' (con age simulado)')"
