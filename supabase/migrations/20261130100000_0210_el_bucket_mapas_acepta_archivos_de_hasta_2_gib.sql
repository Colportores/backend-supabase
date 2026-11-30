-- ============================================================================
-- 0210 · El bucket `mapas` acepta archivos de hasta 2 GiB (backend-supabase#68)
--
-- ## El caso
--
-- Lucía, en Tacuarembó, baja el mapa de todo su departamento en un solo archivo. Un departamento pesa cientos de MB
-- y todo Uruguay más: con el tope de 50 MiB del plan Free (0029) no entran.
--
-- Decisión de Cristian del 23/10, «Tope Pro» («Un archivo, hasta 2 GB»): cada mapa es un solo archivo, como los de
-- ciudad. Zona y ciudad siguen con tope de 50 MB; departamento y Uruguay, hasta 2 GB. El tope por nivel lo aplica el
-- publicador (tiles/src/politica.mjs, `MAX_BYTES_POR_NIVEL`, y `validar` del catálogo); el bucket es uno solo, así que
-- su `file_size_limit` es el más grande: 2 GiB (2 147 483 648 bytes), por encima de los 2 000 000 000 del publicador.
--
-- ## Orden con el plan Pro
--
-- El proyecto tiene además un límite global de archivo (en Free, 50 MB): mientras no se suba, Supabase rechaza el
-- archivo grande aunque el bucket lo acepte. Al pasar a Pro, Cristian sube ese límite en el panel de Supabase y RECIÉN
-- DESPUÉS se aplica esta migración: es lo que dice la decisión («Ese PR no se mergea hasta que Cristian avise que subió
-- el límite global en Pro»).
--
-- ## Qué hace y qué no
--
--   · Cambia solo `file_size_limit` del bucket `mapas`, si existe. No lo crea (lo crea la 0029, que sigue igual), no
--     toca `public` ni los tipos de archivo, y no agrega políticas sobre storage.objects (escribe solo service_role).
--   · Como la 0029, si la base no tiene las tablas de Storage (la base del job `migraciones` de CI, solo `db`) avisa y
--     sigue: ahí el bucket sale de `[storage.buckets.mapas]` de config.toml o de `asegurarBucket()`.
--   · La misma definición está en config.toml y en tiles/src/bucket.mjs; tiles/test/bucket.test.mjs comprueba que las
--     tres dicen lo mismo, y supabase/tests/0036_bucket_mapas_test.sql lo prueba contra un Storage de verdad.
--
-- No hay datos que migrar: los archivos ya publicados (todos de menos de 50 MB) siguen valiendo.
-- ============================================================================

do $mapas$
begin
  if to_regclass('storage.buckets') is null then
    raise notice '0210: no existe storage.buckets (la base no tiene el servicio Storage); no se cambia el bucket mapas desde esta migracion.';
    return;
  end if;

  update storage.buckets
     set file_size_limit = 2147483648 -- 2 GiB
   where id = 'mapas';
end
$mapas$;
