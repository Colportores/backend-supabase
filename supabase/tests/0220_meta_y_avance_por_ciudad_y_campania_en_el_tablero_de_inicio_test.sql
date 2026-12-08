-- pgTAP · 0220 (backend-supabase#145, HU-CAM-008, vista 31; decisión de Cristian del 23/10, «Meta ciudad»):
--   tablero_de_inicio() suma `meta_libros` y `avance_libros` a `total` y a cada ciudad:
--   1. la forma: dos claves nuevas en `total` y en cada ciudad; ni el colportor ni `sin_zona` cambian;
--   2. con metas: la meta de una ciudad es la suma de las metas de libros de sus colportores, y el avance los libros
--      bonificables que ellos vendieron (con la regla de la beca: vendidos menos devueltos, solo bonificables, sin lo dado
--      de baja); la campaña es la suma de sus ciudades;
--   3. sin metas: null (la barra no se muestra) en una ciudad sin ningún colportor con meta, con meta en 0 o sin colportores;
--      un colportor sin meta no suma ni meta ni avance aunque venda mucho; el que no tiene zona queda fuera;
--   4. un día anterior: el avance es lo vendido hasta el fin de ese día (y lo devuelto hasta entonces), los colportores
--      son los de las inscripciones vigentes ese día;
--   5. la versión con tope de instante de la cuenta de libros: interna, y sin tope devuelve lo de siempre.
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
create or replace function pg_temp.u(p text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000220' || p)::uuid
$$;
create or replace function pg_temp.hoy() returns date language sql stable as $$
  select (now() at time zone 'America/Montevideo')::date
$$;
create or replace function pg_temp.a(p_dia date, p_hora time) returns timestamptz language sql immutable as $$
  select (p_dia + p_hora) at time zone 'America/Montevideo'
$$;

-- El tablero de la campaña e1 (como la coordinadora a1, que es quien está actuando).
create or replace function pg_temp.tab(p_fecha date default null) returns jsonb language sql as $$
  select public.tablero_de_inicio(pg_temp.u('e1'), p_fecha)
$$;
-- Meta y avance de una ciudad como texto: «meta|avance» ('null' si la clave es null, 'sin clave' si falta).
create or replace function pg_temp.ciudad(p_fecha date, p_ciudad text) returns text language sql as $$
  select coalesce((
    select format('%s|%s',
                  case when ciu.value ? 'meta_libros' then
                    case jsonb_typeof(ciu.value -> 'meta_libros') when 'null' then 'null' else ciu.value ->> 'meta_libros' end
                  else 'sin clave' end,
                  case when ciu.value ? 'avance_libros' then
                    case jsonb_typeof(ciu.value -> 'avance_libros') when 'null' then 'null' else ciu.value ->> 'avance_libros' end
                  else 'sin clave' end)
      from (select pg_temp.tab(p_fecha) as j) q,
           jsonb_array_elements(q.j -> 'ciudades') ciu(value)
     where (ciu.value ->> 'ciudad_id')::uuid = pg_temp.u(p_ciudad)), 'sin ciudad')
$$;
-- Meta y avance de la campaña (`total`) como texto.
create or replace function pg_temp.total(p_fecha date default null) returns text language sql as $$
  select format('%s|%s',
                case when q.j -> 'total' ? 'meta_libros' then
                  case jsonb_typeof(q.j -> 'total' -> 'meta_libros') when 'null' then 'null' else q.j -> 'total' ->> 'meta_libros' end
                else 'sin clave' end,
                case when q.j -> 'total' ? 'avance_libros' then
                  case jsonb_typeof(q.j -> 'total' -> 'avance_libros') when 'null' then 'null' else q.j -> 'total' ->> 'avance_libros' end
                else 'sin clave' end)
    from (select pg_temp.tab(p_fecha) as j) q
$$;

-- --- fixtures ------------------------------------------------------------------
-- Staff: a1 coordinadora de e1.
-- Colportores (inscriptos hace 40 días en e1, que empezó hace 30):
--   b1 Centro (c1) meta 120    b2 Centro (c1) meta 60     b3 Centro (c1) SIN meta, vende mucho
--   b4 Costa (c2) sin beca     b5 Costa (c2) meta 0       b6 SIN zona, meta 100 (fuera de las ciudades)
--   b7 Sur (c3) meta 40, no vendió nada      b8 Centro (c1) meta 50, inscripción dada de baja ayer a las 12:00
-- Ciudades: c1 «Ciudad uno t220», c2 «Ciudad dos t220», c3 «Ciudad tres t220», c4 «Ciudad cuatro t220» (sin colportores).
-- Productos: p1 y p2 bonificables, p3 no lo es.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'tablero220-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','b1','b2','b3','b4','b5','b6','b7','b8']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'), ('b4','COLPORTOR'),
               ('b5','COLPORTOR'), ('b6','COLPORTOR'), ('b7','COLPORTOR'), ('b8','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;

insert into public.pais (id, nombre, iso_code) values (pg_temp.u('c0'), 'Pais tablero 220', 'ZM');
insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro, zoom_inicial) values
  (pg_temp.u('c1'), 'Ciudad uno t220',   'Departamento de prueba', pg_temp.u('c0'), -34.91, -56.18, 13),
  (pg_temp.u('c2'), 'Ciudad dos t220',   'Departamento de prueba', pg_temp.u('c0'), -34.91, -56.18, 13),
  (pg_temp.u('c3'), 'Ciudad tres t220',  'Departamento de prueba', pg_temp.u('c0'), -34.91, -56.18, 13),
  (pg_temp.u('c4'), 'Ciudad cuatro t220', 'Departamento de prueba', pg_temp.u('c0'), -34.91, -56.18, 13);
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'Verano t220', 'VERANO', pg_temp.hoy() - 30, null, pg_temp.u('a1'));
insert into public.campania_ciudad (id, campania_id, ciudad_id) values
  (pg_temp.u('71'), pg_temp.u('e1'), pg_temp.u('c1')),
  (pg_temp.u('72'), pg_temp.u('e1'), pg_temp.u('c2')),
  (pg_temp.u('73'), pg_temp.u('e1'), pg_temp.u('c3')),
  (pg_temp.u('74'), pg_temp.u('e1'), pg_temp.u('c4'));
