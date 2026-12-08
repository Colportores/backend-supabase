-- pgTAP · migración 0224 (backend-supabase#355, HU-CAM-008, vista 33 · F): lo que la ficha del colportor lee de la base.
--   1. Forma y privilegios de las tres lecturas que cambian o nacen (casas_de_la_ciudad, casas_visitadas_por_colportor,
--      inscripciones_dadas_de_baja_de_la_campania).
--   2. Permisos de las dos lecturas nuevas: el permiso es lo primero (sin JWT, anon, colportor, sin rol, coordinador de otra
--      campaña), el coordinador de la campaña y el ADMIN entran, CZ001 campaña inexistente.
--   3. casas_de_la_ciudad: `ultima_visita` = la última visita a la casa de cualquier colportor y campaña, sin las de cobro ni las
--      dadas de baja; null si nunca la visitaron; no es `ultimo_cambio`.
--   4. casas_visitadas_por_colportor: casas DISTINTAS (el edificio es una casa), sin cobros ni visitas dadas de baja, solo dentro
--      de la inscripción y de las fechas de la campaña, con rango y sin él, una fila por inscripción (también de quien fue
--      quitado, con 0), filtro por colportores.
--   5. tablero_de_inicio: `jornada_desde` de cada colportor (de las ciudades y de sin_zona): la hora de la jornada abierta, null
--      si no tiene ninguna abierta; el resto de las claves no cambia.
--   6. inscripciones_dadas_de_baja_de_la_campania: solo las inscripciones con baja de esa campaña, con alta, baja, última zona y
--      ciudad (null si nunca tuvo, y si la zona se dio de baja después), la cuenta dada de baja, orden y paginación.
-- Va en una transacción.
begin;
select * from no_plan();

create or replace function pg_temp.actuar_como(p_uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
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

create or replace function pg_temp.actuar_sin_jwt() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('role', 'authenticated', true);
end $$;

-- Sufijos hex de dos caracteres (los de letras fuera de a-f dan 22P02).
create or replace function pg_temp.u(p_sufijo text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000224' || p_sufijo)::uuid
$$;

-- Un instante como texto, en hora de Montevideo («-» si es null).
create or replace function pg_temp.mvd(p_t timestamptz) returns text language sql immutable as $$
  select coalesce(to_char(p_t at time zone 'America/Montevideo', 'YYYY-MM-DD HH24:MI'), '-')
$$;

-- La última visita de una casa en casas_de_la_ciudad(): «yyyy-mm-dd hh:mm» (Montevideo), «-» si es null, «sin fila» si no figura.
create or replace function pg_temp.ultima(p_casa text) returns text language sql as $$
  select coalesce((select pg_temp.mvd(c.ultima_visita)
                     from public.casas_de_la_ciudad(pg_temp.u('e1'), pg_temp.u('71')) c
                    where c.ubicacion_id = pg_temp.u(p_casa)), 'sin fila')
$$;

-- Las casas visitadas de cada colportor: «bN=casas», por etiqueta de fixture (el coordinador no lee `usuario`).
create or replace function pg_temp.casas(p_desde date default null, p_hasta date default null, p_ids uuid[] default null)
returns text language sql as $$
  select coalesce(string_agg(right(r.colportor_id::text, 2) || '=' || r.casas, ',' order by r.colportor_id), '(vacía)')
    from public.casas_visitadas_por_colportor(pg_temp.u('e1'), p_desde, p_hasta, p_ids) r
$$;

-- La lista de quienes se quitaron, como texto: «Apellido», en el orden en que vuelven.
create or replace function pg_temp.bajas(p_limite integer default null, p_desde integer default 0)
returns text language sql as $$
  select coalesce(string_agg(r.apellido, ',' order by r.o), '(vacía)')
    from (select b.*, row_number() over () o
            from public.inscripciones_dadas_de_baja_de_la_campania(pg_temp.u('e1'), p_limite, p_desde) b) r
$$;

-- La fila de una persona quitada, como texto: alta|baja|ciudad|zona|zona eliminada|cuenta en|cuenta origen.
create or replace function pg_temp.baja_de(p_apellido text) returns text language sql as $$
  select coalesce((select format('%s|%s|%s|%s|%s|%s|%s', pg_temp.mvd(r.alta_en), pg_temp.mvd(r.baja_en),
                                 coalesce(r.ciudad_nombre, '-'), coalesce(r.zona_nombre, '-'), coalesce(r.zona_eliminada::text, '-'),
                                 pg_temp.mvd(r.cuenta_dada_de_baja_en), coalesce(r.cuenta_dada_de_baja_origen, '-'))
                     from public.inscripciones_dadas_de_baja_de_la_campania(pg_temp.u('e1')) r
                    where r.apellido = p_apellido), 'sin fila')
$$;

-- La hora de inicio de la jornada abierta de un colportor en el tablero: «hh:mm» (Montevideo), «null», «sin clave» o «sin fila».
create or replace function pg_temp.jornada_desde(p_fecha date, p_colp text) returns text language sql as $$
  select coalesce((
    select case when not (q.v ? 'jornada_desde') then 'sin clave'
                when jsonb_typeof(q.v -> 'jornada_desde') = 'null' then 'null'
                else to_char((q.v ->> 'jornada_desde')::timestamptz at time zone 'America/Montevideo', 'HH24:MI') end
      from (select c.value as v
              from jsonb_array_elements(public.tablero_de_inicio(pg_temp.u('e1'), p_fecha) -> 'ciudades') ciu,
                   jsonb_array_elements(ciu.value -> 'colportores') c
             union all
            select s.value
              from jsonb_array_elements(public.tablero_de_inicio(pg_temp.u('e1'), p_fecha) -> 'sin_zona') s) q
     where q.v ->> 'colportor_id' = pg_temp.u(p_colp)::text), 'sin fila')
$$;

-- --- fixtures ------------------------------------------------------------------
-- Staff: a1 coordinador de e1 (Verano, desde el 03/08/2026, sin fin); a2 coordinador de e2 (Otra); ad admin; a0 colportor sin
-- inscripción; a3 sin rol.
-- Colportores de e1 (inscriptos el 01/08/2026 10:00 hora de Montevideo):
--   b1 Alfa vivo (Centro)            b2 Bravo quitado el 13/10 (última zona Centro)
--   b3 Cruz quitada el 14/10 (última zona Norte, que después se da de baja)    b4 Duarte quitada el 15/10 (nunca tuvo zona)
--   b5 Escobar quitada el 16/10 y con la cuenta dada de baja     b6 Fuentes viva con la cuenta dada de baja (Centro)
--   b7 Gomez: quitada de e2, no de e1 (viva en e1, sin zona)     b8 Herrera: quitada el 20/08, vuelve, quitada otra vez el 13/10
--   b9 Ibarra viva, sin zona.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'ficha224-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a0','a1','a2','a3','ad','b1','b2','b3','b4','b5','b6','b7','b8','b9']) s;
update public.usuario u set nombre = x.n, apellido = x.a
  from (values ('b1','Ana','Alfa'), ('b2','Beto','Bravo'), ('b3','Carla','Cruz'), ('b4','Dora','Duarte'), ('b5','Eva','Escobar'),
               ('b6','Fede','Fuentes'), ('b7','Gabi','Gomez'), ('b8','Hugo','Herrera'), ('b9','Iris','Ibarra')) x(s, n, a)
 where u.id = pg_temp.u(x.s);
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('a2','COORDINADOR'), ('ad','ADMIN'), ('a0','COLPORTOR'), ('b1','COLPORTOR'), ('b2','COLPORTOR'),
               ('b3','COLPORTOR'), ('b4','COLPORTOR'), ('b5','COLPORTOR'), ('b6','COLPORTOR'), ('b7','COLPORTOR'),
               ('b8','COLPORTOR'), ('b9','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;

insert into public.pais (id, nombre, iso_code) values (pg_temp.u('c0'), 'Pais ficha224', 'ZF');
insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro, zoom_inicial) values
  (pg_temp.u('c1'), 'Ciudad uno q224', 'Departamento de prueba', pg_temp.u('c0'), -34.91, -56.18, 13),
  (pg_temp.u('c2'), 'Ciudad dos q224', 'Departamento de prueba', pg_temp.u('c0'), -34.91, -56.18, 13);
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'Verano224', 'VERANO', '2026-08-03', null, pg_temp.u('a1')),
  (pg_temp.u('e2'), 'Otra224',   'VERANO', '2026-08-03', null, pg_temp.u('a2'));
