#!/usr/bin/env python3
"""Revisa las migraciones que un deploy va a aplicar y frena las destructivas sin aprobar.

Uso:
  python3 scripts/deploy-revisar-migraciones.py [--aprobar-todas] [--resumen <archivo.md>] <migración.sql>...

Destructiva = cualquier sentencia que se ejecute al migrar y lleve DROP (incluido ALTER … DROP), DELETE FROM o
TRUNCATE. Se busca en el SQL sin comentarios y sin el texto de los literales, salvo:
  · los cuerpos de funciones y procedimientos (`create function … as $$ … $$`) se revisan igual, aparte: no corren al
    migrar, pero una migración puede crear una función y llamarla en la misma migración, así que también cuentan;
  · los bloques `do $$ … $$` se revisan enteros, literales incluidos (un `execute 'drop …'` es un DROP).
Ante la duda se frena: un falso positivo cuesta una línea de aprobación; un falso negativo, datos.

Una migración destructiva pasa solo con la marca explícita, una línea de comentario propia con el motivo:
  -- deploy: destructiva aprobada: <por qué no se pierde nada que importe>
o con --aprobar-todas (el input `aprobar_destructivas` del disparo manual, que pide a una persona y la aprobación del
environment). Sale con 0 si no hay nada que frenar, 1 si hay destructivas sin aprobar y 2 ante un error de uso.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from dataclasses import dataclass, field

MARCA = re.compile(r"^[ \t]*--[ \t]*deploy:[ \t]*destructiva aprobada[ \t]*:[ \t]*(\S.*)$", re.IGNORECASE | re.MULTILINE)

# Qué se busca. El orden importa solo para el nombre que se muestra.
PATRONES = [
    ("DROP", re.compile(r"\bdrop\s+(?:(?:materialized|foreign)\s+)?([a-z_]+)", re.IGNORECASE)),
    ("DELETE", re.compile(r"\bdelete\s+from\b", re.IGNORECASE)),
    # `truncate` seguido de coma, `on` u `or` es un privilegio (`revoke delete, truncate, …`) o el evento de un trigger
    # (`before truncate on …`, `insert or truncate`), no un TRUNCATE.
    ("TRUNCATE", re.compile(r"\btruncate\b(?!\s*(?:,|on\b|or\b))", re.IGNORECASE)),
]

# Objetos cuyo DROP se lleva datos (o puede llevárselos en cascada). El resto (función, trigger, política, índice, vista,
# restricción, default, not null…) no borra filas, pero igual frena: el reporte solo lo distingue para quien aprueba.
CON_DATOS = {"table", "schema", "column", "database", "type", "domain", "extension", "sequence", "owned", "role"}


@dataclass
class Hallazgo:
    linea: int
    tipo: str
    detalle: str
    donde: str  # «sentencia», «bloque do» o «cuerpo de función»


@dataclass
class Revision:
    archivo: str
    hallazgos: list[Hallazgo] = field(default_factory=list)
    motivo: str | None = None


def _linea(texto: str, pos: int) -> int:
    return texto.count("\n", 0, pos) + 1


def _partir(sql: str):
    """Recorre el SQL y devuelve trozos (inicio, fin, clase) con clase en codigo|cadena|dolar|comentario.

    Entiende comentarios `--` y `/* */` (anidados), cadenas '…' ('' escapa), E'…' (\\ escapa), identificadores "…" y
    cadenas con dólar ($$…$$, $tag$…$tag$)."""
    i, n = 0, len(sql)
    inicio_codigo = 0
    trozos = []

    def cerrar_codigo(hasta):
        if hasta > inicio_codigo:
            trozos.append((inicio_codigo, hasta, "codigo"))

    while i < n:
        c = sql[i]
        if c == "-" and sql.startswith("--", i):
            cerrar_codigo(i)
            fin = sql.find("\n", i)
            fin = n if fin == -1 else fin
            trozos.append((i, fin, "comentario"))
            i = inicio_codigo = fin
            continue
        if c == "/" and sql.startswith("/*", i):
            cerrar_codigo(i)
            profundidad, j = 1, i + 2
            while j < n and profundidad:
                if sql.startswith("/*", j):
                    profundidad, j = profundidad + 1, j + 2
                elif sql.startswith("*/", j):
                    profundidad, j = profundidad - 1, j + 2
                else:
                    j += 1
            trozos.append((i, j, "comentario"))
            i = inicio_codigo = j
            continue
        if c == "'":
            cerrar_codigo(i)
            escape = i > 0 and sql[i - 1] in "eE" and (i < 2 or not (sql[i - 2].isalnum() or sql[i - 2] == "_"))
            j = i + 1
            while j < n:
                if escape and sql[j] == "\\":
                    j += 2
                    continue
                if sql[j] == "'":
                    if j + 1 < n and sql[j + 1] == "'":
                        j += 2
                        continue
                    break
                j += 1
            trozos.append((i, min(j + 1, n), "cadena"))
            i = inicio_codigo = min(j + 1, n)
            continue
        if c == '"':
            j = sql.find('"', i + 1)
            i = n if j == -1 else j + 1
            continue
        if c == "$":
            m = re.match(r"\$([A-Za-z_][A-Za-z0-9_]*)?\$", sql[i:])
            antes = sql[i - 1] if i > 0 else " "
            if m and not (antes.isalnum() or antes == "_"):
                etiqueta = m.group(0)
                fin = sql.find(etiqueta, i + len(etiqueta))
                fin = n if fin == -1 else fin + len(etiqueta)
                cerrar_codigo(i)
                trozos.append((i, fin, "dolar"))
                i = inicio_codigo = fin
                continue
        i += 1
    cerrar_codigo(n)
    return trozos


def _sin_comentarios(texto: str) -> str:
    """Reemplaza los comentarios por espacios (conserva los saltos de línea para no mover los números de línea)."""
    partes = []
    for a, b, clase in _partir(texto):
        trozo = texto[a:b]
        partes.append(re.sub(r"[^\n]", " ", trozo) if clase == "comentario" else trozo)
    return "".join(partes)


def _buscar(texto: str, base: int, sql: str, donde: str, out: list[Hallazgo]):
    for tipo, patron in PATRONES:
        for m in patron.finditer(texto):
            # `create temp table … on commit drop` borra la tabla temporal al terminar la transacción: no es un DROP.
            if tipo == "DROP" and re.search(r"\bon\s+commit\s*$", texto[: m.start()], re.IGNORECASE):
                continue
            objeto = m.group(1).lower() if tipo == "DROP" and m.lastindex else ""
            if tipo == "DROP":
                detalle = f"DROP {objeto.upper()}".strip()
                detalle += " (se lleva datos)" if objeto in CON_DATOS else " (sin datos propios)"
            else:
                detalle = f"{tipo} (se lleva datos)"
            out.append(Hallazgo(_linea(sql, base + m.start()), tipo, detalle, donde))


def revisar(ruta: str) -> Revision:
    with open(ruta, encoding="utf-8") as f:
        sql = f.read()
    rev = Revision(os.path.basename(ruta))
    m = MARCA.search(sql)
    if m:
        rev.motivo = m.group(1).strip()

    trozos = _partir(sql)
    # Se arma la sentencia en curso (código sin cadenas) para saber si un cuerpo con dólar es de un DO o de una función.
    sentencia = ""
    for a, b, clase in trozos:
        if clase == "codigo":
            texto = sql[a:b]
            _buscar(texto, a, sql, "sentencia", rev.hallazgos)
            ultimo = texto.rfind(";")
            sentencia = texto[ultimo + 1 :] if ultimo != -1 else sentencia + " " + texto
        elif clase == "dolar":
            # Sin los delimitadores: adentro de `$tag$ … $tag$` el texto es código (plpgsql o SQL) con sus comentarios.
            etiqueta = re.match(r"\$[A-Za-z0-9_]*\$", sql[a:b]).group(0)
            fin = b - len(etiqueta) if b - a >= 2 * len(etiqueta) and sql[a:b].endswith(etiqueta) else b
            cuerpo = sql[a + len(etiqueta) : fin]
            es_do = re.match(r"^\s*do\b", sentencia, re.IGNORECASE) is not None
            donde = "bloque do" if es_do else "cuerpo de función"
            _buscar(_sin_comentarios(cuerpo), a + len(etiqueta), sql, donde, rev.hallazgos)
            sentencia += " $cuerpo$ "
        # cadenas y comentarios sueltos (fuera de DO y de cuerpos) no se ejecutan: no se buscan.
    return rev


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--aprobar-todas", action="store_true")
    p.add_argument("--resumen", help="archivo Markdown donde agregar el reporte (p. ej. $GITHUB_STEP_SUMMARY)")
    p.add_argument("migraciones", nargs="*")
    args = p.parse_args(argv)

    revisiones = [revisar(r) for r in args.migraciones]
    frenadas = [r for r in revisiones if r.hallazgos and not r.motivo and not args.aprobar_todas]

    lineas = ["### Migraciones destructivas", ""]
    if not revisiones:
        lineas.append("No hay migraciones para revisar.")
    for r in revisiones:
        if not r.hallazgos:
            lineas.append(f"- `{r.archivo}`: sin DROP/DELETE/TRUNCATE.")
            continue
        if r.motivo:
            estado = f"aprobada con la marca: {r.motivo}"
        elif args.aprobar_todas:
            estado = "aprobada con `aprobar_destructivas` (disparo manual)"
        else:
            estado = "**SIN APROBAR**"
        lineas.append(f"- `{r.archivo}`: {len(r.hallazgos)} sentencia(s) destructiva(s), {estado}")
        for h in r.hallazgos[:15]:
            lineas.append(f"  - línea {h.linea}: {h.detalle}, en {h.donde}")
        if len(r.hallazgos) > 15:
            lineas.append(f"  - … y {len(r.hallazgos) - 15} más")
    if frenadas:
        lineas += [
            "",
            f"**Deploy frenado**: {len(frenadas)} migración(es) destructiva(s) sin aprobar. Revisá cada una y, si no se pierde",
            "nada que importe, agregale la línea `-- deploy: destructiva aprobada: <motivo>` en un PR (o volvé a disparar",
            "el deploy a mano con `aprobar_destructivas`). Hacé antes el respaldo (docs/releases.md § «Respaldo»).",
        ]
    reporte = "\n".join(lineas) + "\n"
    print(reporte)
    if args.resumen:
        with open(args.resumen, "a", encoding="utf-8") as f:
            f.write(reporte)
    for r in frenadas:
        print(f"::error file=supabase/migrations/{r.archivo}::Migración destructiva sin la marca «-- deploy: destructiva aprobada: <motivo>»")
    return 1 if frenadas else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
