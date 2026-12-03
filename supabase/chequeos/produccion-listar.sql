-- ============================================================================
-- Qué tiene una base, para decidir qué es de producción y qué es de la demo (backend-supabase#345)
--
-- SOLO LECTURA: un único SELECT, no escribe nada. Se corre contra producción con el acceso que autorice Cristian:
--   scripts/produccion-limpia.sh listar
-- (o pegado en el SQL Editor del proyecto de producción). Devuelve una tabla, una fila por cosa que tiene algo:
--   · `tabla`   — cada tabla de la aplicación con filas: `filas`, cuántas llevan marcas de la demo (`con_marcas`, las mismas
--                 de supabase/chequeos/produccion-sin-demo.sql) y lo que ocupa con índices (`bytes`);
--   · `bucket`  — cada bucket de Storage: cantidad de archivos y bytes (`filas` = archivos, `con_marcas` = archivos con
--                 marcas en el nombre; un archivo de la demo normalmente no tiene ninguna: se clasifica por el nombre);
--   · `archivo` — los archivos de Storage agrupados por la carpeta de primer y segundo nivel (p. ej. paquetes/ciudad):
--                 qué tipo de mapa hay y cuánto ocupa cada uno;
--   · `base`    — el tamaño de toda la base (lo que cuenta Supabase para el disco de la base);
--   · `storage` — el total de Storage de este proyecto: junto con el de la demo es lo que mide la cuota de 1 GB del plan
--                 gratis de la organización (backend-supabase#68).
-- Los conteos son exactos (no estimados de pg_stat). Funciona con o sin Storage instalado.
-- ============================================================================
with marcas as (
  select '(5eed0000|dede0000|09990000)-0000-7000-|@example\.com'::text as re
),
tablas as (
  select ns.nspname as esquema, c.relname as tabla, c.oid as oid
    from pg_class c
    join pg_namespace ns on ns.oid = c.relnamespace
   where ns.nspname in ('public', 'sync', 'auditoria', 'ruteo', 'push', 'auth')
     and c.relkind in ('r', 'p')
     and not c.relispartition
),
conteos as (
  select t.esquema, t.tabla, t.oid,
         (xpath('/row/c/text()', query_to_xml(
            format('select count(*) as c from %I.%I', t.esquema, t.tabla), false, true, '')))[1]::text::bigint as filas,
         (xpath('/row/c/text()', query_to_xml(
            format('select count(*) as c from %I.%I z__ where z__::text ~ %L', t.esquema, t.tabla, m.re), false, true, '')))[1]::text::bigint as con_marcas
    from tablas t cross join marcas m
),
storage_buckets as (
  select (xpath('/row/b/text()', x))[1]::text as bucket,
         (xpath('/row/n/text()', x))[1]::text::bigint as archivos,
         (xpath('/row/s/text()', x))[1]::text::bigint as bytes,
         (xpath('/row/m/text()', x))[1]::text::bigint as con_marcas
    from unnest(xpath('/table/row', case when to_regclass('storage.objects') is null then null::xml else
         query_to_xml($q$
           select o.bucket_id as b, count(*) as n,
                  coalesce(sum((o.metadata->>'size')::bigint), 0) as s,
                  count(*) filter (where o.name ~ '(5eed0000|dede0000|09990000)-0000-7000-') as m
             from storage.objects o group by o.bucket_id
         $q$, false, false, '') end)) as x
),
storage_carpetas as (
  select (xpath('/row/b/text()', x))[1]::text as bucket,
         (xpath('/row/c/text()', x))[1]::text as carpeta,
         (xpath('/row/n/text()', x))[1]::text::bigint as archivos,
         (xpath('/row/s/text()', x))[1]::text::bigint as bytes
    from unnest(xpath('/table/row', case when to_regclass('storage.objects') is null then null::xml else
         query_to_xml($q$
           select o.bucket_id as b,
                  coalesce((string_to_array(o.name, '/'))[1], '') || coalesce('/' || (string_to_array(o.name, '/'))[2], '') as c,
                  count(*) as n, coalesce(sum((o.metadata->>'size')::bigint), 0) as s
             from storage.objects o group by 1, 2
         $q$, false, false, '') end)) as x
)
select 'tabla' as tipo, c.esquema || '.' || c.tabla as nombre, c.filas, c.con_marcas,
       pg_total_relation_size(c.oid) as bytes
  from conteos c
 where c.filas > 0
union all
select 'bucket', b.bucket, b.archivos, b.con_marcas, b.bytes from storage_buckets b
union all
select 'archivo', f.bucket || '/' || f.carpeta, f.archivos, 0, f.bytes from storage_carpetas f
union all
select 'base', current_database(), null, null, pg_database_size(current_database())
union all
select 'storage', 'total de Storage', coalesce(sum(b.archivos), 0), coalesce(sum(b.con_marcas), 0), coalesce(sum(b.bytes), 0)
  from storage_buckets b
order by 1, 5 desc nulls last, 2;