insert into public.campania_ciudad (id, campania_id, ciudad_id) values
  (pg_temp.u('71'), pg_temp.u('e1'), pg_temp.u('c1')),
  (pg_temp.u('73'), pg_temp.u('e1'), pg_temp.u('c2')),
  (pg_temp.u('72'), pg_temp.u('e2'), pg_temp.u('c2'));
insert into public.zona (id, nombre, campania_ciudad_id, tipo_forma, color, poligono_geojson) values
  (pg_temp.u('d1'), 'Centro', pg_temp.u('71'), 'ESQUINAS', '#112233',
   '{"type":"Polygon","coordinates":[[[-56.19,-34.92],[-56.17,-34.92],[-56.17,-34.91],[-56.19,-34.91],[-56.19,-34.92]]]}'::jsonb),
  (pg_temp.u('d2'), 'Norte',  pg_temp.u('73'), 'ESQUINAS', '#445566',
   '{"type":"Polygon","coordinates":[[[-56.19,-34.90],[-56.17,-34.90],[-56.17,-34.89],[-56.19,-34.89],[-56.19,-34.90]]]}'::jsonb),
  (pg_temp.u('d4'), 'Otra',   pg_temp.u('72'), 'ESQUINAS', '#778899',
   '{"type":"Polygon","coordinates":[[[-56.19,-34.92],[-56.17,-34.92],[-56.17,-34.91],[-56.19,-34.91],[-56.19,-34.92]]]}'::jsonb);

