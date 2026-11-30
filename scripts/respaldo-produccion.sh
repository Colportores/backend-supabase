#!/usr/bin/env bash
# Respaldo cifrado de la base de PRODUCCIÓN a un bucket privado de R2, ANTES de aplicar migraciones (release.yml,
# docs/releases.md § «Respaldo»; backend-supabase#329).
#
# uso: scripts/respaldo-produccion.sh validar   solo comprueba que estén los nombres y que tengan forma (sin red)
#      scripts/respaldo-produccion.sh hacer     volcado + cifrado + subida + verificación
#
# Qué garantiza:
#   · el volcado nunca toca el disco en claro ni sale de la tubería: `supabase db dump` → age → archivo .age. Con age
#     el runner solo tiene la clave PÚBLICA: aunque se filtre todo lo que ve el workflow, los respaldos no se abren;
#   · nada del volcado va a los logs, al resumen ni a los artefactos (este script no usa artefactos ni `set -x`);
#   · si un paso falla, sale con error y release.yml no aplica las migraciones (el paso siguiente depende de `hecho=true`);
#   · el conjunto se sube completo y el manifiesto va ÚLTIMO: una carpeta sin `manifiesto.txt` no es un respaldo.
#
# Variables (docs/releases.md § «Secretos y variables»): RESPALDO_R2_CUENTA, RESPALDO_R2_CLAVE_DE_ACCESO,
# RESPALDO_R2_CLAVE_SECRETA, RESPALDO_R2_BUCKET, RESPALDO_CLAVE_PUBLICA. Para `hacer`, además: TAG y SHA del release;
# opcionales: SIMULACRO=true, HISTORIAL_JSON (lista de migraciones del destino), RESPALDO_DIR, GITHUB_OUTPUT.
set -euo pipefail

RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
PROYECTO="${PROYECTO_PRODUCCION:-tiybkoltyxqzjoxmkqtt}"
NOMBRES=(RESPALDO_R2_CUENTA RESPALDO_R2_CLAVE_DE_ACCESO RESPALDO_R2_CLAVE_SECRETA RESPALDO_R2_BUCKET RESPALDO_CLAVE_PUBLICA)

error() { echo "::error::$*" >&2; }