insert into public.zona (id, nombre, campania_ciudad_id, tipo_forma, color, poligono_geojson) values
  (pg_temp.u('d1'), 'Centro', pg_temp.u('71'), 'ESQUINAS', '#112233',
   '{"type":"Polygon","coordinates":[[[-56.19,-34.92],[-56.17,-34.92],[-56.17,-34.91],[-56.19,-34.91],[-56.19,-34.92]]]}'::jsonb),
  (pg_temp.u('d2'), 'Costa',  pg_temp.u('72'), 'ESQUINAS', '#445566',
   '{"type":"Polygon","coordinates":[[[-56.19,-34.90],[-56.17,-34.90],[-56.17,-34.89],[-56.19,-34.89],[-56.19,-34.90]]]}'::jsonb),
  (pg_temp.u('d3'), 'Sur',    pg_temp.u('73'), 'ESQUINAS', '#778899',
   '{"type":"Polygon","coordinates":[[[-56.19,-34.95],[-56.17,-34.95],[-56.17,-34.94],[-56.19,-34.94],[-56.19,-34.95]]]}'::jsonb);

insert into public.campania_colportor (campania_id, usuario_id, zona_id, created_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), pg_temp.u('d1'), now() - interval '40 days'),
  (pg_temp.u('e1'), pg_temp.u('b2'), pg_temp.u('d1'), now() - interval '40 days'),
  (pg_temp.u('e1'), pg_temp.u('b3'), pg_temp.u('d1'), now() - interval '40 days'),
  (pg_temp.u('e1'), pg_temp.u('b4'), pg_temp.u('d2'), now() - interval '40 days'),
  (pg_temp.u('e1'), pg_temp.u('b5'), pg_temp.u('d2'), now() - interval '40 days'),
  (pg_temp.u('e1'), pg_temp.u('b6'), null,            now() - interval '40 days'),
  (pg_temp.u('e1'), pg_temp.u('b7'), pg_temp.u('d3'), now() - interval '40 days'),
  (pg_temp.u('e1'), pg_temp.u('b8'), pg_temp.u('d1'), now() - interval '40 days');