insert into public.campania_colportor (campania_id, usuario_id, zona_id, created_at)
select pg_temp.u(x.c), pg_temp.u(x.s), case x.z when 'd0' then null else pg_temp.u(x.z) end, '2026-08-01 10:00-03'
  from (values ('e1','b1','d1'), ('e1','b2','d1'), ('e1','b3','d2'), ('e1','b4','d0'), ('e1','b5','d1'), ('e1','b6','d1'),
               ('e1','b7','d0'), ('e1','b8','d1'), ('e1','b9','d0'), ('e2','b7','d4')) x(c, s, z);
-- El historial de zonas (0022) abre el tramo con la hora real de la inserción: lo llevamos al alta (antes de las bajas).
update public.campania_colportor_zona_historial h set desde = i.created_at
  from public.campania_colportor i where i.id = h.campania_colportor_id;

-- Las bajas de inscripción (quitar_de_campania, 0192, cierra la zona): b8 se quita, vuelve (hueco) y se quita de nuevo.
update public.campania_colportor set deleted_at = '2026-10-13 12:00-03'
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b2');
update public.campania_colportor set deleted_at = '2026-10-14 12:00-03'
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b3');
update public.campania_colportor set deleted_at = '2026-10-15 12:00-03'
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b4');
update public.campania_colportor set deleted_at = '2026-10-16 12:00-03'
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b5');
update public.campania_colportor set deleted_at = '2026-08-20 12:00-03'
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b8');
update public.campania_colportor set deleted_at = null
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b8');
update public.campania_colportor set deleted_at = '2026-10-13 12:00-03'
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b8');
-- b7 se quita de e2 (no de e1).
update public.campania_colportor set deleted_at = '2026-10-13 12:00-03'
 where campania_id = pg_temp.u('e2') and usuario_id = pg_temp.u('b7');
-- La zona Norte se da de baja después de que b3 se fue; dos cuentas se dan de baja.
update public.zona set deleted_at = now() where id = pg_temp.u('d2');
update public.usuario set deleted_at = '2026-10-20 10:00-03' where id in (pg_temp.u('b5'), pg_temp.u('b6'));

-- Las casas de c1 (dentro de Centro): f1..f6 casas, f7 edificio con dos departamentos (espacios 07 y 08).
insert into public.ubicacion (id, tipo, calle, numero, lat, lon, ciudad_id)
select pg_temp.u('f' || n), case when n = 7 then 'EDIFICIO' else 'CASA' end, 'Calle de prueba', n::text,
       -34.915 - n * 0.0005, -56.18, pg_temp.u('c1')
  from generate_series(1, 7) n;