validar() {
  local faltan=() malos=() n
  for n in "${NOMBRES[@]}"; do
    [ -n "${!n:-}" ] || faltan+=("$n")
  done
  if [ ${#faltan[@]} -gt 0 ]; then
    error "Faltan para el respaldo de producción: ${faltan[*]}. Cargalos en el environment production (docs/releases.md § «Secretos y variables»)."
    return 1
  fi

  # Solo se dice QUÉ nombre está mal y cómo debe ser: nunca el valor.
  local re_cuenta='^[0-9a-f]{32}$' re_bucket='^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$' re_clave='^age1[a-z0-9]{58}$'
  [[ "$RESPALDO_R2_CUENTA" =~ $re_cuenta ]] || malos+=("RESPALDO_R2_CUENTA (el Account ID de Cloudflare: 32 caracteres hexadecimales)")
  if ! [[ "$RESPALDO_R2_BUCKET" =~ $re_bucket ]] || [[ "$RESPALDO_R2_BUCKET" != *respaldo* ]]; then
    malos+=("RESPALDO_R2_BUCKET (un bucket solo para respaldos: minúsculas, números y guiones, y la palabra «respaldo» en el nombre)")
  fi
  if [[ "$RESPALDO_CLAVE_PUBLICA" == AGE-SECRET-KEY-* ]]; then
    malos+=("RESPALDO_CLAVE_PUBLICA (es una clave PRIVADA de age: sacala de GitHub y cargá la pública, la que empieza con age1)")
  elif ! [[ "$RESPALDO_CLAVE_PUBLICA" =~ $re_clave ]]; then
    malos+=("RESPALDO_CLAVE_PUBLICA (la clave pública de age: empieza con age1 y tiene 62 caracteres)")
  elif command -v age >/dev/null 2>&1 && ! printf 'x' | age -r "$RESPALDO_CLAVE_PUBLICA" >/dev/null 2>&1; then
    malos+=("RESPALDO_CLAVE_PUBLICA (age no la acepta: copiala de nuevo de la salida de age-keygen)")
  fi
  if [ ${#malos[@]} -gt 0 ]; then
    error "Valores con forma incorrecta para el respaldo de producción: ${malos[*]}."
    return 1
  fi
  echo "Variables del respaldo presentes y con forma correcta."
}

hacer() {
  : "${TAG:?falta TAG}" "${SHA:?falta SHA}"
  validar
  local c
  for c in supabase aws age python3 sha256sum; do
    command -v "$c" >/dev/null 2>&1 || { error "Falta el comando «${c}» para hacer el respaldo."; return 1; }
  done

  local dir="${RESPALDO_DIR:-${RUNNER_TEMP:-/tmp}/respaldo}"
  # shellcheck disable=SC2064
  trap "rm -rf '$dir'" EXIT
  rm -rf "$dir"
  (umask 077 && mkdir -p "$dir")
  umask 077

  export AWS_ACCESS_KEY_ID="$RESPALDO_R2_CLAVE_DE_ACCESO" AWS_SECRET_ACCESS_KEY="$RESPALDO_R2_CLAVE_SECRETA"
  export AWS_DEFAULT_REGION=auto AWS_EC2_METADATA_DISABLED=true AWS_PAGER=""
  # R2 no acepta las sumas de verificación por defecto del AWS CLI reciente.
  export AWS_REQUEST_CHECKSUM_CALCULATION=when_required AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
  local endpoint="https://${RESPALDO_R2_CUENTA}.r2.cloudflarestorage.com"
  local bucket="$RESPALDO_R2_BUCKET"

  # Antes de volcar nada: el bucket tiene que contestar con este token.
  if ! aws s3api head-bucket --bucket "$bucket" --endpoint-url "$endpoint" >/dev/null; then
    error "No puedo acceder al bucket de respaldos con el token cargado (RESPALDO_R2_*): revisá el bucket y que el token tenga lectura y escritura sobre ese bucket."
    return 1
  fi

  local ts simulacro_txt=no sufijo=""
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  if [ "${SIMULACRO:-false}" = "true" ]; then simulacro_txt=si; sufijo="-simulacro"; fi
  local prefijo="produccion/${TAG}/${ts}${sufijo}"

  # `supabase db dump` por la tubería: roles, esquema y datos (el volcado de datos incluye auth, storage y vault; no
  # incluye supabase_migrations, por eso el historial va aparte). Con pipefail, si el volcado falla, falla todo.
  volcar() {
    local nombre=$1 minimo=$2
    shift 2
    echo "Volcando ${nombre} (cifrado al pasar)…"
    if ! "$@" \
      | python3 -I "$RAIZ/scripts/respaldo-filtro.py" "$minimo" "$dir/${nombre}.bytes" \
      | age -r "$RESPALDO_CLAVE_PUBLICA" -o "$dir/${nombre}.sql.age"; then
      error "Falló el volcado «${nombre}»: no se aplica ninguna migración. Nada se subió."
      return 1
    fi
  }
  volcar roles 1 supabase db dump --linked --role-only
  volcar esquema 100 supabase db dump --linked
  volcar datos 50 supabase db dump --linked --data-only --use-copy

  local archivos=(roles.sql.age esquema.sql.age datos.sql.age)
  if [ -n "${HISTORIAL_JSON:-}" ] && [ -s "$HISTORIAL_JSON" ]; then
    cp "$HISTORIAL_JSON" "$dir/historial-migraciones.json"
    archivos+=(historial-migraciones.json)
  fi

  # Hasta qué migración llegaba la base cuando se volcó: el esquema de estos datos es el de las migraciones hasta esa
  # versión (el respaldo se toma ANTES de aplicar las del release), no el del commit que se despliega.
  local hasta=desconocida cantidad=desconocida
  if [ -n "${HISTORIAL_JSON:-}" ] && [ -s "$HISTORIAL_JSON" ]; then
    read -r hasta cantidad < <(python3 -I - "$HISTORIAL_JSON" <<'PY'
import json, sys
t = open(sys.argv[1], encoding="utf-8").read()
d = json.loads(t[t.find("{"):])
v = sorted(str(r["remote"]) for r in d.get("migrations", []) if r.get("remote"))
print(v[-1] if v else "ninguna", len(v))
PY
    ) || { hasta=desconocida; cantidad=desconocida; }
  fi

  # Manifiesto (sin datos de personas): qué es, de qué release, tamaños y huellas de lo que se subió.
  {
    echo "respaldo de produccion"
    echo "proyecto=${PROYECTO}"
    echo "release=${TAG}"
    echo "commit_que_se_despliega=${SHA}"
    echo "migraciones_hasta=${hasta}"
    echo "migraciones_aplicadas=${cantidad}"
    echo "fecha_utc=${ts}"
    echo "simulacro=${simulacro_txt}"
    echo "cli=$(supabase --version 2>/dev/null | tail -n 1)"
    echo "cifrado=age (clave publica; la privada no esta en GitHub)"
    local a nombre
    for a in "${archivos[@]}"; do
      nombre="${a%%.*}"
      if [ -f "$dir/${nombre}.bytes" ]; then
        echo "archivo ${a} bytes=$(wc -c < "$dir/${a}" | tr -d ' ') en_claro=$(tr -d '\n' < "$dir/${nombre}.bytes") sha256=$(sha256sum "$dir/${a}" | cut -d' ' -f1)"
      else
        echo "archivo ${a} bytes=$(wc -c < "$dir/${a}" | tr -d ' ') sha256=$(sha256sum "$dir/${a}" | cut -d' ' -f1)"
      fi
    done
  } > "$dir/manifiesto.txt"

  subir() {
    local archivo=$1 esperado real
    aws s3 cp "$dir/$archivo" "s3://${bucket}/${prefijo}/${archivo}" --endpoint-url "$endpoint" --only-show-errors \
      || { error "No se pudo subir ${archivo} al bucket de respaldos. No se aplica ninguna migración."; return 1; }
    esperado="$(wc -c < "$dir/$archivo" | tr -d ' ')"
    real="$(aws s3api head-object --bucket "$bucket" --key "${prefijo}/${archivo}" --endpoint-url "$endpoint" \
      --query ContentLength --output text)" || { error "No pude verificar ${archivo} en el bucket."; return 1; }
    if [ "$real" != "$esperado" ]; then
      error "${archivo} quedó con ${real} bytes en el bucket y pesa ${esperado}: respaldo incompleto. No se aplica ninguna migración."
      return 1
    fi
  }
  local a
  for a in "${archivos[@]}"; do subir "$a"; done
  subir manifiesto.txt

  echo "Respaldo cifrado de producción subido: ${prefijo}/ (${#archivos[@]} archivos y manifiesto, verificados por tamaño)."
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      echo "hecho=true"
      echo "prefijo=${prefijo}"
    } >> "$GITHUB_OUTPUT"
  fi
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "- Respaldo previo: \`${prefijo}/\` (cifrado con age, subido al bucket de respaldos y verificado)"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
}

case "${1:-}" in
  validar) validar ;;
  hacer) hacer ;;
  *) echo "uso: $0 validar|hacer" >&2; exit 2 ;;
esac
