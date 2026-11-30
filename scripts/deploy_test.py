#!/usr/bin/env python3
"""Pruebas de los dos scripts del deploy de producción (scripts/deploy-*.py). Sin base ni red.

  python3 -I scripts/deploy_test.py        (lo corre scripts/check-deploy.sh, y este en CI)

Las salidas del CLI de abajo son copia de las reales de `supabase` 2.116.0 contra una base local
(`db push --dry-run` y `migration list --output-format json`), recortadas a pocas migraciones.
"""

from __future__ import annotations

import importlib.util
import io
import json
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

AQUI = os.path.dirname(os.path.abspath(__file__))


def _cargar(nombre: str, archivo: str):
    spec = importlib.util.spec_from_file_location(nombre, os.path.join(AQUI, archivo))
    mod = importlib.util.module_from_spec(spec)
    sys.modules[nombre] = mod  # dataclasses lo necesita
    spec.loader.exec_module(mod)
    return mod


plan = _cargar("deploy_plan", "deploy-plan-migraciones.py")
revisar = _cargar("deploy_revisar", "deploy-revisar-migraciones.py")

A = "20261124120000_0206_la_ubicacion_puede_llevar_un_nombre_opcional.sql"
B = "20261124130000_0207_las_preferencias_de_avisos_viajan_por_el_sync.sql"
C = "20261126100000_0209_los_coordinadores_de_la_campania_bajan_completos_en_cada_pull.sql"

CABEZA = (
    "DRY RUN: migrations will *not* be pushed to the database.\n"
    "Connecting to remote database...\n"
    'Skipping migration .gitkeep... (file name must match pattern "<timestamp>_name.sql")\n'
)


def _leer(ruta: str) -> str:
    with open(ruta, encoding="utf-8") as f:
        return f.read()


def _lista(*pares):
    return {"migrations": [{"local": l, "remote": r, "time": ""} for l, r in pares], "message": "Migrations listed"}