-- Las metas que fijó el coordinador al asignar la beca (una copia de la carrera, 0117).
update public.campania_colportor set tipo_beca = 'COMPLETA', meta_libros = x.meta, meta_monto_ces = 180000
  from (values ('b1', 120), ('b2', 60), ('b5', 0), ('b6', 100), ('b7', 40), ('b8', 50)) x(s, meta)
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u(x.s);
-- La inscripción de b8 se da de baja ayer a las 12:00.
update public.campania_colportor set deleted_at = pg_temp.a(pg_temp.hoy() - 1, '12:00')
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b8');
-- El historial de zonas (0022) abre el tramo con la hora real de la inserción: lo llevamos al alta.
update public.campania_colportor_zona_historial h set desde = i.created_at
  from public.campania_colportor i where i.id = h.campania_colportor_id;

-- Donde cuelgan las ventas (las FK lo piden; la función no las mira).
insert into public.ubicacion (id, tipo, calle, numero, lat, lon, ciudad_id)
values (pg_temp.u('f1'), 'CASA', 'Calle de prueba', '1', -34.915, -56.18, pg_temp.u('c1'));
insert into public.espacio (id, ubicacion_id) values (pg_temp.u('f2'), pg_temp.u('f1'));
insert into public.espacio_persona (id, espacio_id, persona_id)
values (pg_temp.u('f3'), pg_temp.u('f2'), pg_temp.u('f4'));
insert into public.producto (id, nombre, categoria, es_bonificable, precio_base_compra) values
  (pg_temp.u('11'), 'Bonif 1 t220', 'BONIFICABLES', true,  1850),
  (pg_temp.u('12'), 'Bonif 2 t220', 'BONIFICABLES', true,  1000),
  (pg_temp.u('13'), 'Comun t220',   'ESPIRITUALES', false, 1850);

-- Ventas (ids 7x) con sus renglones (ids 8x):
--   b1: hoy-4 00:00:00 vende 10 del p1 (71) · hoy-2 23:59:59 vende 5 del p1 y 4 del p3, que no es bonificable (72)
--       · una venta dada de baja de 100 del p1 (73).
--   b2: hoy 10:00 vende 20 del p2 (74) · una dada de baja de 7 del p2 (75).
--   b3 (sin meta): hoy vende 300 del p1 (76).   b6 (sin zona, con meta): hoy vende 50 del p1 (77).
--   b8 (con meta, de baja ayer 12:00): hoy-3 vende 6 del p2 (78).
insert into public.venta (id, espacio_persona_id, numero_talonario, monto_total, fecha, colportor_id, deleted_at) values
  (pg_temp.u('71'), pg_temp.u('f3'), 'T-2201', 1000000, pg_temp.a(pg_temp.hoy() - 4, '00:00:00'),    pg_temp.u('b1'), null),
  (pg_temp.u('72'), pg_temp.u('f3'), 'T-2202', 1000000, pg_temp.a(pg_temp.hoy() - 2, '23:59:59'),    pg_temp.u('b1'), null),
  (pg_temp.u('73'), pg_temp.u('f3'), 'T-2203', 1000000, pg_temp.a(pg_temp.hoy() - 1, '10:00'),       pg_temp.u('b1'), now()),
  (pg_temp.u('74'), pg_temp.u('f3'), 'T-2204', 1000000, pg_temp.a(pg_temp.hoy(), '10:00'),           pg_temp.u('b2'), null),
  (pg_temp.u('75'), pg_temp.u('f3'), 'T-2205', 1000000, pg_temp.a(pg_temp.hoy(), '11:00'),           pg_temp.u('b2'), now()),
  (pg_temp.u('76'), pg_temp.u('f3'), 'T-2206', 1000000, pg_temp.a(pg_temp.hoy(), '09:00'),           pg_temp.u('b3'), null),
  (pg_temp.u('77'), pg_temp.u('f3'), 'T-2207', 1000000, pg_temp.a(pg_temp.hoy(), '09:30'),           pg_temp.u('b6'), null),
  (pg_temp.u('78'), pg_temp.u('f3'), 'T-2208', 1000000, pg_temp.a(pg_temp.hoy() - 3, '09:00'),       pg_temp.u('b8'), null);