insert into public.espacio (id, ubicacion_id)
select pg_temp.u('0' || n), pg_temp.u('f' || n) from generate_series(1, 6) n;
insert into public.espacio (id, ubicacion_id, numero_depto) values
  (pg_temp.u('07'), pg_temp.u('f7'), '1A'), (pg_temp.u('08'), pg_temp.u('f7'), '1B');

-- Visitas (colportor, espacio, instante, resultado, dada de baja).
--   f1: b1 RECHAZO 07/09, b1 ENTREVISTA 10/09, b2 RECHAZO 09/09 (la última es la entrevista del 10/09, a las 10:00).
--   f2: b1 NO_CONTESTO 08/09 y b2 RECHAZO el 20/10 (después de la baja de b2: no cuenta para b2, sí para la casa).
--   f3: solo una visita de COBRANZA de b1 (no es una visita a la casa).   f4: solo una visita dada de baja.
--   f5: una visita de b1 el 20/07 (antes de que empiece la campaña: no cuenta para sus casas, sí es la última visita de la casa).
--   f6: ninguna.   f7 (edificio): b1 en el departamento 1A el 28/09 10:00 y en el 1B a las 11:00 (una casa; la última, 11:00).
insert into public.visita (espacio_id, fecha, tipo_resultado, colportor_id, deleted_at)
select pg_temp.u(x.e), x.f::timestamptz, x.t, pg_temp.u(x.s), x.baja
  from (values
    ('b1', '01', '2026-09-07 10:00-03', 'RECHAZO',     null::timestamptz),
    ('b1', '01', '2026-09-10 10:00-03', 'ENTREVISTA',  null),
    ('b2', '01', '2026-09-09 10:00-03', 'RECHAZO',     null),
    ('b1', '02', '2026-09-08 10:00-03', 'NO_CONTESTO', null),
    ('b2', '02', '2026-10-20 10:00-03', 'RECHAZO',     null),
    ('b1', '03', '2026-09-12 10:00-03', 'COBRANZA',    null),
    ('b1', '04', '2026-09-12 11:00-03', 'RECHAZO',     now()),
    ('b1', '05', '2026-07-20 10:00-03', 'RECHAZO',     null),
    ('b1', '07', '2026-09-28 10:00-03', 'RECHAZO',     null),
    ('b1', '08', '2026-09-28 11:00-03', 'NO_CONTESTO', null)
  ) x(s, e, f, t, baja);

-- Jornadas: el 08/09 b1 empezó a las 08:40 y no la cerró; b6 trabajó de 08:00 a 12:00; b9 (sin zona) empezó a las 09:15 y no la cerró.
-- Hoy, b6 empezó una jornada (hace nada) y no la cerró.
insert into public.jornada (colportor_id, inicio, fin) values
  (pg_temp.u('b1'), '2026-09-08 08:40-03', null),
  (pg_temp.u('b6'), '2026-09-08 08:00-03', '2026-09-08 12:00-03'),
  (pg_temp.u('b9'), '2026-09-08 09:15-03', null),
  (pg_temp.u('b6'), now(), null);

-- ---------------------------------------------------------------------------
-- 1. Forma y privilegios
-- ---------------------------------------------------------------------------
select is((select pg_get_function_result('public.casas_de_la_ciudad(uuid,uuid,uuid,integer)'::regprocedure)),
          'TABLE(ubicacion_id uuid, lat double precision, lon double precision, tipo text, estado text, ultimo_cambio timestamp with time zone, zona_id uuid, zona_nombre text, calle text, numero text, registrada_por uuid, registrada_por_nombre text, registrada_por_apellido text, ultima_visita timestamp with time zone)',
          'casas_de_la_ciudad(): la columna nueva va AL FINAL, lo demás igual');
select is((select pg_get_function_result('public.casas_visitadas_por_colportor(uuid,date,date,uuid[])'::regprocedure)),
          'TABLE(colportor_id uuid, casas integer)', 'casas_visitadas_por_colportor(): colportor y cantidad, sin personas ni importes');
