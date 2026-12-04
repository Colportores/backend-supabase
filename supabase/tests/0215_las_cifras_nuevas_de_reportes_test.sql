-- pgTAP · las cifras nuevas de Reportes (migración 0215, backend-supabase#331, seguimiento de #325, HU-REP-002)
-- ventas_por_ciudad_y_colportor() suma al final visitas, casas, "porcentajeRechazo", "porcentajeNoContesta" y bonificables:
--   · una casa con varias visitas cuenta UNA vez en `casas`, y los porcentajes se sacan de las casas (no de las visitas);
--   · cada casa cuenta según su ÚLTIMA visita del período (R4, docs#222 P4): un rechazo el lunes y una entrevista el jueves es
--     una casa, y por la entrevista; en un empate de instante gana el estado del mapa de número más chico;
--   · la VENTA es una visita más (puede ser la última) y la COBRANZA no cuenta ni como visita ni decide el estado de la casa;
--   · sin casas visitadas los porcentajes son null (no 0); las cantidades, 0;
--   · el edificio (varios espacios de una ubicación) es una casa;
--   · un período con solo visitas (sin ventas ni presentaciones) tiene su fila;
--   · los bonificables son los libros bonificables vendidos, con los de un combo, sin descontar devoluciones (brutos);
--   · lo de siempre (ventas, monto, presentaciones, la comparación) no cambia (lo cubre el test 0065).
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

-- Sufijos hex de dos caracteres (los de letras fuera de a-f dan 22P02).
create or replace function pg_temp.u(p_sufijo text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000215' || p_sufijo)::uuid
$$;

-- Las cifras nuevas de un colportor en un período: visitas|casas|% rechazo|% no contesta|bonificables (null = «-»).
create or replace function pg_temp.cifras(p_desde date, p_hasta date, p_agr text, p_inicio date, p_colp text)
returns text language sql as $$
  select coalesce((
    select format('%s|%s|%s|%s|%s', r.visitas, r.casas, coalesce(r."porcentajeRechazo"::text, '-'),
                  coalesce(r."porcentajeNoContesta"::text, '-'), r.bonificables)
      from public.ventas_por_ciudad_y_colportor(pg_temp.u('e1'), p_desde, p_hasta, p_agr) r
     where r.periodo_inicio = p_inicio and r.colportor_id = pg_temp.u(p_colp)), 'sin fila')
$$;

-- --- fixtures ------------------------------------------------------------------
-- a1 coordinador de la campaña e1 (03/08 a 30/09/2026, terminada: se lee igual).
-- Colportores (todos inscriptos desde el 01/08, zona Centro): b1 Ana (visitas de todos los casos), b2 Beto (ventas con libros
-- bonificables), b3 Carla (solo visitas, sin ventas), b4 Dora (vende una semana y la siguiente no hace nada).
-- b7 no está inscripto en la campaña.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'cifras215-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','b1','b2','b3','b4','b7']) s;
update public.usuario u set nombre = x.n, apellido = x.a
  from (values ('b1','Ana','Alfa'), ('b2','Beto','Bravo'), ('b3','Carla','Cruz'), ('b4','Dora','Duarte'), ('b7','Gabi','Gomez')) x(s, n, a)
 where u.id = pg_temp.u(x.s);
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'), ('b4','COLPORTOR'), ('b7','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;

insert into public.pais (id, nombre, iso_code) values (pg_temp.u('c0'), 'Pais cifras215', 'ZC');
insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro, zoom_inicial) values
  (pg_temp.u('c1'), 'Ciudad uno q215', 'Departamento de prueba', pg_temp.u('c0'), -34.91, -56.18, 13);
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'Cifras 215', 'VERANO', '2026-08-03', '2026-09-30', pg_temp.u('a1'));
insert into public.campania_ciudad (id, campania_id, ciudad_id) values (pg_temp.u('71'), pg_temp.u('e1'), pg_temp.u('c1'));
insert into public.zona (id, nombre, campania_ciudad_id, tipo_forma, color, poligono_geojson) values
  (pg_temp.u('d1'), 'Centro', pg_temp.u('71'), 'ESQUINAS', '#112233',
   '{"type":"Polygon","coordinates":[[[-56.19,-34.92],[-56.17,-34.92],[-56.17,-34.91],[-56.19,-34.91],[-56.19,-34.92]]]}'::jsonb);