insert into public.venta_item (id, venta_id, producto_id, cantidad, precio_unitario, subtotal) values
  (pg_temp.u('81'), pg_temp.u('71'), pg_temp.u('11'), 10,  1000, 10000),
  (pg_temp.u('82'), pg_temp.u('72'), pg_temp.u('11'), 5,   1000, 5000),
  (pg_temp.u('83'), pg_temp.u('72'), pg_temp.u('13'), 4,   1000, 4000),
  (pg_temp.u('84'), pg_temp.u('73'), pg_temp.u('11'), 100, 1000, 100000),
  (pg_temp.u('85'), pg_temp.u('74'), pg_temp.u('12'), 20,  1000, 20000),
  (pg_temp.u('86'), pg_temp.u('75'), pg_temp.u('12'), 7,   1000, 7000),
  (pg_temp.u('87'), pg_temp.u('76'), pg_temp.u('11'), 300, 1000, 300000),
  (pg_temp.u('88'), pg_temp.u('77'), pg_temp.u('11'), 50,  1000, 50000),
  (pg_temp.u('89'), pg_temp.u('78'), pg_temp.u('12'), 6,   1000, 6000);
-- b1 devuelve 2 libros de la venta 72, ayer a las 12:00.
insert into public.devolucion (id, venta_id, productos_devueltos, fecha_devolucion, colportor_id) values
  (pg_temp.u('d9'), pg_temp.u('72'),
   jsonb_build_array(jsonb_build_object('producto_id', pg_temp.u('11'), 'cantidad', 2, 'venta_item_id', pg_temp.u('82'))),
   pg_temp.a(pg_temp.hoy() - 1, '12:00'), pg_temp.u('b1'));

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
select is((select array(select k from jsonb_object_keys(pg_temp.tab() -> 'total') k order by k collate "C")),
          array['avance_libros','cantidad_colportores','en_jornada','horas','meta_libros','monto_total','presentaciones','ventas'],
          'el total suma meta_libros y avance_libros');
select is((select array(select k from jsonb_object_keys(pg_temp.tab() -> 'ciudades' -> 0) k order by k collate "C")),
          array['avance_libros','cantidad_colportores','ciudad_id','colportores','en_jornada','horas','meta_libros','monto_total',
                'nombre','presentaciones','ventas'],
          'cada ciudad suma meta_libros y avance_libros');
select is((select array(select k from jsonb_object_keys(c.value -> 'colportores' -> 0) k order by k collate "C")
             from jsonb_array_elements(pg_temp.tab() -> 'ciudades') c(value)
            where (c.value ->> 'ciudad_id')::uuid = pg_temp.u('c1')),
          array['apellido','colportor_id','estado','horas','jornada_desde','monto_total','nombre','presentaciones','ultimo_push_at','ventas'],
          'la fila de un colportor solo suma jornada_desde (0224): la meta no se muestra por persona');
select is((select array(select k from jsonb_object_keys(pg_temp.tab() -> 'sin_zona' -> 0) k order by k collate "C")),
          array['apellido','colportor_id','estado','inscripcion_de_baja','inscripto_at','jornada_desde','nombre','ultimo_push_at'],
          'la fila de sin_zona solo suma jornada_desde (0224)');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 2. Con metas (hoy)
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
-- c1: metas de b1 (120) + b2 (60); b3 no tiene meta y b8 está de baja desde ayer: no figuran hoy.
--     avance: b1 10 + 5 - 2 devueltos (el p3 no es bonificable, la venta dada de baja no cuenta) = 13; b2 20 (la dada de baja no cuenta) = 33.
select is(pg_temp.ciudad(null, 'c1'), '180|33',
          'c1: la meta es la suma de las metas de b1 y b2; el avance, lo que ellos vendieron (vendidos menos devueltos, solo bonificables)');
