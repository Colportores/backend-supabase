-- ============================================================================
-- Producción sin datos de la demo (backend-supabase#345)
--
-- Decisión de Cristian (03/12): «son dos bases de datos distintas, la de producción no debería de tener los datos
-- de la demo, debería de estar limpia limpia sin datos».
--
-- SOLO LECTURA: no escribe nada. Falla (excepción PD001) si encuentra algo de la demo; si no, termina sin salida.
-- No es una migración ni una operación de datos: nadie lo aplica con `db push`. Lo corre:
--   · release.yml, en cada despliegue a producción, como último paso: si una migración o una carga trajo datos de
--     la demo, el despliegue queda en rojo y dice en qué tabla (docs/releases.md § «Producción sin datos de la demo»);
--   · scripts/produccion-limpia.sh chequear, a mano contra producción (con el acceso de Cristian);
--   · supabase/tests/ops_produccion_sin_demo_test.sql, contra la base con las migraciones y con filas de la demo.
--
-- Cómo reconoce lo que es de la demo (las cargas de supabase/seed-demo/ y supabase/seed.sql son FICTICIAS y llevan marcas):
--   · ids con el prefijo 5eed0000-0000-7000- (demo-datos, demo-volumen, demo-listas y las tandas de colportores),
--     dede0000-0000-7000- (catálogo y actividad de la demo de Libertador San Martín) o 09990000-0000-7000- (supabase/seed.sql);
--   · correos @example.com (todos los usuarios de la demo: demo.<nombre>.<apellido>@example.com y coordinador.demo, etc.).
--   Se mira el texto de CADA fila (`fila::text`), así que también encuentra una clave foránea, un campo jsonb o un
--   registro de auditoría o de sync que nombre una fila de la demo.
--
-- Qué NO puede ver: filas de la demo sin ninguna marca (un movimiento de stock sin id fijo cuelga de un pedido o de una
-- entrega marcados, así que aparece igual) y archivos de los buckets (no hay marca en un archivo: supabase/chequeos/produccion-listar.sql
-- los lista para clasificarlos a mano).
-- ============================================================================
do $chequeo$
declare
  c_marcas constant text := '(5eed0000|dede0000|09990000)-0000-7000-|@example\.com';
  -- Los esquemas de la aplicación. Los de Supabase (storage, realtime, vault…) no llevan datos de la aplicación.
  c_esquemas constant text[] := array['public', 'sync', 'auditoria', 'ruteo', 'push', 'auth'];
  t record;
  n bigint;
  v_hallazgos text[] := '{}';
begin
  for t in
    select ns.nspname as esquema, c.relname as tabla
      from pg_class c
      join pg_namespace ns on ns.oid = c.relnamespace
     where ns.nspname = any (c_esquemas)
       and c.relkind in ('r', 'p')
       and not c.relispartition
     order by ns.nspname, c.relname
  loop
    execute format('select count(*) from %I.%I z__ where z__::text ~ %L', t.esquema, t.tabla, c_marcas) into n;
    if n > 0 then
      v_hallazgos := v_hallazgos || format('%s.%s (%s fila(s))', t.esquema, t.tabla, n);
    end if;
  end loop;

  if cardinality(v_hallazgos) > 0 then
    raise exception 'PRODUCCION CON DATOS DE LA DEMO: %', array_to_string(v_hallazgos, ', ')
      using errcode = 'PD001',
            hint = 'Producción tiene que estar limpia (backend-supabase#345). Listá qué hay con scripts/produccion-limpia.sh listar y sacá lo de la demo antes de seguir.';
  end if;
end
$chequeo$;