select is((select pg_get_function_result('public.inscripciones_dadas_de_baja_de_la_campania(uuid,integer,integer)'::regprocedure)),
          'TABLE(usuario_id uuid, nombre text, apellido text, alta_en timestamp with time zone, baja_en timestamp with time zone, ciudad_id uuid, ciudad_nombre text, zona_id uuid, zona_nombre text, zona_eliminada boolean, cuenta_dada_de_baja_en timestamp with time zone, cuenta_dada_de_baja_origen text)',
          'inscripciones_dadas_de_baja_de_la_campania(): la forma de la respuesta');
select is((select count(*)::int from pg_proc p
            where p.oid in ('public.casas_de_la_ciudad(uuid,uuid,uuid,integer)'::regprocedure,
                            'public.casas_visitadas_por_colportor(uuid,date,date,uuid[])'::regprocedure,
                            'public.inscripciones_dadas_de_baja_de_la_campania(uuid,integer,integer)'::regprocedure)
              and p.prosecdef and p.proconfig = array['search_path=""']),
          3, 'las tres son SECURITY DEFINER con search_path vacío');
select is((select count(*)::int from pg_proc p
            where p.oid in ('public.casas_de_la_ciudad(uuid,uuid,uuid,integer)'::regprocedure,
                            'public.casas_visitadas_por_colportor(uuid,date,date,uuid[])'::regprocedure,
                            'public.inscripciones_dadas_de_baja_de_la_campania(uuid,integer,integer)'::regprocedure)
              and has_function_privilege('authenticated', p.oid, 'execute')),
          3, 'authenticated ejecuta las tres');
select is((select count(*)::int from pg_proc p
            where p.oid in ('public.casas_de_la_ciudad(uuid,uuid,uuid,integer)'::regprocedure,
                            'public.casas_visitadas_por_colportor(uuid,date,date,uuid[])'::regprocedure,
                            'public.inscripciones_dadas_de_baja_de_la_campania(uuid,integer,integer)'::regprocedure)
              and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('service_role', p.oid, 'execute'))),
          0, 'ni anon ni service_role ejecutan ninguna');
select is((select count(*)::int from pg_proc p, aclexplode(p.proacl) a
            where a.grantee = 0 and a.privilege_type = 'EXECUTE'
              and p.oid in ('public.casas_visitadas_por_colportor(uuid,date,date,uuid[])'::regprocedure,
                            'public.inscripciones_dadas_de_baja_de_la_campania(uuid,integer,integer)'::regprocedure)),
          0, 'sin EXECUTE para PUBLIC en las dos nuevas');

-- ---------------------------------------------------------------------------
-- 2. El permiso es lo primero
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como_servidor();
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'casas_visitadas: sin JWT (el servidor) falla');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'bajas: sin JWT (el servidor) falla');
select pg_temp.actuar_sin_jwt();
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'casas_visitadas: authenticated sin sesión falla');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'bajas: authenticated sin sesión falla');
select pg_temp.actuar_como_servidor();
select set_config('role', 'anon', true);
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'casas_visitadas: anon no la llama');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'bajas: anon no la llama');
select pg_temp.actuar_como_servidor();

select pg_temp.actuar_como(pg_temp.u('a0'));
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'casas_visitadas: un colportor no la llama');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'bajas: un colportor no la llama');
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224ff') $$,
  '42501', null, 'casas_visitadas: un colportor con una campaña inexistente: 42501, no CZ001');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1', 0) $$,
  '42501', null, 'bajas: un colportor con una página inválida: 42501, no 22023');
select pg_temp.actuar_como(pg_temp.u('a3'));
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'casas_visitadas: sin ningún rol no la llama');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'bajas: sin ningún rol no la llama');
select pg_temp.actuar_como(pg_temp.u('a2'));
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'casas_visitadas: el coordinador de OTRA campaña no la llama');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1') $$,
  '42501', null, 'bajas: el coordinador de OTRA campaña no la llama');