-- c3: b7 tiene meta 40 y no vendió nada: la barra se muestra en 0 %.
select is(pg_temp.ciudad(null, 'c3'), '40|0', 'c3: con meta y sin ventas, el avance es 0 (no null: hay barra)');
select is(pg_temp.total(null), '220|33',
          'la campaña es la suma de sus ciudades (c1 + c3); b6, sin zona, no entra con su meta de 100 ni sus 50 libros');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 3. Sin metas: null
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.ciudad(null, 'c2'), 'null|null',
          'c2: uno sin beca (b4) y uno con meta 0 (b5): nadie tiene meta, las dos son null');
select is(pg_temp.ciudad(null, 'c4'), 'null|null', 'c4: una ciudad sin colportores: null');
select is((select jsonb_typeof(c.value -> 'meta_libros')
             from jsonb_array_elements(pg_temp.tab() -> 'ciudades') c(value)
            where (c.value ->> 'ciudad_id')::uuid = pg_temp.u('c2')),
          'null', 'la clave está y es null (no falta)');
select pg_temp.actuar_como_servidor();

-- Una campaña donde nadie tiene meta: el total también es null.
select pg_temp.actuar_como_servidor();
update public.campania_colportor set tipo_beca = null, meta_libros = null, meta_monto_ces = null
 where campania_id = pg_temp.u('e1');
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.total(null), 'null|null', 'sin ninguna meta en la campaña: meta y avance null en el total');
select is(pg_temp.ciudad(null, 'c1'), 'null|null', 'sin metas, c1 también null aunque vendieron muchos libros');
select pg_temp.actuar_como_servidor();
-- Se restituyen las metas del fixture.
update public.campania_colportor set tipo_beca = 'COMPLETA', meta_libros = x.meta, meta_monto_ces = 180000
  from (values ('b1', 120), ('b2', 60), ('b5', 0), ('b6', 100), ('b7', 40), ('b8', 50)) x(s, meta)
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u(x.s);

-- ---------------------------------------------------------------------------
-- 4. Un día anterior: lo vendido hasta el fin de ese día
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
-- hoy-5: todavía nada vendido (la primera venta de b1 es hoy-4 a las 00:00:00); b8 sigue inscripta.
select is(pg_temp.ciudad(pg_temp.hoy() - 5, 'c1'), '230|0', 'hoy-5: meta de b1 + b2 + b8, sin ventas todavía (avance 0)');
-- hoy-4: la venta de las 00:00:00 ya cuenta (10).
select is(pg_temp.ciudad(pg_temp.hoy() - 4, 'c1'), '230|10', 'hoy-4: cuenta la venta de b1 de las 00:00:00');
-- hoy-3: suma lo de b8 (6), que sigue inscripto ese día; b2 todavía no vendió.
select is(pg_temp.ciudad(pg_temp.hoy() - 3, 'c1'), '230|16', 'hoy-3: b1 10 + b8 6');
-- hoy-2: la venta de las 23:59:59 es de ese día (5 más), sin la devolución de ayer.
select is(pg_temp.ciudad(pg_temp.hoy() - 2, 'c1'), '230|21', 'hoy-2: la venta de las 23:59:59 cuenta, la devolución de ayer todavía no');
-- ayer: la devolución de ayer 12:00 resta 2; b8 se da de baja ayer 12:00 pero sigue inscripta ese día.
select is(pg_temp.ciudad(pg_temp.hoy() - 1, 'c1'), '230|19', 'ayer: restan las 2 devueltas ayer; b8 sigue contando (la baja es a las 12:00)');
select is(pg_temp.total(pg_temp.hoy() - 1), '270|19', 'el total de ayer es la suma de sus ciudades (c1 + c3)');
-- hoy: b8 ya no figura, ni su meta ni sus libros; b2 vendió 20.
select is(pg_temp.ciudad(pg_temp.hoy(), 'c1'), '180|33', 'hoy: b8 (de baja desde ayer) ya no figura; b2 suma sus 20');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 5. La cuenta de libros con tope de instante
-- ---------------------------------------------------------------------------
select ok(not has_function_privilege('authenticated', 'public.libros_bonificables_de_la_campania_hasta(uuid,uuid,timestamptz)', 'execute'),
          'libros_bonificables_de_la_campania_hasta es interna: authenticated no la ejecuta');
