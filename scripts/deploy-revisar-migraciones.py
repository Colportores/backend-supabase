#!/usr/bin/env python3
"""Revisa las migraciones que un deploy va a aplicar y frena las que borran datos sin aprobar.

Uso:
  python3 scripts/deploy-revisar-migraciones.py [--aprobar-todas] [--resumen <archivo.md>] <migración.sql>...

FRENA (decisión de Cristian del 30/11: «solo lo que borra datos»):
  · DROP de algo que guarda datos: TABLE, COLUMN (también `ALTER TABLE … DROP [IF EXISTS] col`, con o sin COLUMN),
    SCHEMA, TYPE, DOMAIN, DATABASE, EXTENSION, SEQUENCE, OWNED, MATERIALIZED VIEW, FOREIGN TABLE, ATTRIBUTE;
  · cualquier DROP con CASCADE (un `drop function … cascade` se lleva la columna generada que la usa);
  · DROP de algo que no se reconoce (ante la duda, frena);
  · DELETE (`delete from …` y el `then delete` de un MERGE) y TRUNCATE.
SOLO SE LISTA en el reporte, sin frenar:
  · DROP FUNCTION / PROCEDURE / TRIGGER / POLICY / INDEX / VIEW / CONSTRAINT / DEFAULT / NOT NULL / … sin CASCADE;
  · `UPDATE … SET` sin WHERE y `ALTER … TYPE … USING`: pisan valores de todas las filas (decisión del 30/11, rev #322).

Cómo se busca: el SQL se normaliza antes, con los comentarios (`--`, `/* */` anidados) como espacios y el contenido
de los literales ('…', E'…', $tag$…$tag$) fuera de la búsqueda; los identificadores entre comillas se respetan, y
los saltos de línea y mayúsculas no importan. Se revisan aparte, como SQL:
  · los cuerpos de `do $$ … $$` y de funciones y procedimientos (una migración puede crear una función y llamarla);
  · los literales que se ejecutan: los de una sentencia con `execute`, `cron.schedule`, `cron.schedule_in_database`,
    `dblink_exec` o `dblink` (p. ej. `select cron.schedule('j', '0 3 * * *', 'delete from ventas')`).
Un literal suelto (`comment on … is 'drop table'`) no se ejecuta y no cuenta.

Una migración que frena pasa solo con la marca explícita, una línea de comentario propia con el motivo:
  -- deploy: destructiva aprobada: <por qué no se pierde nada que importe>
o con --aprobar-todas (el input `aprobar_destructivas` del disparo manual, que pide a una persona y la aprobación del
environment). Sale con 0 si no hay nada que frenar, 1 si hay algo sin aprobar y 2 ante un error de uso.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from dataclasses import dataclass, field

MARCA = re.compile(r"^[ \t]*--[ \t]*deploy:[ \t]*destructiva aprobada[ \t]*:[ \t]*(\S.*)$", re.IGNORECASE | re.MULTILINE)

# DROP <esto> se lleva datos.
CON_DATOS = {
    "table", "column", "schema", "type", "domain", "database", "extension", "sequence", "owned", "materialized",
    "foreign", "attribute",
}
# DROP <esto> no borra filas (salvo con CASCADE): solo al reporte. `if` es `drop … if exists`: se mira lo que sigue.
SIN_DATOS = {
    "function", "procedure", "routine", "aggregate", "trigger", "policy", "index", "view", "constraint", "default",
    "not", "expression", "identity", "rule", "operator", "cast", "publication", "subscription", "role", "user",
    "group", "statistics", "event", "server", "collation", "conversion", "language", "text", "access", "transform",
    "tablespace", "value",
}
EJECUTA = re.compile(r"\b(execute|cron\s*\.\s*schedule(_in_database)?|dblink_exec|dblink)\b", re.IGNORECASE)
TOKEN = re.compile(r'\s*("(?:[^"]|"")*"|[A-Za-z_][A-Za-z0-9_$]*)')


@dataclass
class Hallazgo:
    linea: int
    detalle: str
    donde: str  # «sentencia», «bloque do», «cuerpo de función», «literal ejecutado»…
    frena: bool


@dataclass
class Revision:
    archivo: str
    hallazgos: list[Hallazgo] = field(default_factory=list)
    motivo: str | None = None

    @property
    def frenan(self) -> list[Hallazgo]:
        return [h for h in self.hallazgos if h.frena]


def _enmascarar(sql: str):
    """Devuelve (texto, literales, dolares) con el mismo largo que `sql`.

    En `texto` los comentarios y el contenido de los literales quedan como espacios (los saltos de línea se conservan,
    así las posiciones y las líneas no se mueven). `literales` = [(inicio, contenido)] de cada '…'; `dolares` =
    [(inicio_del_contenido, contenido)] de cada $tag$…$tag$."""
    n = len(sql)
    out = list(sql)
    literales, dolares = [], []

    def tapar(a, b):
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "

    i = 0
    while i < n:
        c = sql[i]
        if c == "-" and sql.startswith("--", i):
            fin = sql.find("\n", i)
            fin = n if fin == -1 else fin
            tapar(i, fin)
            i = fin
        elif c == "/" and sql.startswith("/*", i):
            prof, j = 1, i + 2
            while j < n and prof:
                if sql.startswith("/*", j):
                    prof, j = prof + 1, j + 2
                elif sql.startswith("*/", j):
                    prof, j = prof - 1, j + 2
                else:
                    j += 1
            tapar(i, j)
            i = j
        elif c == "'":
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
            literales.append((i + 1, sql[i + 1 : j].replace("''", "'")))
            tapar(i + 1, j)
            i = j + 1
        elif c == '"':
            j = i + 1
            while j < n:
                if sql[j] == '"':
                    if j + 1 < n and sql[j + 1] == '"':
                        j += 2
                        continue
                    break
                j += 1
            # Un identificador entre comillas queda como "xxxx": cuenta como nombre (`drop "monto"`) y su texto
            # (`as "drop"`) no se confunde con una palabra clave.
            for k in range(i + 1, min(j, n)):
                out[k] = "x"
            i = j + 1
        elif c == "$":
            m = re.match(r"\$([A-Za-z_][A-Za-z0-9_]*)?\$", sql[i:])
            antes = sql[i - 1] if i > 0 else " "
            if m and not (antes.isalnum() or antes == "_"):
                etiqueta = m.group(0)
                ini = i + len(etiqueta)
                fin = sql.find(etiqueta, ini)
                fin_contenido = n if fin == -1 else fin
                dolares.append((ini, sql[ini:fin_contenido]))
                tapar(ini, fin_contenido)
                i = n if fin == -1 else fin + len(etiqueta)
            else:
                i += 1
        else:
            i += 1
    return "".join(out), literales, dolares


def _sentencia(texto: str, pos: int) -> tuple[str, str]:
    """(lo anterior a `pos` dentro de su sentencia, el resto de la sentencia desde `pos`), en el texto enmascarado."""
    ini = texto.rfind(";", 0, pos) + 1
    fin = texto.find(";", pos)
    return texto[ini:pos], texto[pos : (len(texto) if fin == -1 else fin)]


def _tokens(texto: str, pos: int, cuantos: int) -> list[str]:
    out = []
    while len(out) < cuantos:
        m = TOKEN.match(texto, pos)
        if not m:
            break
        out.append(m.group(1).lower())
        pos = m.end()
    return out


def _buscar(texto: str, sql: str, base: int, donde: str, out: list[Hallazgo]):
    """Busca en `texto` (ya enmascarado) y anota con la línea del archivo completo (`base` = offset en `sql`)."""
    def anotar(pos, detalle, frena):
        out.append(Hallazgo(_linea(sql, base + pos), detalle, donde, frena))

    for m in re.finditer(r"\bdrop\b", texto, re.IGNORECASE):
        antes, resto = _sentencia(texto, m.start())
        # `create temp table … on commit drop`: se borra al terminar la transacción, no es un DROP.
        if re.search(r"\bon\s+commit\s*$", antes, re.IGNORECASE):
            continue
        toks = _tokens(texto, m.end(), 4)
        objeto = toks[0] if toks else ""
        if objeto == "if":  # drop if exists <col> (ALTER TABLE, COLUMN opcional)
            objeto = toks[2] if len(toks) > 2 and toks[2] in CON_DATOS | SIN_DATOS else "column"
        cascada = re.search(r"\bcascade\b", resto, re.IGNORECASE) is not None
        if objeto in SIN_DATOS:
            nombre = "NOT NULL" if objeto == "not" else objeto.upper()
            if cascada:
                anotar(m.start(), f"DROP {nombre} … CASCADE (puede llevarse columnas o tablas que dependen)", True)
            else:
                anotar(m.start(), f"DROP {nombre} (sin datos propios)", False)
        elif objeto in CON_DATOS:
            nombre = "MATERIALIZED VIEW" if objeto == "materialized" else objeto.upper()
            anotar(m.start(), f"DROP {nombre} (se lleva datos)" + (" con CASCADE" if cascada else ""), True)
        else:
            # Sin palabra clave conocida: en un ALTER TABLE es una columna (`drop "monto"`, COLUMN es opcional).
            es_alter = re.search(r"\balter\s+(table|foreign\s+table)\b", antes, re.IGNORECASE) is not None
            que = "COLUMN" if es_alter else f"«{objeto or '?'}»"
            anotar(m.start(), f"DROP {que} (se lleva datos)", True)

    for m in re.finditer(r"\bdelete\s+from\b|\bthen\s+delete\b", texto, re.IGNORECASE):
        anotar(m.start(), "DELETE (se lleva datos)", True)

    # `truncate` seguido de coma, `on` u `or` es un privilegio (`revoke delete, truncate, …`) o el evento de un trigger
    # (`before truncate on …`, `insert or truncate`), no un TRUNCATE.
    for m in re.finditer(r"\btruncate\b(?!\s*(?:,|on\b|or\b))", texto, re.IGNORECASE):
        anotar(m.start(), "TRUNCATE (se lleva datos)", True)

    # Solo al reporte: pisan valores de todas las filas.
    for m in re.finditer(r'\bupdate\s+(?:only\s+)?(?:"(?:[^"]|"")*"|[\w.]+)(?:\s+(?:as\s+)?\w+)?\s+set\b', texto,
                         re.IGNORECASE):
        _, resto = _sentencia(texto, m.start())
        if not re.search(r"\bwhere\b", resto, re.IGNORECASE):
            anotar(m.start(), "UPDATE … SET sin WHERE (pisa valores de todas las filas)", False)
    for m in re.finditer(r"\btype\b[^;]*?\busing\b", texto, re.IGNORECASE):
        antes, _ = _sentencia(texto, m.start())
        if re.search(r"\balter\s+table\b", antes, re.IGNORECASE):
            anotar(m.start(), "ALTER … TYPE … USING (pisa valores de todas las filas)", False)


def _linea(texto: str, pos: int) -> int:
    return texto.count("\n", 0, pos) + 1


def _analizar(fragmento: str, sql: str, base: int, donde: str, out: list[Hallazgo], profundidad: int = 0):
    texto, literales, dolares = _enmascarar(fragmento)
    _buscar(texto, sql, base, donde, out)
    if profundidad > 5:
        return
    for ini, contenido in dolares:
        antes, _ = _sentencia(texto, ini)
        if re.match(r"^\s*do\b", antes, re.IGNORECASE):
            sub = "bloque do"
        elif re.search(r"\b(function|procedure)\b", antes, re.IGNORECASE):
            sub = "cuerpo de función"
        elif EJECUTA.search(antes):
            sub = "literal ejecutado"
        else:
            continue  # un literal con $ que no se ejecuta (`comment on … is $$…$$`), como uno con comillas
        _analizar(contenido, sql, base + ini, sub, out, profundidad + 1)
    for ini, contenido in literales:
        antes, _ = _sentencia(texto, ini)
        if EJECUTA.search(antes):
            _analizar(contenido, sql, base + ini, "literal ejecutado", out, profundidad + 1)


def revisar(ruta: str) -> Revision:
    with open(ruta, encoding="utf-8") as f:
        sql = f.read()
    rev = Revision(os.path.basename(ruta))
    m = MARCA.search(sql)
    if m:
        rev.motivo = m.group(1).strip()
    _analizar(sql, sql, 0, "sentencia", rev.hallazgos)
    rev.hallazgos.sort(key=lambda h: h.linea)
    return rev


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--aprobar-todas", action="store_true")
    p.add_argument("--resumen", help="archivo Markdown donde agregar el reporte (p. ej. $GITHUB_STEP_SUMMARY)")
    p.add_argument("migraciones", nargs="*")
    args = p.parse_args(argv)

    revisiones = [revisar(r) for r in args.migraciones]
    frenadas = [r for r in revisiones if r.frenan and not r.motivo and not args.aprobar_todas]

    lineas = ["### Migraciones que borran datos", ""]
    if not revisiones:
        lineas.append("No hay migraciones para revisar.")
    for r in revisiones:
        if not r.hallazgos:
            lineas.append(f"- `{r.archivo}`: nada que borre o pise datos.")
            continue
        if not r.frenan:
            estado = "no frena (solo se lista)"
        elif r.motivo:
            estado = f"frena, aprobada con la marca: {r.motivo}"
        elif args.aprobar_todas:
            estado = "frena, aprobada con `aprobar_destructivas` (disparo manual)"
        else:
            estado = "**FRENA, SIN APROBAR**"
        lineas.append(f"- `{r.archivo}`: {len(r.frenan)} que borran datos, {len(r.hallazgos) - len(r.frenan)} solo listadas; {estado}")
        mostrar = r.frenan + [h for h in r.hallazgos if not h.frena]
        for h in mostrar[:15]:
            marca = "frena" if h.frena else "lista"
            lineas.append(f"  - línea {h.linea} ({marca}): {h.detalle}, en {h.donde}")
        if len(mostrar) > 15:
            lineas.append(f"  - … y {len(mostrar) - 15} más")
    if frenadas:
        lineas += [
            "",
            f"**Deploy frenado**: {len(frenadas)} migración(es) que borran datos sin aprobar. Revisá cada una y, si no se",
            "pierde nada que importe, agregale la línea `-- deploy: destructiva aprobada: <motivo>` en un PR (o volvé a",
            "disparar el deploy a mano con `aprobar_destructivas`). Mirá antes el respaldo (docs/releases.md § «Respaldo»).",
        ]
    reporte = "\n".join(lineas) + "\n"
    print(reporte)
    if args.resumen:
        with open(args.resumen, "a", encoding="utf-8") as f:
            f.write(reporte)
    for r in frenadas:
        print(f"::error file=supabase/migrations/{r.archivo}::Migración que borra datos sin la marca «-- deploy: destructiva aprobada: <motivo>»")
    return 1 if frenadas else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
