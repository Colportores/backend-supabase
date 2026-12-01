-- pgTAP · las ciudades que OpenStreetMap no delimita llevan un cuadrado aproximado de 4 x 4 km
-- (migración 0213, backend-supabase#327; decisión de Cristian del 30/11, «Sin área OSM», hasta el arreglo con Pro, #328)
--
-- La columna ciudad.bbox_aproximado y su CHECK; dar_rectangulo_aproximado_a_ciudades_sin_limite() con el catálogo
-- real (solo las ciudades vivas de Uruguay, sin rectángulo y sin límite en OSM; ninguna otra cambia: ni las que ya
-- tienen rectángulo, ni las dadas de baja, ni las que no figuran, ni las de otro país), el tamaño y el centro del
-- cuadrado, que sea idempotente; que cargar_catalogo_ciudades() también las cubre; y los privilegios.
-- Que la migración misma le ponga el cuadrado a las 11 sobre datos de antes: supabase/tests_migracion/0213_ok.
begin;
select * from no_plan();

create or replace function pg_temp.u(p_sufijo text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000213' || p_sufijo)::uuid
$$;

create or replace function pg_temp.actuar_como_authenticated() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', pg_temp.u('9a'), 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pg_temp.u('9a')::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('role', 'authenticated', true);
end $$;

create or replace function pg_temp.actuar_como_servidor() returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
end $$;

-- ============================================================================
-- 1. La columna
-- ============================================================================

select has_column('public', 'ciudad', 'bbox_aproximado', 'ciudad tiene bbox_aproximado');
select col_type_is('public', 'ciudad', 'bbox_aproximado', 'boolean', 'es un boolean');
select col_not_null('public', 'ciudad', 'bbox_aproximado', 'obligatorio');
select col_default_is('public', 'ciudad', 'bbox_aproximado', 'false', 'false si nadie dice otra cosa: un rectángulo cargado a mano o de OSM no es aproximado');
select ok(col_description('public.ciudad'::regclass, (select attnum from pg_attribute
                                                      where attrelid = 'public.ciudad'::regclass and attname = 'bbox_aproximado')) is not null,
          'y tiene su comentario');

-- La lista real trae exactamente 11 ciudades sin límite en OSM (las del issue).
select is((select count(*)::int from public.filas_del_catalogo(public.catalogo_osm_uruguay()) where oeste is null), 11,
          'el catálogo real trae 11 ciudades sin límite en OSM');

-- ============================================================================
-- 2. Los datos de la prueba
-- ============================================================================
--   c1 Mal Abrigo / San José, sin rectángulo                                -> recibe el cuadrado
--   c2 «Balnerario Solís» / maldonado (como la escribe OSM; sin tildes ni mayúsculas) -> lo recibe
--   c3 Las Toscas de Caraguatá / Tacuarembó, sin rectángulo                 -> lo recibe
--   c4 Montevideo, con su rectángulo (0031)                                 -> intacta
--   c5 Pueblo Aparte / Rivera, cargada a mano, no figura en el catálogo     -> intacta, sin rectángulo
--   c6 San Luis / San José, DADA DE BAJA, sin rectángulo                    -> intacta
--   c7 Mal Abrigo / San José pero de CHILE, sin rectángulo                  -> intacta (otro país)
--   c8 Salto, sin rectángulo, pero OSM sí trae su límite                    -> intacta (eso es de la carga, no del cuadrado)
--   c9 Hipódromo / Maldonado con un rectángulo cargado A MANO               -> intacta: no se pisa lo que alguien cargó

insert into public.pais (id, nombre, iso_code) values
  (pg_temp.u('a1'), 'Uruguay', 'UY'),
  (pg_temp.u('a2'), 'Chile',   'CL');
insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro, bbox_oeste, bbox_sur, bbox_este, bbox_norte, deleted_at) values
  (pg_temp.u('c1'), 'Mal Abrigo', 'San José', pg_temp.u('a1'), -34.146399, -56.952873, null, null, null, null, null),
  (pg_temp.u('c2'), 'Balnerario Solís', 'maldonado', pg_temp.u('a1'), -34.792373, -55.383716, null, null, null, null, null),
  (pg_temp.u('c3'), 'Las Toscas de Caraguatá', 'Tacuarembó', pg_temp.u('a1'), -32.185046, -55.008905, null, null, null, null, null),
  (pg_temp.u('c4'), 'Montevideo', 'Montevideo', pg_temp.u('a1'), -34.9011, -56.1645, -56.433, -34.945, -55.948, -34.701, null),
  (pg_temp.u('c5'), 'Pueblo Aparte', 'Rivera', pg_temp.u('a1'), -30.9, -55.54, null, null, null, null, null),
  (pg_temp.u('c6'), 'San Luis', 'San José', pg_temp.u('a1'), -34.729326, -56.460333, null, null, null, null, '2026-05-01 10:00:00+00'),
  (pg_temp.u('c7'), 'Mal Abrigo', 'San José', pg_temp.u('a2'), -34.146399, -56.952873, null, null, null, null, null),
  (pg_temp.u('c8'), 'Salto', 'Salto', pg_temp.u('a1'), -31.3833, -57.9667, null, null, null, null, null),
  (pg_temp.u('c9'), 'Hipódromo', 'Maldonado', pg_temp.u('a1'), -34.86152, -54.944825, -54.96, -34.87, -54.93, -34.85, null);


-- El CHECK: una ciudad aproximada tiene rectángulo.
select throws_ok(
  $$ update public.ciudad set bbox_aproximado = true where id = pg_temp.u('c5') $$,
  '23514', null, 'aproximada sin rectángulo: la base la rechaza (ciudad_bbox_aproximado_check)');
select lives_ok(
  $$ update public.ciudad set bbox_aproximado = true where id = pg_temp.u('c9') $$,
  'con rectángulo sí se puede marcar');
update public.ciudad set bbox_aproximado = false where id = pg_temp.u('c9');

create temporary table foto_ciudad on commit drop as select * from public.ciudad;
grant select on foto_ciudad to public;

select is((select count(*)::int from public.ciudad where bbox_aproximado), 0, 'antes de nada, ninguna ciudad es aproximada');

-- ============================================================================
-- 3. La función, con el catálogo real
-- ============================================================================

create temporary table corrida_1 on commit drop as
select public.dar_rectangulo_aproximado_a_ciudades_sin_limite() as n;
grant select on corrida_1 to public;

select is((select n from corrida_1), 3, 'cambió las 3 ciudades de la prueba que el catálogo trae sin límite');
select is((select array_agg(id order by id) from public.ciudad where bbox_aproximado),
          array[pg_temp.u('c1'), pg_temp.u('c2'), pg_temp.u('c3')], 'y solo esas quedaron marcadas como aproximadas');
select is((select count(*)::int from public.ciudad where id in (pg_temp.u('c1'), pg_temp.u('c2'), pg_temp.u('c3'))
              and bbox_oeste is not null and bbox_sur is not null and bbox_este is not null and bbox_norte is not null), 3,
          'las tres tienen sus cuatro valores');

-- Ninguna otra cambia: ni una columna, sync_version y xmin_w incluidos.
select is((select count(*)::int
             from public.ciudad c join foto_ciudad s using (id)
            where c.id in (pg_temp.u('c4'), pg_temp.u('c5'), pg_temp.u('c6'), pg_temp.u('c7'), pg_temp.u('c8'), pg_temp.u('c9'))
              and to_jsonb(c) is distinct from to_jsonb(s)), 0,
          'Montevideo, la manual, la dada de baja, la de Chile, Salto y la de rectángulo cargado a mano quedaron idénticas');
select is((select bbox_oeste is null from public.ciudad where id = pg_temp.u('c5')), true, 'la manual que no figura sigue sin rectángulo');
select is((select (bbox_oeste, bbox_sur, bbox_este, bbox_norte)::text from public.ciudad where id = pg_temp.u('c9')),
          '(-54.96,-34.87,-54.93,-34.85)', 'y el rectángulo cargado a mano no se pisó');
select is((select bbox_aproximado from public.ciudad where id = pg_temp.u('c9')), false, 'ni se marcó como aproximado');

-- El cuadrado: 4 x 4 km y centrado.
select is((select count(*)::int
             from public.ciudad c
            where c.bbox_aproximado
              and abs((c.bbox_norte - c.bbox_sur) * 111320 - 4000) < 2
              and abs((c.bbox_este - c.bbox_oeste) * 111320 * cos(radians(c.lat_centro)) - 4000) < 2), 3,
          'cada cuadrado mide 4 x 4 km (norte-sur y este-oeste, con la longitud corregida por la latitud)');
select is((select count(*)::int
             from public.ciudad c
            where c.bbox_aproximado
              and abs((c.bbox_oeste + c.bbox_este) / 2 - c.lon_centro) < 0.000002
              and abs((c.bbox_sur + c.bbox_norte) / 2 - c.lat_centro) < 0.000002), 3,
          'y está centrado en el centro de la ciudad');
select is((select (bbox_oeste, bbox_sur, bbox_este, bbox_norte)::text from public.ciudad where id = pg_temp.u('c1')),
          '(-56.974582,-34.164365,-56.931164,-34.128433)', 'Mal Abrigo: valores exactos (seis decimales)');

-- Llegan a los teléfonos por delta: sube la versión de las que cambian.
select is((select count(*)::int from public.ciudad c join foto_ciudad s using (id)
            where c.id in (pg_temp.u('c1'), pg_temp.u('c2'), pg_temp.u('c3')) and c.sync_version > s.sync_version), 3,
          'las tres suben su sync_version: bajan al teléfono con el pull');

-- Idempotente.
create temporary table foto_2 on commit drop as select * from public.ciudad;
grant select on foto_2 to public;
select is(public.dar_rectangulo_aproximado_a_ciudades_sin_limite(), 0, 'una segunda corrida no cambia nada');
select is((select count(*)::int from public.ciudad c join foto_2 s using (id) where to_jsonb(c) is distinct from to_jsonb(s)), 0,
          'ni una columna de ninguna ciudad, sync_version incluido');

-- Sin el país Uruguay, no hace nada.
update public.pais set deleted_at = now() where id = pg_temp.u('a1');
select is(public.dar_rectangulo_aproximado_a_ciudades_sin_limite(), 0, 'sin país Uruguay vivo no hace nada');
update public.pais set deleted_at = null where id = pg_temp.u('a1');

-- ============================================================================
-- 4. La carga del catálogo también las cubre
-- ============================================================================

create temporary table carga_1 on commit drop as select public.cargar_catalogo_ciudades() as r;
grant select on carga_1 to public;

select ok((select r ? 'rectangulos_aproximados' from carga_1), 'la respuesta de la carga trae rectangulos_aproximados');
select is((select (r ->> 'rectangulos_aproximados')::int from carga_1), 6,
          'la carga dio el cuadrado a las 6 que faltaban (11 menos las 3 de antes, menos la dada de baja y la de rectángulo cargado a mano)');
select is((select count(*)::int from public.ciudad where pais_id = pg_temp.u('a1') and bbox_aproximado), 9,
          'en total quedaron 9 aproximadas en Uruguay (las 11 sin límite menos la dada de baja y la de rectángulo cargado a mano)');
select is((select count(*)::int
             from public.ciudad c join public.filas_del_catalogo(public.catalogo_osm_uruguay()) l
               on l.nombre_n = public.normalizar_busqueda(c.nombre) and l.departamento_n = public.normalizar_busqueda(c.departamento)
            where c.pais_id = pg_temp.u('a1') and c.deleted_at is null and l.oeste is null and c.bbox_oeste is null), 0,
          'ninguna ciudad viva de la lista sin límite quedó sin rectángulo');
select is((select count(*)::int from public.ciudad where bbox_aproximado
              and (origen <> 'OSM' or pais_id <> pg_temp.u('a1') or deleted_at is not null)), 0,
          'y ninguna aproximada es manual, de otro país ni dada de baja');
select is((select count(*)::int from public.ciudad where origen = 'OSM' and not bbox_aproximado and bbox_oeste is not null
              and not (lon_centro between bbox_oeste and bbox_este and lat_centro between bbox_sur and bbox_norte)), 0,
          'las de rectángulo de OSM siguen con el suyo, sin tocar');
select is((select count(*)::int from public.ciudad c
            where c.id in (pg_temp.u('c4'), pg_temp.u('c5'), pg_temp.u('c6'), pg_temp.u('c7'), pg_temp.u('c9')) and c.bbox_aproximado), 0,
          'la carga tampoco marca las que no corresponden');

select is((select (r ->> 'actualizadas')::int + (r ->> 'insertadas')::int + (r ->> 'rectangulos_aproximados')::int
             from (select public.cargar_catalogo_ciudades() as r) x), 0,
          'volver a correr la carga no cambia nada');

-- ============================================================================
-- 5. Privilegios: solo el servidor
-- ============================================================================

select is(has_function_privilege('anon', 'public.dar_rectangulo_aproximado_a_ciudades_sin_limite(jsonb)', 'execute'), false, 'anon no la ejecuta');
select is(has_function_privilege('authenticated', 'public.dar_rectangulo_aproximado_a_ciudades_sin_limite(jsonb)', 'execute'), false, 'ni authenticated');
select is(has_function_privilege('service_role', 'public.dar_rectangulo_aproximado_a_ciudades_sin_limite(jsonb)', 'execute'), true, 'es del servidor');

select pg_temp.actuar_como_authenticated();
select throws_ok($$ select public.dar_rectangulo_aproximado_a_ciudades_sin_limite() $$, '42501', null,
                 'authenticated no le pone un rectángulo a ninguna ciudad');
select pg_temp.actuar_como_servidor();

select * from finish();
rollback;