select ok(not has_function_privilege('anon', 'public.libros_bonificables_de_la_campania_hasta(uuid,uuid,timestamptz)', 'execute'),
          'anon tampoco');
select ok(not has_function_privilege('service_role', 'public.libros_bonificables_de_la_campania_hasta(uuid,uuid,timestamptz)', 'execute'),
          'service_role tampoco');
select is((select count(*)::int
             from pg_proc p, aclexplode(p.proacl) a
            where a.grantee = 0 and a.privilege_type = 'EXECUTE'
              and p.oid = 'public.libros_bonificables_de_la_campania_hasta(uuid,uuid,timestamptz)'::regprocedure),
          0, 'sin EXECUTE para PUBLIC');
select ok(not has_function_privilege('authenticated', 'public.libros_bonificables_de_la_campania(uuid,uuid)', 'execute'),
          'la de siempre sigue interna');
select is(public.libros_bonificables_de_la_campania(pg_temp.u('b1'), pg_temp.u('e1')), 13,
          'sin tope: b1 10 + 5 - 2 = 13, igual que antes');
select is(public.libros_bonificables_de_la_campania_hasta(pg_temp.u('b1'), pg_temp.u('e1'), 'infinity'::timestamptz),
          public.libros_bonificables_de_la_campania(pg_temp.u('b1'), pg_temp.u('e1')),
          'con tope infinito es la de siempre');
select is(public.libros_bonificables_de_la_campania_hasta(pg_temp.u('b1'), pg_temp.u('e1'), pg_temp.a(pg_temp.hoy() - 3, '00:00')), 10,
          'con tope: antes de hoy-3 solo la primera venta');
select is(public.libros_bonificables_de_la_campania_hasta(pg_temp.u('b1'), pg_temp.u('e1'), pg_temp.a(pg_temp.hoy(), '00:00')), 13,
          'con tope: antes de hoy cuentan las dos ventas y la devolución de ayer');
select is(public.libros_bonificables_de_la_campania_hasta(pg_temp.u('b1'), pg_temp.u('e1'), pg_temp.a(pg_temp.hoy() - 1, '00:00')), 15,
          'con tope: antes de ayer no resta todavía la devolución');
select is(public.libros_bonificables_de_la_campania_hasta(pg_temp.u('b3'), pg_temp.u('e1'), 'infinity'::timestamptz), 300,
          'b3: sus 300 se cuentan en la función (el tablero los deja fuera porque no tiene meta)');
select is(public.libros_bonificables_de_la_campania_hasta(pg_temp.u('b4'), pg_temp.u('e1'), 'infinity'::timestamptz), 0,
          'sin ventas: 0');

-- ---------------------------------------------------------------------------
-- 6. El resto del tablero no cambia (la función sigue sin escribir nada)
-- ---------------------------------------------------------------------------
select is((select count(*)::int from public.venta where colportor_id = pg_temp.u('b1')), 3, 'las ventas de b1 siguen siendo las 3 del fixture');
select is((select p.prosecdef from pg_proc p where p.oid = 'public.tablero_de_inicio(uuid,date)'::regprocedure),
          true, 'tablero_de_inicio sigue siendo SECURITY DEFINER');
select ok(has_function_privilege('authenticated', 'public.tablero_de_inicio(uuid,date)', 'execute')
          and not has_function_privilege('anon', 'public.tablero_de_inicio(uuid,date)', 'execute'),
          'tablero_de_inicio: authenticated la ejecuta y anon no');

select * from finish();
rollback;