insert into public.campania_colportor (campania_id, usuario_id, zona_id, created_at)
select pg_temp.u('e1'), pg_temp.u(s), pg_temp.u('d1'), '2026-08-01 10:00-03'
  from unnest(array['b1','b2','b3','b4']) s;
update public.campania_colportor_zona_historial h set desde = i.created_at
  from public.campania_colportor i where i.id = h.campania_colportor_id;

-- Las casas: f1..f6 son casas (un espacio cada una, 01..06); f7 es un edificio con dos departamentos (07 y 08).
insert into public.ubicacion (id, tipo, calle, numero, lat, lon, ciudad_id)
select pg_temp.u('f' || n), case when n = 7 then 'EDIFICIO' else 'CASA' end, 'Calle de prueba', n::text, -34.915, -56.18, pg_temp.u('c1')
  from generate_series(1, 7) n;
insert into public.espacio (id, ubicacion_id)
select pg_temp.u('0' || n), pg_temp.u('f' || n) from generate_series(1, 6) n;
insert into public.espacio (id, ubicacion_id, numero_depto) values
  (pg_temp.u('07'), pg_temp.u('f7'), '1A'), (pg_temp.u('08'), pg_temp.u('f7'), '1B');
-- Para las ventas: un vínculo persona-espacio en la casa 1.
insert into public.espacio_persona (id, espacio_id, persona_id) values (pg_temp.u('c3'), pg_temp.u('01'), pg_temp.u('c4'));

-- Visitas (colportor, espacio, instante, resultado, dada de baja). Semana 1 = lun 07/09 a dom 13/09; semana 2 = 14/09 a 20/09.
--   b1, lun 07/09: casa 1 RECHAZO 10:00; casa 2 RECHAZO 10:30; casa 3 NO_CONTESTO 11:00.
--   b1, mar 08/09: casa 2 RECHAZO otra vez 10:00; casa 4 NO_CONTESTO 10:30.
--   b1, mié 09/09: casa 4 VENTA 10:00 (la venta es una visita: es la última de la casa 4).
--   b1, jue 10/09: casa 1 ENTREVISTA 10:00 (después del rechazo del lunes: la casa 1 cuenta por la entrevista).
--   b1, sáb 12/09: casa 2 COBRANZA 10:00 (no cuenta: la casa 2 sigue en RECHAZO y en 2 visitas) y casa 5 COBRANZA (la casa 5 no
--       es una casa visitada); casa 3 RECHAZO 12:00 dada de baja (no cuenta: la casa 3 sigue en NO_CONTESTO).
--   b1, lun 14/09: casa 1 RECHAZO 09:00 (semana 2: una casa, un rechazo).
--   b1, lun 21/09: casa 6 RECHAZO y ENTREVISTA en el mismo instante 10:00 (gana el de número más chico del mapa: la entrevista).
--   b3, lun 28/09: edificio f7: 07 RECHAZO 10:00 y 08 NO_CONTESTO 11:00 (una casa, dos visitas; la última es NO_CONTESTO).
--   b3, lun 07/09: casa 6 RECHAZO (solo visitas, sin ventas ni presentaciones: el período igual tiene su fila).
--   b7: lun 07/09 casa 1 RECHAZO (no está inscripto: no cuenta). b1, fuera de la campaña: 20/07 y 02/10 casa 1 RECHAZO.
insert into public.visita (espacio_id, fecha, tipo_resultado, colportor_id, deleted_at)
select pg_temp.u(x.e), x.f::timestamptz, x.t, pg_temp.u(x.s), x.baja
  from (values
    ('b1', '01', '2026-09-07 10:00-03', 'RECHAZO',     null::timestamptz),
    ('b1', '02', '2026-09-07 10:30-03', 'RECHAZO',     null),
    ('b1', '03', '2026-09-07 11:00-03', 'NO_CONTESTO', null),
    ('b1', '02', '2026-09-08 10:00-03', 'RECHAZO',     null),
    ('b1', '04', '2026-09-08 10:30-03', 'NO_CONTESTO', null),
    ('b1', '04', '2026-09-09 10:00-03', 'VENTA',       null),
    ('b1', '01', '2026-09-10 10:00-03', 'ENTREVISTA',  null),
    ('b1', '02', '2026-09-12 10:00-03', 'COBRANZA',    null),
    ('b1', '05', '2026-09-12 10:30-03', 'COBRANZA',    null),
    ('b1', '03', '2026-09-12 12:00-03', 'RECHAZO',     now()),
    ('b1', '01', '2026-09-14 09:00-03', 'RECHAZO',     null),
    ('b1', '06', '2026-09-21 10:00-03', 'RECHAZO',     null),
    ('b1', '06', '2026-09-21 10:00-03', 'ENTREVISTA',  null),
    ('b1', '01', '2026-07-20 10:00-03', 'RECHAZO',     null),
    ('b1', '01', '2026-10-02 10:00-03', 'RECHAZO',     null),
    ('b3', '07', '2026-09-28 10:00-03', 'RECHAZO',     null),
    ('b3', '08', '2026-09-28 11:00-03', 'NO_CONTESTO', null),
    ('b3', '06', '2026-09-07 10:00-03', 'RECHAZO',     null),
    ('b7', '01', '2026-09-07 10:00-03', 'RECHAZO',     null)
  ) x(s, e, f, t, baja);