select pg_temp.actuar_como(pg_temp.u('ad'));
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224ff') $$,
  'CZ001', null, 'casas_visitadas: el ADMIN con una campaña inexistente: CZ001');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224ff') $$,
  'CZ001', null, 'bajas: el ADMIN con una campaña inexistente: CZ001');
select throws_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1', '2026-10-01', '2026-09-01') $$,
  '22023', null, 'casas_visitadas: un rango al revés es 22023');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1', 1001) $$,
  '22023', null, 'bajas: una página de más de 1000 es 22023');
select lives_ok($$ select * from public.casas_visitadas_por_colportor('01920000-0000-7000-8000-0000000224e1') $$,
  'casas_visitadas: el ADMIN entra');
select lives_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e1') $$,
  'bajas: el ADMIN entra');

-- ---------------------------------------------------------------------------
-- 3. casas_de_la_ciudad: la última visita de cada casa (como el coordinador de la campaña)
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.ultima('f1'), '2026-09-10 10:00', 'f1: la última visita es la entrevista del 10/09, de cualquier colportor');
select is(pg_temp.ultima('f2'), '2026-10-20 10:00', 'f2: cuenta la visita de un colportor ya quitado (es la casa, no la persona)');
select is(pg_temp.ultima('f3'), '-', 'f3: solo una visita de cobro no es una visita a la casa: null');
select is(pg_temp.ultima('f4'), '-', 'f4: una visita dada de baja no cuenta: null');
select is(pg_temp.ultima('f5'), '2026-07-20 10:00', 'f5: también de antes de la campaña (es la casa)');
select is(pg_temp.ultima('f6'), '-', 'f6: nunca visitada: null');
select is(pg_temp.ultima('f7'), '2026-09-28 11:00', 'f7: el edificio toma la última visita de cualquiera de sus departamentos');
select is((select count(*)::int from public.casas_de_la_ciudad(pg_temp.u('e1'), pg_temp.u('71'))), 7,
          'la lista sigue trayendo las siete casas de la ciudad');

-- ---------------------------------------------------------------------------
-- 4. casas_visitadas_por_colportor
-- ---------------------------------------------------------------------------
select is(pg_temp.casas(),
          'b1=3,b2=1,b3=0,b4=0,b5=0,b6=0,b7=0,b8=0,b9=0',
          'la campaña entera: Alfa f1, f2 y el edificio (3; sin el cobro, la baja ni lo de antes de la campaña); Bravo f1 y nada después de su baja (1: la f2 del 20/10 no cuenta); una fila por inscripción, también quitadas');
select is(pg_temp.casas('2026-09-09', '2026-09-30'), 'b1=2,b2=1,b3=0,b4=0,b5=0,b6=0,b7=0,b8=0,b9=0',
          'un rango: Alfa f1 (10/09) y el edificio (28/09); Bravo f1 (09/09)');
select is(pg_temp.casas('2026-09-28', '2026-09-28'), 'b1=1,b2=0,b3=0,b4=0,b5=0,b6=0,b7=0,b8=0,b9=0',
          'un solo día: el edificio con dos departamentos es UNA casa');
select is(pg_temp.casas('2026-01-01', '2026-12-31'), pg_temp.casas(),
          'un rango más ancho que la campaña no suma lo de antes del inicio (la f5 del 20/07)');
select is(pg_temp.casas('2026-09-09', null), pg_temp.casas('2026-09-09', current_date + 400),
          'sin fin y campaña sin fin: hasta hoy (lo de más adelante no existe)');
select is(pg_temp.casas(null, null, array[pg_temp.u('b1')]), 'b1=3', 'p_colportor_ids filtra');
select is(pg_temp.casas(null, null, array[pg_temp.u('b1'), pg_temp.u('ff')]), 'b1=3', 'un id que no es de la campaña no sale');
select is(pg_temp.casas(null, null, array[pg_temp.u('b4')]), 'b4=0', 'quien no visitó nada tiene su fila con 0');
select is((select count(*)::int from public.casas_visitadas_por_colportor(pg_temp.u('e1'))), 9,
          'una fila por inscripción de e1: viva o quitada (b7 tiene la de e1 viva; la de e2 es de la otra campaña)');

