-- ============================================================================
-- Producción sin datos de la demo, en forma de SELECT (backend-supabase#345)
--
-- Es el MISMO chequeo de supabase/chequeos/produccion-sin-demo.sql (mismas marcas, mismos esquemas), pero como un único
-- SELECT: `supabase db query --read-only` (CLI 3.x) solo acepta SELECT/WITH/VALUES/TABLE/SHOW/EXPLAIN y rechaza el DO.
-- Lo corre `scripts/produccion-limpia.sh chequear` (a mano, con el CLI de la PC). release.yml sigue usando el DO (CLI 2.x,
-- que no tiene --read-only): el test supabase/tests/ops_produccion_sin_demo_test.sql comprueba que los dos dicen lo mismo.
--
-- SOLO LECTURA. Devuelve una fila con una columna, `resultado`:
--   · `SIN DATOS DE LA DEMO`                                          si no encontró nada;
--   · `PRODUCCION CON DATOS DE LA DEMO: public.pais (3 fila(s)), …`   (el mismo texto que el DO) si encontró algo.
-- ============================================================================
with marcas as (
  select '(5eed0000|dede0000|09990000)-0000-7000-|@example\.com'::text as re
),
tablas as (
  select ns.nspname as esquema, c.relname as tabla
    from pg_class c
    join pg_namespace ns on ns.oid = c.relnamespace
   where ns.nspname in ('public', 'sync', 'auditoria', 'ruteo', 'push', 'auth')
     and c.relkind in ('r', 'p')
     and not c.relispartition
),
conteos as (
  select t.esquema, t.tabla,
         (xpath('/row/c/text()', query_to_xml(
            format('select count(*) as c from %I.%I z__ where z__::text ~ %L', t.esquema, t.tabla, m.re), false, true, '')))[1]::text::bigint as con_marcas
    from tablas t cross join marcas m
)
select case
         when count(*) filter (where con_marcas > 0) = 0 then 'SIN DATOS DE LA DEMO'
         else 'PRODUCCION CON DATOS DE LA DEMO: '
              || string_agg(format('%s.%s (%s fila(s))', esquema, tabla, con_marcas), ', ' order by esquema, tabla)
                   filter (where con_marcas > 0)
       end as resultado
  from conteos;