-- Los libros: p1 bonificable, p2 no. El combo d0 lleva 1 de p1 y 2 de p2 (componentes copiados de UNO).
insert into public.producto (id, nombre, categoria, es_bonificable) values
  (pg_temp.u('11'), 'Bonificable t215', 'BONIFICABLES', true),
  (pg_temp.u('12'), 'Comun t215', 'ESPIRITUALES', false);
insert into public.coleccion (id, nombre) values (pg_temp.u('d0'), 'Combo t215');
insert into public.producto_coleccion (id, producto_id, coleccion_id, cantidad) values
  (pg_temp.u('a1'), pg_temp.u('11'), pg_temp.u('d0'), 1), (pg_temp.u('a2'), pg_temp.u('12'), pg_temp.u('d0'), 2);

-- Ventas. b2, lun 07/09: una venta con 3 del p1 + 5 del p2 + 2 combos (cada uno trae 1 del p1) = 5 bonificables; y una venta dada de
-- baja con 10 del p1 (no cuenta). b2, lun 14/09: una venta sin libros bonificables. b4, lun 07/09: una venta (y nada la semana 14).
insert into public.venta (id, espacio_persona_id, numero_talonario, monto_total, fecha, colportor_id, deleted_at) values
  (pg_temp.u('81'), pg_temp.u('c3'), 'T-2151', 100000, '2026-09-07 10:00-03', pg_temp.u('b2'), null),
  (pg_temp.u('82'), pg_temp.u('c3'), 'T-2152', 100000, '2026-09-07 11:00-03', pg_temp.u('b2'), now()),
  (pg_temp.u('83'), pg_temp.u('c3'), 'T-2153', 100000, '2026-09-14 10:00-03', pg_temp.u('b2'), null),
  (pg_temp.u('84'), pg_temp.u('c3'), 'T-2154', 5000,   '2026-09-07 10:00-03', pg_temp.u('b4'), null);
