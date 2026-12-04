#!/usr/bin/env python3
"""Arma el plan de migraciones de un deploy y frena lo que `supabase db push` haría mal o a ciegas.

Uso (lo llama .github/workflows/release.yml; no toca ninguna base, solo lee dos salidas del CLI):
  supabase migration list --linked --output-format json > lista.json
  supabase db push --linked --dry-run 2> dry-run.txt
  python3 scripts/deploy-plan-migraciones.py --lista lista.json --dry-run dry-run.txt \
      [--migraciones supabase/migrations] [--salida pendientes.txt] [--github-output "$GITHUB_OUTPUT"]

Frena (sale con 1) si:
  · el destino tiene migraciones que el repo no tiene (alguien aplicó algo a mano, o el tag es más viejo que la base);
  · una migración pendiente es ANTERIOR a la última aplicada (`db push` sin `--include-all` se niega, y con
    `--include-all` se aplicaría fuera de orden: en producción no se usa);
  · la lista del dry-run no coincide con la del historial (el plan que se muestra tiene que ser el que se aplica).

Deja en --salida las rutas de las migraciones pendientes (una por línea, en orden) y, en --github-output,
`pendientes=<n>`, `rango=<texto>` y `primera=`/`ultima=` (nombres de archivo), para etiquetar el release.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys

ARCHIVO = re.compile(r"\b(\d{14})_[^\s/]+\.sql\b")


def _numero(nombre: str) -> str:
    m = re.match(r"\d{14}_(\d{4})_", nombre)
    return m.group(1) if m else nombre.split("_", 1)[0]


def planear(lista: dict, dry_run: str, carpeta: str) -> tuple[list[str], list[str]]:
    """Devuelve (pendientes en orden, errores)."""
    errores: list[str] = []
    filas = lista.get("migrations")
    if not isinstance(filas, list):
        return [], ["La salida de `supabase migration list --output-format json` no trae `migrations`."]

    locales = sorted(f for f in os.listdir(carpeta) if re.match(r"^\d{14}_.+\.sql$", f))
    por_version: dict[str, str] = {}
    for f in locales:
        v = f[:14]
        if v in por_version:
            errores.append(f"Dos migraciones con el mismo timestamp {v}: {por_version[v]} y {f}.")
        por_version[v] = f

    aplicadas = sorted(str(r.get("remote") or "") for r in filas if r.get("remote"))
    solo_remotas = sorted(str(r["remote"]) for r in filas if r.get("remote") and not r.get("local"))
    pendientes_v = sorted(str(r["local"]) for r in filas if r.get("local") and not r.get("remote"))

    if solo_remotas:
        errores.append(
            "El destino tiene migraciones que este commit no tiene: " + ", ".join(solo_remotas) +
            ". O se aplicó algo a mano, o se está desplegando un tag más viejo que la base. No se aplica nada."
        )
    ultima_aplicada = aplicadas[-1] if aplicadas else ""
    fuera_de_orden = [v for v in pendientes_v if ultima_aplicada and v < ultima_aplicada]
    if fuera_de_orden:
        errores.append(
            "Migraciones pendientes con timestamp anterior a la última aplicada (" + ultima_aplicada + "): " +
            ", ".join(por_version.get(v, v) for v in fuera_de_orden) +
            ". Renombrá su timestamp (el contenido no cambia) en un PR; en producción no se usa --include-all."
        )
    faltan = [v for v in pendientes_v if v not in por_version]
    if faltan:
        errores.append("El historial nombra migraciones locales que no están en " + carpeta + ": " + ", ".join(faltan))

    pendientes = [por_version[v] for v in pendientes_v if v in por_version]
    if errores:
        # Con el historial ya roto el dry-run falla con su propio texto: no suma nada repetirlo.
        return pendientes, errores

    # El dry-run tiene que decir lo mismo. «Would push these migrations:» y una línea « • <archivo>» por migración;
    # «Remote database is up to date.» cuando no hay nada.
    en_dry_run = [m.group(0) for m in ARCHIVO.finditer(dry_run.split("Would push these migrations:", 1)[1])] \
        if "Would push these migrations:" in dry_run else []
    if "Would push these migrations:" not in dry_run and "up to date" not in dry_run.lower():
        errores.append("No entiendo la salida de `supabase db push --dry-run` (ni «Would push…» ni «up to date»).")
    elif en_dry_run != pendientes:
        errores.append(
            "El dry-run y el historial no coinciden. Dry-run: " + (", ".join(en_dry_run) or "nada") +
            ". Historial: " + (", ".join(pendientes) or "nada") + "."
        )
    return pendientes, errores


def rango(pendientes: list[str]) -> str:
    if not pendientes:
        return "ninguna (la base no se toca)"
    a, b = pendientes[0], pendientes[-1]
    if a == b:
        return f"{_numero(a)} ({a[:14]}), 1 migración"
    return f"{_numero(a)} → {_numero(b)} ({a[:14]} … {b[:14]}), {len(pendientes)} migraciones"


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--lista", required=True, help="salida de `supabase migration list --output-format json`")
    p.add_argument("--dry-run", required=True, help="salida (stderr y stdout) de `supabase db push --dry-run`")
    p.add_argument("--migraciones", default="supabase/migrations")
    p.add_argument("--salida", help="archivo donde dejar las rutas de las pendientes")
    p.add_argument("--github-output", help="archivo $GITHUB_OUTPUT")
    args = p.parse_args(argv)

    with open(args.lista, encoding="utf-8") as f:
        texto = f.read()
    # El CLI puede escribir avisos antes del JSON: se toma desde la primera llave.
    try:
        lista = json.loads(texto[texto.index("{"):])
    except ValueError as e:
        print(f"::error::No pude leer la lista de migraciones del destino: {e}")
        return 1
    with open(args.dry_run, encoding="utf-8") as f:
        dry = f.read()

    pendientes, errores = planear(lista, dry, args.migraciones)
    for e in errores:
        print(f"::error::{e}")
    if errores:
        return 1

    texto_rango = rango(pendientes)
    print(f"Migraciones pendientes: {texto_rango}")
    for m in pendientes:
        print(f"  • {m}")
    if args.salida:
        with open(args.salida, "w", encoding="utf-8") as f:
            f.writelines(os.path.join(args.migraciones, m) + "\n" for m in pendientes)
    if args.github_output:
        with open(args.github_output, "a", encoding="utf-8") as f:
            f.write(f"pendientes={len(pendientes)}\n")
            f.write(f"rango={texto_rango}\n")
            f.write(f"primera={pendientes[0] if pendientes else ''}\n")
            f.write(f"ultima={pendientes[-1] if pendientes else ''}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
