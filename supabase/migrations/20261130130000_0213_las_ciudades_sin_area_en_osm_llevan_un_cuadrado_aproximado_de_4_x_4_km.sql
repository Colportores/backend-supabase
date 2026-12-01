-- ============================================================================
-- 0213 · Las ciudades sin área en OpenStreetMap llevan un cuadrado aproximado de 4 x 4 km
--        (backend-supabase#327; HU-SYNC-010, HU-ADM-005; el arreglo de fondo con el plan Pro es #328)
--
-- Decisión de Cristian (30/11, «Sin área OSM», otra): «cuadrado aproximado… un 4x4 por ahora en producción también
-- (issue para arreglarlo con el Pro)». Pregunta: https://github.com/Colportores/backend-supabase/pull/319#issuecomment-7289870080
--
-- ## El caso
--
-- Un colportor trabaja en Mal Abrigo (o en otra de las 11 ciudades del catálogo de Uruguay que OpenStreetMap no
-- delimita: Balneario Solís, Estanzuela, Guazú-Virá, Hipódromo, Las Toscas de Caraguatá, Las Violetas, Mal Abrigo,
-- Minas de Narancio, Playa Linda, San Luis, Santa María) y no tiene mapa offline propio: hasta hoy esas ciudades no
-- tienen rectángulo (`ciudad.bbox_*` en NULL) y el publicador no les corta paquete («no se inventa un rectángulo»,
-- 0109). Por decisión de Cristian, hasta que el plan Pro permita el mapa del departamento sin partirlo (#328), cada
-- una lleva un rectángulo APROXIMADO de 4 x 4 km centrado en su `lat_centro`/`lon_centro`, y con él el publicador
-- les corta y publica su paquete como a cualquier otra ciudad.
--
-- ## Qué cambia
--
--   · public.ciudad.bbox_aproximado (boolean, not null, default false): el rectángulo de esta ciudad es un cuadrado
--     inventado (no el límite de OSM). Es lo que permite reconocerlo y reemplazarlo después: cuando se cargue el
--     límite real, el `UPDATE` de los cuatro `bbox_*` pone también `bbox_aproximado = false`. Un CHECK exige que
--     una ciudad aproximada tenga rectángulo. Baja en el pull con la ciudad (el pull manda todas las columnas de la
--     entidad); la app lo puede ignorar.
--   · public.dar_rectangulo_aproximado_a_ciudades_sin_limite(p_catalogo jsonb default null) -> integer: a cada ciudad
--     VIVA de Uruguay SIN rectángulo que el catálogo (por defecto, la lista embebida `catalogo_osm_uruguay()`) trae
--     SIN límite, y que casa con él por nombre y departamento normalizados (sin tildes ni mayúsculas), le pone el
--     cuadrado de 4 x 4 km y `bbox_aproximado = true`. Devuelve cuántas cambió. Idempotente: solo toca las que no
--     tienen rectángulo, así que una segunda corrida no cambia nada (ni sube ninguna `sync_version`). Nunca toca una
--     ciudad con rectángulo (ni la de OSM ni una cargada a mano), una dada de baja, una cargada a mano que no figura
--     en el catálogo ni una de otro país. Interna: solo `service_role`.
--   · public.cargar_catalogo_ciudades(): al final corre la función de arriba con el mismo catálogo, así las ciudades
--     sin límite que se carguen DESPUÉS (por ejemplo en producción, donde la 0109 corrió sin el país Uruguay y la
--     lista se carga más tarde) nacen con su cuadrado. Misma respuesta que antes y una clave más,
--     `rectangulos_aproximados` (cuántas recibieron el cuadrado). Todo lo demás de la función queda igual.
--   · Esta migración corre la función una vez: en la demo y en toda base que ya tenga las ciudades, las 11 reciben su
--     cuadrado. En una base sin el país Uruguay no hace nada.
--
-- ## El cuadrado
--
-- Centrado en `lat_centro`/`lon_centro` (el centro de OSM del pueblo), 2 km hacia cada lado: 2000 m / 111320 m por
-- grado de latitud; en longitud, esa misma distancia dividida por cos(latitud) para que sean 4 km también de
-- este a oeste. Seis decimales (~0,1 m). El centro cae adentro, así que cumple las restricciones de la 0031
-- (`ciudad_bbox_*_check`). El publicador lo alinea después a la grilla de teselas z12 como a cualquier rectángulo
-- (docs/mapas-tiles.md § El margen de la ciudad), por eso el mapa publicado es algo más grande que 4 x 4 km.
--
-- ## Los datos
--
-- Se preservan todos: solo se agrega una columna con valor por defecto constante (sin reescribir la tabla) y se
-- actualizan los cuatro `bbox_*` de ciudades que los tenían en NULL. El UPDATE pasa por el trigger de auditoría: sube
-- `sync_version` y las 11 llegan a los teléfonos por delta. Ninguna otra ciudad cambia.
--
-- ## Para otros repos
--
--   · Publicar los paquetes: `publicar --solo ciudades` (tiles.yml) corta y sube los 11 paquetes nuevos; el catálogo
--     del bucket los lista como a cualquier ciudad. Nada de código del publicador cambia.
--   · front-colportores-mobile: `ciudad` trae `bbox_aproximado` en el pull; la app lo puede ignorar.
--   · docs-organizacion: esquema-datos.md §ciudad (la columna), HU-SYNC-010 (issue aparte).
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. ciudad.bbox_aproximado
-- ----------------------------------------------------------------------------

alter table public.ciudad
  add column bbox_aproximado boolean not null default false;

alter table public.ciudad
  add constraint ciudad_bbox_aproximado_check check (not bbox_aproximado or bbox_oeste is not null);

comment on column public.ciudad.bbox_aproximado is
  'El rectángulo de la ciudad es un cuadrado aproximado de 4 x 4 km centrado en su centro, no el límite de OSM '
  '(0213, backend-supabase#327; decisión de Cristian del 30/11, hasta el arreglo con el plan Pro, #328). Sirve para '
  'reconocerlo y reemplazarlo: al cargar el límite real se actualizan los cuatro bbox_* y esta columna vuelve a false. '
  'Exige que haya rectángulo. Baja en el pull con la ciudad.';

-- ----------------------------------------------------------------------------
-- 2. El cuadrado de las ciudades que OSM no delimita
-- ----------------------------------------------------------------------------

create function public.dar_rectangulo_aproximado_a_ciudades_sin_limite(p_catalogo jsonb default null)
returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_catalogo jsonb := coalesce(p_catalogo, public.catalogo_osm_uruguay());
  v_pais     uuid;
  v_cambiadas integer;
begin
  select p.id
    into v_pais
    from public.pais p
   where p.iso_code = 'UY'
     and p.deleted_at is null;

  if v_pais is null then
    return 0;
  end if;

  with cambios as (
    update public.ciudad c
       set bbox_oeste      = round((c.lon_centro - (2000.0 / 111320.0) / cos(radians(c.lat_centro)))::numeric, 6),
           bbox_sur        = round((c.lat_centro - 2000.0 / 111320.0)::numeric, 6),
           bbox_este       = round((c.lon_centro + (2000.0 / 111320.0) / cos(radians(c.lat_centro)))::numeric, 6),
           bbox_norte      = round((c.lat_centro + 2000.0 / 111320.0)::numeric, 6),
           bbox_aproximado = true
     where c.pais_id = v_pais
       and c.deleted_at is null
       and c.bbox_oeste is null
       and exists (select 1
                     from public.filas_del_catalogo(v_catalogo) l
                    where l.nombre_n = public.normalizar_busqueda(c.nombre)
                      and l.departamento_n = public.normalizar_busqueda(c.departamento)
                      and l.oeste is null)
    returning c.id
  )
  select count(*) into v_cambiadas from cambios;

  return v_cambiadas;
end;
$$;

comment on function public.dar_rectangulo_aproximado_a_ciudades_sin_limite(jsonb) is
  'A cada ciudad viva de Uruguay sin rectángulo que el catálogo de OpenStreetMap trae sin límite (casa por nombre y '
  'departamento normalizados) le pone un cuadrado aproximado de 4 x 4 km centrado en su centro y bbox_aproximado = true '
  '(0213, backend-supabase#327). No toca las que ya tienen rectángulo, las dadas de baja ni las que no figuran. '
  'Idempotente. Devuelve cuántas cambió. Solo service_role.';

revoke all on function public.dar_rectangulo_aproximado_a_ciudades_sin_limite(jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.dar_rectangulo_aproximado_a_ciudades_sin_limite(jsonb) to service_role;

-- ----------------------------------------------------------------------------
-- 3. La carga del catálogo también las cubre (cuerpo de la 0109 + el cuadrado al final)
-- ----------------------------------------------------------------------------

create or replace function public.cargar_catalogo_ciudades(p_catalogo jsonb default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_catalogo     jsonb := coalesce(p_catalogo, public.catalogo_osm_uruguay());
  v_pais         uuid;
  v_emparejadas  integer;
  v_actualizadas integer;
  v_insertadas   integer;
  v_aproximadas  integer;
  v_sin_pareja   jsonb;
  v_cantidad     integer;
  v_primeras     text;
begin
  select p.id
    into v_pais
    from public.pais p
   where p.iso_code = 'UY'
     and p.deleted_at is null;

  if v_pais is null then
    raise notice 'cargar_catalogo_ciudades: la base no tiene el país Uruguay (public.pais, iso_code UY): no se cargó ninguna ciudad. Cargá el país (docs/guia-carga-manual.md § 1) y corré: select public.cargar_catalogo_ciudades();';
    return jsonb_build_object('pais', false, 'emparejadas', 0, 'actualizadas', 0, 'insertadas', 0, 'sin_pareja', '[]'::jsonb);
  end if;

  -- Cuántas de la lista ya estaban (vivas o dadas de baja).
  select count(*)
    into v_emparejadas
    from public.filas_del_catalogo(v_catalogo) l
   where exists (select 1
                   from public.ciudad c
                  where c.pais_id = v_pais
                    and public.normalizar_busqueda(c.nombre) = l.nombre_n
                    and public.normalizar_busqueda(c.departamento) = l.departamento_n);

  -- Las vivas que casan: origen OSM, el departamento escrito como en la lista y, si no tenían rectángulo y el de OSM
  -- contiene a su centro, ese. Solo se toca la fila que cambia algo (una segunda corrida no sube ninguna versión).
  with candidatas as (
    select c.id, c.origen, c.departamento as departamento_actual, l.departamento, l.oeste, l.sur, l.este, l.norte,
           (c.bbox_oeste is null and l.oeste is not null
            and c.lon_centro between l.oeste and l.este and c.lat_centro between l.sur and l.norte) as pone_rectangulo
      from public.ciudad c
      join public.filas_del_catalogo(v_catalogo) l
        on public.normalizar_busqueda(c.nombre) = l.nombre_n
       and public.normalizar_busqueda(c.departamento) = l.departamento_n
     where c.pais_id = v_pais
       and c.deleted_at is null
  ),
  cambios as (
    update public.ciudad c
       set origen       = 'OSM',
           departamento = k.departamento,
           bbox_oeste   = case when k.pone_rectangulo then k.oeste  else c.bbox_oeste end,
           bbox_sur     = case when k.pone_rectangulo then k.sur    else c.bbox_sur end,
           bbox_este    = case when k.pone_rectangulo then k.este   else c.bbox_este end,
           bbox_norte   = case when k.pone_rectangulo then k.norte  else c.bbox_norte end
      from candidatas k
     where c.id = k.id
       and (k.origen is distinct from 'OSM'
            or k.departamento_actual is distinct from k.departamento
            or k.pone_rectangulo)
    returning c.id
  )
  select count(*) into v_actualizadas from cambios;

  -- Las que faltan.
  with nuevas as (
    insert into public.ciudad (nombre, departamento, pais_id, lat_centro, lon_centro,
                               bbox_oeste, bbox_sur, bbox_este, bbox_norte, origen)
    select l.nombre, l.departamento, v_pais, l.lat, l.lon, l.oeste, l.sur, l.este, l.norte, 'OSM'
      from public.filas_del_catalogo(v_catalogo) l
     where not exists (select 1
                         from public.ciudad c
                        where c.pais_id = v_pais
                          and public.normalizar_busqueda(c.nombre) = l.nombre_n
                          and public.normalizar_busqueda(c.departamento) = l.departamento_n)
    returning id
  )
  select count(*) into v_insertadas from nuevas;

  -- Las que OSM no delimita (0213): el cuadrado aproximado de 4 x 4 km, marcado como tal.
  v_aproximadas := public.dar_rectangulo_aproximado_a_ciudades_sin_limite(v_catalogo);

  -- Las que ya estaban y no casan: se avisan, no se tocan.
  select coalesce(jsonb_agg(jsonb_build_object('ciudad_id', c.id, 'nombre', c.nombre, 'departamento', c.departamento)
                            order by public.normalizar_busqueda(c.nombre), c.id), '[]'::jsonb)
    into v_sin_pareja
    from public.ciudad c
   where c.pais_id = v_pais
     and c.deleted_at is null
     and not exists (select 1
                       from public.filas_del_catalogo(v_catalogo) l
                      where l.nombre_n = public.normalizar_busqueda(c.nombre)
                        and l.departamento_n = public.normalizar_busqueda(c.departamento));

  v_cantidad := jsonb_array_length(v_sin_pareja);
  if v_cantidad > 0 then
    select string_agg(format('%s (%s)', t.e ->> 'nombre', coalesce(t.e ->> 'departamento', 'sin departamento')), ', ')
      into v_primeras
      from (select j.e from jsonb_array_elements(v_sin_pareja) as j(e) limit 20) t;
    raise notice 'cargar_catalogo_ciudades: % ciudades que ya estaban no figuran en la lista de OpenStreetMap (con ese nombre y departamento); no se borraron ni se tocaron: %',
      v_cantidad, v_primeras || case when v_cantidad > 20 then ' ... (la lista entera está en la respuesta, «sin_pareja»)' else '' end;
  end if;

  return jsonb_build_object('pais', true, 'emparejadas', v_emparejadas, 'actualizadas', v_actualizadas,
                            'insertadas', v_insertadas, 'rectangulos_aproximados', v_aproximadas,
                            'sin_pareja', v_sin_pareja);
end;
$$;

comment on function public.cargar_catalogo_ciudades(jsonb) is
  'Carga el catálogo de Uruguay de OpenStreetMap en public.ciudad sin borrar ni duplicar (0109, backend-supabase#139). '
  'Empareja por nombre y departamento normalizados (también con las dadas de baja); las que casan quedan origen OSM; '
  'las que faltan se agregan; las que ya estaban y no casan se avisan en `sin_pareja` y no se tocan; las que OSM no '
  'delimita reciben un cuadrado aproximado de 4 x 4 km con bbox_aproximado = true (0213, #327). Idempotente. '
  'Sin país UY no carga nada y avisa. Solo service_role. Devuelve {pais, emparejadas, actualizadas, insertadas, '
  'rectangulos_aproximados, sin_pareja}.';

-- ----------------------------------------------------------------------------
-- 4. Las 11 de hoy
-- ----------------------------------------------------------------------------

select public.dar_rectangulo_aproximado_a_ciudades_sin_limite();