insert into public.venta_item (id, venta_id, producto_id, coleccion_id, cantidad, precio_unitario, subtotal, componentes) values
  (pg_temp.u('91'), pg_temp.u('81'), pg_temp.u('11'), null, 3, 1000, 3000, null),
  (pg_temp.u('92'), pg_temp.u('81'), pg_temp.u('12'), null, 5, 1000, 5000, null),
  (pg_temp.u('93'), pg_temp.u('81'), null, pg_temp.u('d0'), 2, 5000, 10000,
   jsonb_build_array(jsonb_build_object('producto_id', pg_temp.u('11'), 'cantidad', 1),
                     jsonb_build_object('producto_id', pg_temp.u('12'), 'cantidad', 2))),
  (pg_temp.u('94'), pg_temp.u('82'), pg_temp.u('11'), null, 10, 1000, 10000, null),
  (pg_temp.u('95'), pg_temp.u('83'), pg_temp.u('12'), null, 4, 1000, 4000, null);
-- Una línea dada de baja de la venta 81: tampoco cuenta.
insert into public.venta_item (id, venta_id, producto_id, cantidad, precio_unitario, subtotal, deleted_at)
values (pg_temp.u('96'), pg_temp.u('81'), pg_temp.u('11'), 7, 1000, 7000, now());

-- ---------------------------------------------------------------------------
-- 1. La forma: las cinco columnas nuevas van al final, con los nombres de las columnas de Reportes (0212)
-- ---------------------------------------------------------------------------
select is((select p.proargnames[cardinality(p.proargnames) - 4:cardinality(p.proargnames)]
             from pg_proc p where p.oid = 'public.ventas_por_ciudad_y_colportor(uuid,date,date,text,uuid,uuid[])'::regprocedure),
          array['visitas','casas','porcentajeRechazo','porcentajeNoContesta','bonificables'],
          'las cinco columnas nuevas van al final, con los nombres de la 0212 (camelCase)');
select is((select pg_get_function_result('public.ventas_por_ciudad_y_colportor(uuid,date,date,text,uuid,uuid[])'::regprocedure)
             like '%, visitas integer, casas integer, "porcentajeRechazo" numeric, "porcentajeNoContesta" numeric, bonificables integer)'),
          true, 'visitas, casas y bonificables son enteros; los porcentajes, numéricos');

-- Los nombres de las columnas de Reportes que la función sirve son los de la lista que valida la 0212.
select is((select bool_and(public.error_de_preferencia_de_reporte(jsonb_build_array(c), '[]'::jsonb) is null)
             from unnest(array['visitas','casas','porcentajeRechazo','porcentajeNoContesta','bonificables']) c),
          true, 'las cinco son columnas conocidas de la preferencia de Reportes (0212)');

-- ---------------------------------------------------------------------------
-- 2. Las cuentas, por semana (permiso del coordinador de la campaña)
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));

-- Ana, semana 07/09: casas 1 (rechazo el lunes, entrevista el jueves: por la entrevista), 2 (dos rechazos: una casa),
-- 3 (no contestó) y 4 (no contestó y después VENTA: la venta es su última visita); la cobranza y la visita dada de baja no cuentan.
-- 7 visitas (1:2, 2:2, 3:1, 4:2), 4 casas, 1 de 4 rechazo (25 %) y 1 de 4 no contesta (25 %).
select is(pg_temp.cifras('2026-09-07', '2026-09-13', 'semana', '2026-09-07', 'b1'), '7|4|25.0|25.0|0',
          'Ana, semana 07/09: 7 visitas, 4 casas, 25 % rechazo (la casa 2) y 25 % no contesta (la casa 3)');
select is(pg_temp.cifras('2026-09-14', '2026-09-20', 'semana', '2026-09-14', 'b1'), '1|1|100.0|0.0|0',
          'Ana, semana 14/09: una casa visitada y rechazada: 100 % rechazo, 0 % no contesta (0, no null: hubo casas)');
select is(pg_temp.cifras('2026-09-21', '2026-09-27', 'semana', '2026-09-21', 'b1'), '2|1|0.0|0.0|0',
          'Ana, semana 21/09: rechazo y entrevista en el mismo instante: una casa, y por la entrevista (la de número más chico)');