-- ---------------------------------------------------------------------------
-- 5. tablero_de_inicio: jornada_desde
-- ---------------------------------------------------------------------------
select is(pg_temp.jornada_desde('2026-09-08', 'b1'), '08:40', 'b1: la jornada abierta del 08/09 empezó a las 08:40 (hora de Montevideo)');
select is(pg_temp.jornada_desde('2026-09-08', 'b6'), 'null', 'b6: la jornada del 08/09 está cerrada: null');
select is(pg_temp.jornada_desde('2026-09-08', 'b2'), 'null', 'b2: sin jornada ese día: null');
select is(pg_temp.jornada_desde('2026-09-08', 'b9'), '09:15', 'b9 (sin zona): también en sin_zona');
select is(pg_temp.jornada_desde(null, 'b6'), to_char(now() at time zone 'America/Montevideo', 'HH24:MI'),
          'b6 hoy: la jornada que abrió ahora figura con su hora de inicio');
select is((select string_agg(k, ',' order by k) from (select jsonb_object_keys(c.value) k
             from jsonb_array_elements(public.tablero_de_inicio(pg_temp.u('e1'), '2026-09-08') -> 'ciudades' -> 0 -> 'colportores') c limit 20) q
           where k = 'jornada_desde'), 'jornada_desde', 'la clave nueva está en cada colportor de la ciudad');

-- ---------------------------------------------------------------------------
-- 6. inscripciones_dadas_de_baja_de_la_campania
-- ---------------------------------------------------------------------------
select is(pg_temp.bajas(), 'Bravo,Cruz,Duarte,Escobar,Herrera',
          'solo las inscripciones con baja de ESTA campaña, por apellido (ni las vivas, ni la de otra campaña, ni la cuenta dada de baja con inscripción viva)');
select is(pg_temp.baja_de('Bravo'), '2026-08-01 10:00|2026-10-13 12:00|Ciudad uno q224|Centro|false|-|-',
          'Bravo: alta, baja, su última zona (Centro) y su ciudad');
select is(pg_temp.baja_de('Cruz'), '2026-08-01 10:00|2026-10-14 12:00|Ciudad dos q224|Norte|true|-|-',
          'Cruz: su última zona sigue figurando aunque la zona se haya dado de baja después (zona_eliminada)');
select is(pg_temp.baja_de('Duarte'), '2026-08-01 10:00|2026-10-15 12:00|-|-|-|-|-',
          'Duarte: nunca tuvo zona: zona y ciudad null');
select is(pg_temp.baja_de('Escobar'), '2026-08-01 10:00|2026-10-16 12:00|Ciudad uno q224|Centro|false|2026-10-20 10:00|ADMIN',
          'Escobar: además la cuenta se dio de baja (sin evento: ADMIN, como la 0219)');
select isnt(pg_temp.baja_de('Herrera'), 'sin fila', 'Herrera (quitada, vuelta y quitada de nuevo) figura');
select is(split_part(pg_temp.baja_de('Herrera'), '|', 2), '2026-10-13 12:00', 'Herrera: la baja es la última');
select cmp_ok(split_part(pg_temp.baja_de('Herrera'), '|', 1), '>', '2026-08-01 10:00',
              'Herrera: el alta es el de la última etapa (la vuelta), no el primero');
select is(pg_temp.bajas(2, 0), 'Bravo,Cruz', 'paginado: la primera página');
select is(pg_temp.bajas(2, 2), 'Duarte,Escobar', 'paginado: la segunda página');
select is(pg_temp.bajas(2, 4), 'Herrera', 'paginado: la última, corta');
select is(pg_temp.bajas(2, 10), '(vacía)', 'paginado: más allá del final no trae nada');
select throws_ok($$ select * from public.inscripciones_dadas_de_baja_de_la_campania('01920000-0000-7000-8000-0000000224e2') $$,
  '42501', null, 'el coordinador de e1 no ve las bajas de e2');
select pg_temp.actuar_como(pg_temp.u('ad'));
select is((select string_agg(r.apellido, ',') from public.inscripciones_dadas_de_baja_de_la_campania(pg_temp.u('e2')) r), 'Gomez',
          'e2: Gomez, quitada de esa campaña (en e1 sigue viva)');

select * from finish();
rollback;