class Plan(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        for f in (A, B, C, ".gitkeep"):
            with open(os.path.join(self.dir, f), "w"):
                pass

    def test_pendientes_en_orden_y_rango(self):
        dry = CABEZA + f"Would push these migrations:\n • {B}\n • {C}\nFinished supabase db push.\n"
        lista = _lista((A[:14], A[:14]), (B[:14], ""), (C[:14], ""))
        pend, err = plan.planear(lista, dry, self.dir)
        self.assertEqual(err, [])
        self.assertEqual(pend, [B, C])
        self.assertEqual(plan.rango(pend), "0207 → 0209 (20261124130000 … 20261126100000), 2 migraciones")

    def test_al_dia_no_toca_la_base(self):
        dry = CABEZA + "Remote database is up to date.\n"
        pend, err = plan.planear(_lista((A[:14], A[:14]), (B[:14], B[:14]), (C[:14], C[:14])), dry, self.dir)
        self.assertEqual((pend, err), ([], []))
        self.assertEqual(plan.rango(pend), "ninguna (la base no se toca)")

    def test_base_vacia_aplica_todo(self):
        dry = CABEZA + f"Would push these migrations:\n • {A}\n • {B}\n • {C}\nFinished supabase db push.\n"
        pend, err = plan.planear(_lista((A[:14], ""), (B[:14], ""), (C[:14], "")), dry, self.dir)
        self.assertEqual((pend, err), ([A, B, C], []))

    def test_fuera_de_orden_frena(self):
        dry = CABEZA + (
            "Found local migration files to be inserted before the last migration on remote database.\n"
            "Rerun the command with --include-all flag to apply these migrations:\n"
            f"supabase/migrations/{A}\n"
        )
        pend, err = plan.planear(_lista((A[:14], ""), (B[:14], B[:14]), (C[:14], "")), dry, self.dir)
        self.assertTrue(any("anterior a la última aplicada" in e for e in err), err)

    def test_migracion_solo_en_el_destino_frena(self):
        dry = CABEZA + (
            "Remote migration versions not found in local migrations directory.\n\n"
            "supabase migration repair --status reverted 20261201000000\n"
        )
        lista = _lista((A[:14], A[:14]), (B[:14], B[:14]), (C[:14], C[:14]), ("", "20261201000000"))
        pend, err = plan.planear(lista, dry, self.dir)
        self.assertTrue(any("que este commit no tiene" in e for e in err), err)

    def test_dry_run_distinto_del_historial_frena(self):
        dry = CABEZA + f"Would push these migrations:\n • {C}\nFinished supabase db push.\n"
        pend, err = plan.planear(_lista((A[:14], A[:14]), (B[:14], ""), (C[:14], "")), dry, self.dir)
        self.assertTrue(any("no coinciden" in e for e in err), err)

    def test_salida_ilegible_frena(self):
        pend, err = plan.planear(_lista((A[:14], ""),), "Error: connection refused\n", self.dir)
        self.assertTrue(any("No entiendo" in e for e in err), err)

    def test_main_escribe_salida_y_github_output(self):
        lista = os.path.join(self.dir, "l.json")
        dry = os.path.join(self.dir, "d.txt")
        out = os.path.join(self.dir, "o.txt")
        gh = os.path.join(self.dir, "gh.txt")
        with open(lista, "w") as f:
            f.write("aviso del CLI antes del JSON\n" + json.dumps(_lista((A[:14], A[:14]), (B[:14], ""), (C[:14], ""))))
        with open(dry, "w") as f:
            f.write(CABEZA + f"Would push these migrations:\n • {B}\n • {C}\n")
        with redirect_stdout(io.StringIO()):
            rc = plan.main(["--lista", lista, "--dry-run", dry, "--migraciones", self.dir, "--salida", out, "--github-output", gh])
        self.assertEqual(rc, 0)
        self.assertEqual(_leer(out).split(), [os.path.join(self.dir, B), os.path.join(self.dir, C)])
        texto = _leer(gh)
        self.assertIn("pendientes=2\n", texto)
        self.assertIn(f"ultima={C}\n", texto)


class Revisar(unittest.TestCase):
    def _rev(self, sql: str):
        d = tempfile.mkdtemp()
        ruta = os.path.join(d, "20990101000000_9999_prueba.sql")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(sql)
        return revisar.revisar(ruta), ruta

    def tipos(self, sql: str):
        rev, _ = self._rev(sql)
        return [(h.tipo, h.donde) for h in rev.hallazgos]

    def test_sin_destructivas(self):
        self.assertEqual(self.tipos("create table t (id int references u on delete cascade);\nrevoke delete, truncate, references on t from anon;\n"), [])

    def test_drop_delete_truncate_y_alter_drop(self):
        sql = "drop function f(int);\nalter table t drop column c;\ndelete from t where x;\ntruncate t;\ntruncate table only u;\n"
        self.assertEqual([t for t, _ in self.tipos(sql)], ["DROP", "DROP", "DELETE", "TRUNCATE", "TRUNCATE"])

    def test_comentarios_y_cadenas_no_cuentan(self):
        sql = (
            "-- drop table t;\n/* delete from t; /* anidado: truncate t */ drop schema s; */\n"
            "comment on table t is 'drop table t; delete from t';\nselect E'it\\'s drop table';\n"
            'select 1 as "drop";\n'
        )
        self.assertEqual(self.tipos(sql), [])

    def test_trigger_de_truncate_y_on_commit_drop_no_cuentan(self):
        sql = (
            "create trigger x before truncate on t for each statement execute function f();\n"
            "create trigger y after insert or truncate on t for each statement execute function f();\n"
            "do $$ begin create temp table tmp on commit drop as select 1; end $$;\n"
        )
        self.assertEqual(self.tipos(sql), [])

    def test_cuerpo_de_funcion_cuenta_aparte(self):
        sql = "create or replace function f() returns void language sql as $f$ delete from t; $f$;\n"
        self.assertEqual(self.tipos(sql), [("DELETE", "cuerpo de función")])

    def test_bloque_do_cuenta_con_sus_literales(self):
        sql = "do $$\nbegin\n  -- drop table no\n  execute 'drop table ' || quote_ident('t');\nend\n$$;\n"
        self.assertEqual(self.tipos(sql), [("DROP", "bloque do")])

    def test_do_despues_de_una_funcion(self):
        sql = (
            "create function f() returns int language plpgsql as $$ begin return 1; end $$;\n"
            "do $x$ begin delete from t; end $x$;\n"
        )
        self.assertEqual(self.tipos(sql), [("DELETE", "bloque do")])

    def test_linea_del_hallazgo(self):
        rev, _ = self._rev("select 1;\n\n  drop policy p on t;\n")
        self.assertEqual(rev.hallazgos[0].linea, 3)

    def test_marca_aprueba_solo_su_archivo(self):
        aprobada, ruta_a = self._rev("-- deploy: destructiva aprobada: la columna estaba vacía en todos los ambientes\nalter table t drop column c;\n")
        _, ruta_b = self._rev("drop table t;\n")
        self.assertEqual(aprobada.motivo, "la columna estaba vacía en todos los ambientes")
        with redirect_stdout(io.StringIO()) as salida:
            rc = revisar.main([ruta_a, ruta_b])
        self.assertEqual(rc, 1)
        self.assertIn("SIN APROBAR", salida.getvalue())
        with redirect_stdout(io.StringIO()):
            self.assertEqual(revisar.main([ruta_a]), 0)

    def test_marca_sin_motivo_no_aprueba(self):
        rev, ruta = self._rev("-- deploy: destructiva aprobada:\ndrop table t;\n")
        self.assertIsNone(rev.motivo)
        with redirect_stdout(io.StringIO()):
            self.assertEqual(revisar.main([ruta]), 1)

    def test_aprobar_todas(self):
        _, ruta = self._rev("drop table t;\n")
        with redirect_stdout(io.StringIO()):
            self.assertEqual(revisar.main(["--aprobar-todas", ruta]), 0)

    def test_resumen_en_archivo(self):
        _, ruta = self._rev("truncate t;\n")
        resumen = os.path.join(tempfile.mkdtemp(), "resumen.md")
        with redirect_stdout(io.StringIO()):
            revisar.main(["--resumen", resumen, ruta])
        self.assertIn("Deploy frenado", _leer(resumen))

    def test_sin_migraciones(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(revisar.main([]), 0)


if __name__ == "__main__":
    unittest.main(verbosity=1)