-- Por día: la casa de cada día. El lunes 07/09: 3 casas (1 rechazo, 2 rechazo, 3 no contesta).
select is(pg_temp.cifras('2026-09-07', '2026-09-07', 'dia', '2026-09-07', 'b1'), '3|3|66.7|33.3|0',
          'Ana, lunes 07/09: 3 visitas, 3 casas, 2 de 3 rechazo (66,7 %) y 1 de 3 no contesta (33,3 %)');
-- El martes la casa 2 se rechaza otra vez y la 4 no contesta; el miércoles la 4 compra.
select is(pg_temp.cifras('2026-09-08', '2026-09-08', 'dia', '2026-09-08', 'b1'), '2|2|50.0|50.0|0', 'Ana, martes 08/09: 2 casas, 1 rechazo, 1 no contesta');
select is(pg_temp.cifras('2026-09-09', '2026-09-09', 'dia', '2026-09-09', 'b1'), '1|1|0.0|0.0|0',
          'Ana, miércoles 09/09: la VENTA es una visita: una casa, ni rechazo ni no contesta');

-- Por mes: los porcentajes NO son la suma de las semanas. En septiembre las casas 1..4 y 6 (la 5 solo tuvo cobranza), y cada
-- una cuenta por su última visita del mes: 1 = RECHAZO del 14/09 (después de la entrevista), 2 = RECHAZO, 3 = NO_CONTESTO,
-- 4 = VENTA, 6 = ENTREVISTA. Visitas: 7 de la semana 07/09 + 1 de la 14/09 + 2 de la 21/09 = 10.
select is(pg_temp.cifras('2026-09-01', '2026-09-30', 'mes', '2026-09-01', 'b1'), '10|5|40.0|20.0|0',
          'Ana, septiembre: 10 visitas, 5 casas distintas, 2 de 5 rechazo (casas 1 y 2) y 1 de 5 no contesta (casa 3)');

-- Otro colportor: Carla no vendió nada en la semana 07/09 y su única visita (un rechazo) igual da fila: 1 visita, 1 casa, 100 % rechazo.
select is(pg_temp.cifras('2026-09-07', '2026-09-13', 'semana', '2026-09-07', 'b3'), '1|1|100.0|0.0|0',
          'Carla, semana 07/09: solo una visita y sin ventas ni presentaciones, igual tiene su fila con sus cifras');
-- El edificio es una casa: dos departamentos, dos visitas, una casa; su última visita es el «no contestó» de las 11.
select is(pg_temp.cifras('2026-09-28', '2026-09-30', 'semana', '2026-09-28', 'b3'), '2|1|0.0|100.0|0',
          'Carla, semana 28/09: un edificio con dos departamentos visitados es una casa; cuenta por su última visita (no contestó)');

-- Quien no está inscripto en la campaña no figura; ni lo que cae fuera de las fechas de la campaña (20/07, 02/10).
select is(pg_temp.cifras('2026-09-07', '2026-09-13', 'semana', '2026-09-07', 'b7'), 'sin fila', 'quien no está inscripto no tiene fila');
select is((select count(*)::int from public.ventas_por_ciudad_y_colportor(pg_temp.u('e1'), '2026-07-13', '2026-07-19', 'semana')
            where colportor_id = pg_temp.u('b1') and visitas > 0), 0, 'una visita anterior al inicio de la campaña no cuenta');
select is((select count(*)::int from public.ventas_por_ciudad_y_colportor(pg_temp.u('e1'), '2026-09-28', '2026-10-04', 'semana')
            where colportor_id = pg_temp.u('b1') and visitas > 0), 0, 'ni una posterior al fin');

