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

    def frenan(self, sql: str):
        """(detalle corto, dónde) de lo que FRENA."""
        rev, _ = self._rev(sql)
        return [(h.detalle.split(" (")[0], h.donde) for h in rev.hallazgos if h.frena]

    def listadas(self, sql: str):
        """Detalle corto de lo que solo se lista, sin frenar."""
        rev, _ = self._rev(sql)
        return [h.detalle.split(" (")[0] for h in rev.hallazgos if not h.frena]

    # --- Casos de la revisión de #322: con comentarios, saltos de línea o sin COLUMN, igual frenan.
    def test_rev_drop_comentario_salto_table(self):
        self.assertEqual(self.frenan("DROP -- se va la tabla vieja\n TABLE public.ventas_2025;\n"), [("DROP TABLE", "sentencia")])

    def test_rev_delete_comentario_salto_from(self):
        self.assertEqual(self.frenan("delete -- todas\nfrom public.ventas;\n"), [("DELETE", "sentencia")])

    def test_rev_alter_drop_comentario_de_bloque_column(self):
        self.assertEqual(self.frenan("ALTER TABLE ventas\n DROP /* ya no se usa */ COLUMN monto;\n"), [("DROP COLUMN", "sentencia")])

    def test_rev_alter_drop_sin_column_con_comillas(self):
        self.assertEqual(self.frenan('alter table public.ventas drop "monto";\n'), [("DROP COLUMN", "sentencia")])

    def test_rev_alter_drop_sin_column_ni_comillas_y_if_exists(self):
        sql = "alter table ventas drop monto;\nalter table ventas drop if exists total;\n"
        self.assertEqual(self.frenan(sql), [("DROP COLUMN", "sentencia"), ("DROP COLUMN", "sentencia")])

    def test_rev_merge_then_delete(self):
        sql = "merge into ventas v using x on v.id = x.id when matched then delete;\n"
        self.assertEqual(self.frenan(sql), [("DELETE", "sentencia")])

    def test_rev_cron_schedule_con_literal(self):
        sql = "select cron.schedule('j', '0 3 * * *', 'delete from ventas');\n"
        self.assertEqual(self.frenan(sql), [("DELETE", "literal ejecutado")])

    def test_rev_dblink_exec_y_cron_con_dolar(self):
        sql = (
            "select dblink_exec('c', 'truncate ventas');\n"
            "select cron.schedule('j', '* * * * *', $cmd$drop table x$cmd$);\n"
        )
        self.assertEqual(self.frenan(sql), [("TRUNCATE", "literal ejecutado"), ("DROP TABLE", "literal ejecutado")])

    def test_rev_mayusculas_tabs_y_truncate_only(self):
        sql = "DeLeTe\tFROM t;\nTRUNCATE ONLY t;\nTRUNCATE(t);\n"
        self.assertEqual([d for d, _ in self.frenan(sql)], ["DELETE", "TRUNCATE", "TRUNCATE"])

    # --- Decisión P3 (30/11): solo lo que borra datos frena; el resto se lista.
    def test_drop_sin_datos_solo_se_lista(self):
        sql = (
            "drop function f(int);\ndrop policy p on t;\ndrop trigger g on t;\ndrop index i;\n"
            "alter table t drop constraint c;\nalter table t alter column c drop not null;\n"
            "alter table t alter column c drop default;\ndrop view if exists v;\n"
        )
        self.assertEqual(self.frenan(sql), [])
        self.assertEqual(
            self.listadas(sql),
            ["DROP FUNCTION", "DROP POLICY", "DROP TRIGGER", "DROP INDEX", "DROP CONSTRAINT", "DROP NOT NULL",
             "DROP DEFAULT", "DROP VIEW"],
        )

    def test_drop_sin_datos_con_cascade_frena(self):
        sql = "drop function dbl(int) cascade;\nalter table t drop constraint c cascade;\n"
        self.assertEqual([d for d, _ in self.frenan(sql)], ["DROP FUNCTION … CASCADE", "DROP CONSTRAINT … CASCADE"])

    def test_drop_con_datos_frena(self):
        sql = (
            "drop table if exists t;\ndrop schema s cascade;\ndrop type e;\ndrop materialized view mv;\n"
            "alter type x drop attribute a;\ndrop sequence q;\n"
        )
        self.assertEqual(
            [d for d, _ in self.frenan(sql)],
            ["DROP TABLE", "DROP SCHEMA", "DROP TYPE", "DROP MATERIALIZED VIEW", "DROP ATTRIBUTE", "DROP SEQUENCE"],
        )

    def test_drop_desconocido_frena(self):
        self.assertEqual(len(self.frenan("drop cosa_rara x;\n")), 1)

    # --- Decisión rev #322 P1 (30/11): UPDATE sin WHERE y ALTER … TYPE … USING se listan, no frenan.
    def test_update_sin_where_y_type_using_se_listan(self):
        sql = (
            "update public.ventas set monto = 0;\n"
            "update ventas as v set monto = 0 where v.id = 1;\n"
            "alter table ventas alter column monto type numeric using monto::numeric;\n"
            "create table h (id int references u on update set null on delete cascade);\n"
            "insert into t values (1) on conflict (id) do update set a = excluded.a;\n"
        )
        self.assertEqual(self.frenan(sql), [])
        self.assertEqual(self.listadas(sql), ["UPDATE … SET sin WHERE", "ALTER … TYPE … USING"])

    # --- Falsos positivos que NO frenan.
    def test_sin_destructivas(self):
        sql = (
            "create table t (id int references u on delete cascade);\n"
            "revoke delete, truncate, references on t from anon;\ngrant delete on t to authenticated;\n"
            "create policy p on t for delete using (true);\n"
        )
        rev, _ = self._rev(sql)
        self.assertEqual(rev.hallazgos, [])

    def test_comentarios_cadenas_e_identificadores_no_cuentan(self):
        sql = (
            "-- drop table t;\n/* delete from t; /* anidado: truncate t */ drop schema s; */\n"
            "comment on table t is 'drop table t; delete from t';\nselect E'it\\'s drop table';\n"
            'select 1 as "drop", 2 as "delete from";\nselect \'truncate t\';\n'
            "comment on column t.c is $$se hace drop table en otra migración$$;\n"
        )
        rev, _ = self._rev(sql)
        self.assertEqual(self.frenan(sql), [])

    def test_trigger_de_truncate_y_on_commit_drop_no_cuentan(self):
        sql = (
            "create trigger x before truncate on t for each statement execute function f();\n"
            "create trigger y after insert or truncate on t for each statement execute function f();\n"
            "do $$ begin create temp table tmp on commit drop as select 1; end $$;\n"
        )
        rev, _ = self._rev(sql)
        self.assertEqual(rev.hallazgos, [])

    def test_raise_dentro_de_una_funcion_no_cuenta(self):
        sql = "create function f() returns void language plpgsql as $$ begin raise exception 'no hagas drop table'; end $$;\n"
        self.assertEqual(self.frenan(sql), [])

    # --- Cuerpos y bloques.
    def test_cuerpo_de_funcion_cuenta_aparte(self):
        sql = "create or replace function f() returns void language sql as $f$ delete from t; $f$;\n"
        self.assertEqual(self.frenan(sql), [("DELETE", "cuerpo de función")])

    def test_bloque_do_con_execute(self):
        sql = (
            "do $$\nbegin\n  -- drop table no\n  execute 'drop table ' || quote_ident('t');\n"
            "  execute format($f$drop table %I$f$, 'u');\nend\n$$;\n"
        )
        self.assertEqual(self.frenan(sql), [("DROP TABLE", "literal ejecutado"), ("DROP TABLE", "literal ejecutado")])

    def test_do_despues_de_una_funcion(self):
        sql = (
            "create function f() returns int language plpgsql as $$ begin return 1; end $$;\n"
            "do $x$ begin delete from t; end $x$;\n"
        )
        self.assertEqual(self.frenan(sql), [("DELETE", "bloque do")])

    def test_linea_del_hallazgo(self):
        rev, _ = self._rev("select 1;\n\n  drop -- c\n table t;\n")
        self.assertEqual(rev.hallazgos[0].linea, 3)

    def test_solo_listadas_no_frenan_el_deploy(self):
        _, ruta = self._rev("drop function f();\n")
        with redirect_stdout(io.StringIO()) as salida:
            self.assertEqual(revisar.main([ruta]), 0)
        self.assertIn("no frena", salida.getvalue())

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