-- Sin visitas: las cantidades son 0 y los porcentajes, null (no 0). Dora vendió la semana 07/09 y no hizo nada la 14/09: esa
-- fila existe por la comparación y no tiene casas sobre las que calcular.
select is(pg_temp.cifras('2026-09-07', '2026-09-13', 'semana', '2026-09-07', 'b4'), '0|0|-|-|0',
          'Dora, semana 07/09: vendió pero no visitó casas: visitas y casas 0, porcentajes sin calcular (null)');
select is(pg_temp.cifras('2026-09-14', '2026-09-20', 'semana', '2026-09-14', 'b4'), '0|0|-|-|0',
          'Dora, semana 14/09: nada de nada: 0 visitas, 0 casas, porcentajes null y no 0');

-- ---------------------------------------------------------------------------
-- 3. Libros bonificables
-- ---------------------------------------------------------------------------
select is(pg_temp.cifras('2026-09-07', '2026-09-13', 'semana', '2026-09-07', 'b2'), '0|0|-|-|5',
          'Beto, semana 07/09: 3 libros + 2 combos de 1 libro cada uno = 5 bonificables (lo que no es bonificable, la venta dada de baja y la línea dada de baja no cuentan)');
select is(pg_temp.cifras('2026-09-14', '2026-09-20', 'semana', '2026-09-14', 'b2'), '0|0|-|-|0',
          'Beto, semana 14/09: una venta sin libros bonificables: 0');
select is(pg_temp.cifras('2026-09-07', '2026-09-07', 'dia', '2026-09-07', 'b2'), '0|0|-|-|5', 'y por día, lo mismo');
select is(pg_temp.cifras('2026-09-01', '2026-09-30', 'mes', '2026-09-01', 'b2'), '0|0|-|-|5', 'y por mes');

-- Brutos, como las ventas: una devolución de un bonificable no los baja (las devoluciones se muestran aparte, ADR-002).
select pg_temp.actuar_como_servidor();
insert into public.devolucion (id, venta_id, productos_devueltos, fecha_devolucion, colportor_id)
values (pg_temp.u('d1'), pg_temp.u('81'),
        jsonb_build_array(jsonb_build_object('producto_id', pg_temp.u('11'), 'cantidad', 1, 'venta_item_id', pg_temp.u('91'))),
        '2026-09-08 10:00-03', pg_temp.u('b2'));
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.cifras('2026-09-07', '2026-09-13', 'semana', '2026-09-07', 'b2'), '0|0|-|-|5',
          'una devolución no baja los bonificables vendidos (brutos, como las ventas y el monto)');

-- ---------------------------------------------------------------------------
-- 4. Lo que ya había no cambia: las ventas, el monto y las presentaciones de Ana siguen siendo las de siempre
-- ---------------------------------------------------------------------------
select is((select r.presentaciones::text || '|' || r.ventas::text
             from public.ventas_por_ciudad_y_colportor(pg_temp.u('e1'), '2026-09-07', '2026-09-13', 'semana') r
            where r.periodo_inicio = '2026-09-07' and r.colportor_id = pg_temp.u('b1')),
          '2|0', 'Ana, semana 07/09: 2 presentaciones (la VENTA del 09 y la ENTREVISTA del 10) y ninguna venta registrada');
select is((select r.ventas::text || '|' || r.monto_total::text
             from public.ventas_por_ciudad_y_colportor(pg_temp.u('e1'), '2026-09-07', '2026-09-13', 'semana') r
            where r.periodo_inicio = '2026-09-07' and r.colportor_id = pg_temp.u('b2')),
          '1|100000', 'Beto, semana 07/09: una venta de 100000 (la dada de baja no cuenta)');

-- Una semana con solo visitas no inventa períodos de comparación: la semana 14/09 de Carla (sin nada) no tiene fila.
select is(pg_temp.cifras('2026-09-14', '2026-09-20', 'semana', '2026-09-14', 'b3'), 'sin fila',
          'Carla, semana 14/09: sin actividad la semana anterior contable (solo una visita) no hay fila de comparación');

select pg_temp.actuar_como_servidor();
select * from finish();
rollback;
