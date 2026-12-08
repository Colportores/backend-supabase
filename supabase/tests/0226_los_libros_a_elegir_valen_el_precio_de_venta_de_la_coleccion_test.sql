-- pgTAP · migración 0226 (backend-supabase#360, HU-CAT-009 y HU-VEN-001; pedido de Cristian del 08/12 y su
-- corrección del mismo día, p261208-03 y p261208-04):
--   1. coleccion.precio_de_los_libros_a_elegir: la columna, sus dos CHECK y que el pull la serializa.
--   2. El servidor rechaza (23514) un libro ELEGIDO cuyo precio de VENTA no es exactamente el de la colección:
--      el modificado de la ciudad gana al general, el de otro precio (más barato o más caro) cae, un libro sin
--      precio cae, la vigencia se mide en el día de la venta; lo fijo del combo nunca se rechaza.
--   3. Lo que NO rechaza: una colección sin precio de libros, un ítem dado de baja, un reenvío de lo mismo
--      aunque el precio del libro haya cambiado después, y una venta sin ciudad de campaña conocida.
--   4. El push: la venta con el libro equivocado vuelve invalid 23514 y el lote sigue.
--   5. Privilegios del trigger.
-- Va en una transacción.
begin;
select * from no_plan();

-- --- helpers -------------------------------------------------------------------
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
create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000360' || p)::uuid;
$$;
create or replace function pg_temp.h() returns date language sql as $$
  select public.hoy_montevideo();
$$;
-- SQLSTATE o 'ok' de lo que hace una sentencia (en subtransacción: no deja nada si falla).
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;
-- El mensaje de lo que hace una sentencia que falla.
create or replace function pg_temp.mensaje_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlerrm;
end $$;
create or replace function pg_temp.sobre() returns jsonb language sql as $$
  select jsonb_build_object('device_id', '01920000-0000-7000-8000-0000000360d0',
                            'app_version', '1.4.2', 'schema_version', 1);
$$;
create or replace function pg_temp.push(p_jobs jsonb) returns jsonb language sql as $$
  select public.sync_push(jsonb_build_object('device', pg_temp.sobre(), 'jobs', p_jobs));
$$;
create or replace function pg_temp.job(p_op text, p_entidad text, p_payload jsonb) returns jsonb language sql as $$
  select jsonb_build_object('client_op_id', pg_temp.u(p_op), 'entity', p_entidad, 'op', 'insert',
                            'sync_version', null, 'payload', p_payload);
$$;
create or replace function pg_temp.resultados(p_r jsonb) returns text[] language sql as $$
  select array_agg(e ->> 'outcome' order by i) from jsonb_array_elements(p_r -> 'results') with ordinality x(e, i);
$$;
create or replace function pg_temp.codigos(p_r jsonb) returns text[] language sql as $$
  select array_agg(coalesce(e ->> 'code', '-') order by i) from jsonb_array_elements(p_r -> 'results') with ordinality x(e, i);
$$;
-- Los componentes de un ítem: [{producto_id, cantidad}, …] a partir de pares «producto:cantidad».
create or replace function pg_temp.comp(variadic p_pares text[]) returns jsonb language sql as $$
  select jsonb_agg(jsonb_build_object('producto_id', pg_temp.u(split_part(x, ':', 1)),
                                      'cantidad', split_part(x, ':', 2)::int))
    from unnest(p_pares) x;
$$;
-- Inserta un ítem de combo (como postgres: el trigger no mira quién sube).
create or replace function pg_temp.item(p_id text, p_venta text, p_col text, p_comp jsonb) returns text language plpgsql as $$
begin
  insert into public.venta_item (id, venta_id, coleccion_id, cantidad, precio_unitario, subtotal, componentes)
  values (pg_temp.u(p_id), pg_temp.u(p_venta), pg_temp.u(p_col), 1, 1000, 1000, p_comp);
  return 'ok';
exception when others then
  return sqlstate;
end $$;

-- --- fixtures (como postgres) --------------------------------------------------
-- b1 es colportor inscripto en la campaña e1 (ciudad c1); b2 es colportor SIN inscripción.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'libros360-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['b1','b2']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('b1','COLPORTOR'), ('b2','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.pais (id, nombre, iso_code) values (pg_temp.u('c0'), 'Pais libros360', 'ZL');
insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro) values
  (pg_temp.u('c1'), 'Ciudad c1 libros360', 'Departamento de prueba', pg_temp.u('c0'), -34.90, -56.16),
  (pg_temp.u('c2'), 'Ciudad c2 libros360', 'Departamento de prueba', pg_temp.u('c0'), -34.50, -56.00);
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin) values
  (pg_temp.u('e1'), 'e1 libros360', 'VERANO', pg_temp.h() - 60, pg_temp.h() + 30);
insert into public.campania_ciudad (id, campania_id, ciudad_id) values
  (pg_temp.u('f1'), pg_temp.u('e1'), pg_temp.u('c1'));
-- b1 entró hace 50 días: las ventas de abajo (hoy y hace 30 días) caen dentro de su inscripción.
insert into public.campania_colportor (campania_id, usuario_id, zona_id, created_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), null, now() - interval '50 days');

-- Catálogo: seis libros y una revista.
--   A (11) 215000 general · B (12) 140700 general · C (13) 215000 general pero 100000 en la ciudad (gana)
--   D (14) sin precio · E (15) 215000 solo hasta hace 20 días · F (16) 215000 recién desde mañana
--   G (17) 999000 general pero 215000 en la ciudad (gana) · R (18) revista de 215000
insert into public.producto (id, nombre, categoria) values
  (pg_temp.u('11'), 'Libro A t360', 'ESPIRITUALES'),
  (pg_temp.u('12'), 'Libro B t360', 'ESPIRITUALES'),
  (pg_temp.u('13'), 'Libro C t360', 'ESPIRITUALES'),
  (pg_temp.u('14'), 'Libro D t360', 'ESPIRITUALES'),
  (pg_temp.u('15'), 'Libro E t360', 'ESPIRITUALES'),
  (pg_temp.u('16'), 'Libro F t360', 'ESPIRITUALES'),
  (pg_temp.u('17'), 'Libro G t360', 'ESPIRITUALES'),
  (pg_temp.u('18'), 'Revista R t360', 'REVISTAS');
insert into public.precio_general (id, producto_id, precio_venta, valido_desde, valido_hasta) values
  (pg_temp.u('21'), pg_temp.u('11'), 215000, pg_temp.h() - 100, null),
  (pg_temp.u('22'), pg_temp.u('12'), 140700, pg_temp.h() - 100, null),
  (pg_temp.u('23'), pg_temp.u('13'), 215000, pg_temp.h() - 100, null),
  (pg_temp.u('25'), pg_temp.u('15'), 215000, pg_temp.h() - 100, pg_temp.h() - 20),
  (pg_temp.u('26'), pg_temp.u('16'), 215000, pg_temp.h() + 1, null),
  (pg_temp.u('27'), pg_temp.u('17'), 999000, pg_temp.h() - 100, null),
  (pg_temp.u('28'), pg_temp.u('18'), 215000, pg_temp.h() - 100, null);
insert into public.precio_por_ciudad (id, producto_id, campania_ciudad_id, precio_venta, valido_desde, valido_hasta) values
  (pg_temp.u('33'), pg_temp.u('13'), pg_temp.u('f1'), 100000, pg_temp.h() - 100, null),
  (pg_temp.u('37'), pg_temp.u('17'), pg_temp.u('f1'), 215000, pg_temp.h() - 100, null);

-- Las colecciones:
--   d1 «Pamplona»: 2 libros a elegir de 215000, nada fijo
--   d2 «Receta»: 1 libro fijo (B, 140700) + 1 a elegir de 215000
--   d3 sin precio de libros: 2 libros a elegir de cualquier precio (como hasta hoy)
--   d4 un combo fijo (A y B), no deja elegir
insert into public.coleccion (id, nombre, libros_a_elegir, precio_de_los_libros_a_elegir) values
  (pg_temp.u('d1'), 'Pamplona t360', 2, 215000),
  (pg_temp.u('d2'), 'Receta t360', 1, 215000),
  (pg_temp.u('d3'), 'Libres t360', 2, null);
insert into public.coleccion (id, nombre) values (pg_temp.u('d4'), 'Fijo t360');
insert into public.producto_coleccion (id, producto_id, coleccion_id, cantidad) values
  (pg_temp.u('a1'), pg_temp.u('12'), pg_temp.u('d2'), 1),
  (pg_temp.u('a2'), pg_temp.u('11'), pg_temp.u('d4'), 1),
  (pg_temp.u('a3'), pg_temp.u('12'), pg_temp.u('d4'), 1);
insert into public.precio_general (id, coleccion_id, precio_venta, valido_desde) values
  (pg_temp.u('2a'), pg_temp.u('d1'), 400000, pg_temp.h() - 100),
  (pg_temp.u('2b'), pg_temp.u('d2'), 340000, pg_temp.h() - 100);

-- Casas: una en la ciudad de la campaña (c1) y otra en una ciudad que no es de la campaña (c2).
insert into public.ubicacion (id, tipo, lat, lon, ciudad_id) values
  (pg_temp.u('c8'), 'CASA', -34.88, -56.15, pg_temp.u('c1')),
  (pg_temp.u('d8'), 'CASA', -34.50, -56.00, pg_temp.u('c2'));
insert into public.espacio (id, ubicacion_id) values
  (pg_temp.u('c9'), pg_temp.u('c8')),
  (pg_temp.u('d9'), pg_temp.u('d8'));
insert into public.espacio_persona (id, espacio_id, persona_id) values
  (pg_temp.u('ca'), pg_temp.u('c9'), pg_temp.u('cb')),
  (pg_temp.u('da'), pg_temp.u('d9'), pg_temp.u('db'));

-- Las ventas (con motivo: los ítems suman más que el total, 0150). b0 hoy en c1 · b9 hace 30 días en c1 ·
-- b8 hoy en c1 de b2 (sin inscripción) · b7 hoy en c2 (ciudad fuera de la campaña) · b6 para el push.
insert into public.venta (id, espacio_persona_id, numero_talonario, monto_total, fecha, colportor_id, motivo_monto_manual) values
  (pg_temp.u('b0'), pg_temp.u('ca'), 'T-360-0', 1000, now(), pg_temp.u('b1'), 'fixture'),
  (pg_temp.u('b9'), pg_temp.u('ca'), 'T-360-9', 1000, now() - interval '30 days', pg_temp.u('b1'), 'fixture'),
  (pg_temp.u('b8'), pg_temp.u('ca'), 'T-360-8', 1000, now(), pg_temp.u('b2'), 'fixture'),
  (pg_temp.u('b7'), pg_temp.u('da'), 'T-360-7', 1000, now(), pg_temp.u('b1'), 'fixture');

-- ---------------------------------------------------------------------------
-- 1. La columna
-- ---------------------------------------------------------------------------
select has_column('public', 'coleccion', 'precio_de_los_libros_a_elegir', 'coleccion tiene precio_de_los_libros_a_elegir');
select col_type_is('public', 'coleccion', 'precio_de_los_libros_a_elegir', 'integer', 'es integer (centavos, como precio_venta)');
select col_is_null('public', 'coleccion', 'precio_de_los_libros_a_elegir', 'es opcional');
select col_hasnt_default('public', 'coleccion', 'precio_de_los_libros_a_elegir', 'y no tiene default');
select is((select precio_de_los_libros_a_elegir from public.coleccion where id = pg_temp.u('d4')), null,
          'una colección cargada sin decir nada no restringe (null)');
select is((select pg_get_constraintdef(oid) from pg_constraint
            where conrelid = 'public.coleccion'::regclass and conname = 'coleccion_precio_de_los_libros_a_elegir_forma'),
          'CHECK (((precio_de_los_libros_a_elegir IS NULL) OR (precio_de_los_libros_a_elegir >= 0)))',
          'no puede ser negativo');
select is((select pg_get_constraintdef(oid) from pg_constraint
            where conrelid = 'public.coleccion'::regclass and conname = 'coleccion_precio_de_los_libros_solo_si_elige'),
          'CHECK (((precio_de_los_libros_a_elegir IS NULL) OR (libros_a_elegir > 0)))',
          'y solo una colección que deja elegir libros lo lleva');
select is(pg_temp.error_de($$ insert into public.coleccion (id, nombre, libros_a_elegir, precio_de_los_libros_a_elegir)
     values ('01920000-0000-7000-8000-0000000360e1', 'x t360', 1, -1) $$), '23514', 'negativo: rechazado');
select is(pg_temp.error_de($$ insert into public.coleccion (id, nombre, libros_a_elegir, precio_de_los_libros_a_elegir)
     values ('01920000-0000-7000-8000-0000000360e1', 'x t360', 0, 215000) $$), '23514', 'con libros_a_elegir 0: rechazado');
select is(pg_temp.error_de($$ insert into public.coleccion (id, nombre, libros_a_elegir, precio_de_los_libros_a_elegir)
     values ('01920000-0000-7000-8000-0000000360e1', 'x t360', 1, 0) $$), 'ok', '0 vale (el misionero se entrega, no se vende)');
select is(pg_temp.error_de($$ update public.coleccion set libros_a_elegir = 0
      where id = '01920000-0000-7000-8000-0000000360d1' $$), '23514', 'una colección con precio de libros no puede pasar a 0 libros a elegir');
select is((select sync.expresion_json('public.coleccion'::regclass) like '%''precio_de_los_libros_a_elegir''%'), true,
          'el pull de coleccion la serializa: baja al teléfono');

-- ---------------------------------------------------------------------------
-- 2. El servidor rechaza el libro elegido que no vale ese precio de venta
-- ---------------------------------------------------------------------------
select is(pg_temp.item('31', 'b0', 'd1', pg_temp.comp('11:1', '11:1')), 'ok', 'Pamplona: dos veces el mismo libro de 215000 (A)');
select is(pg_temp.item('32', 'b0', 'd1', pg_temp.comp('11:2')), 'ok', 'o un solo elemento de cantidad 2');
select is(pg_temp.item('33', 'b0', 'd1', pg_temp.comp('11:1', '17:1')), 'ok',
          'un libro de otro precio general pero 215000 en la ciudad (G) vale: el modificado gana');
select is(pg_temp.item('34', 'b0', 'd1', pg_temp.comp('11:1', '18:1')), 'ok', 'la categoría no cuenta, solo el precio de venta (una revista de 215000)');
select is(pg_temp.item('35', 'b0', 'd1', pg_temp.comp('11:1', '12:1')), '23514', 'un libro MÁS BARATO (B, 140700): rechazado');
select is(pg_temp.item('36', 'b0', 'd1', pg_temp.comp('11:1', '13:1')), '23514',
          'un libro de 215000 general pero 100000 en la ciudad (C): rechazado, rige el precio de la ciudad');
select is(pg_temp.item('37', 'b0', 'd1', pg_temp.comp('14:2')), '23514', 'un libro sin precio de venta (D): no se ofrece, rechazado');
select is(pg_temp.item('38', 'b0', 'd1', pg_temp.comp('15:1', '11:1')), '23514', 'un libro cuyo precio de 215000 venció hace 20 días (E): rechazado hoy');
select is(pg_temp.item('39', 'b0', 'd1', pg_temp.comp('16:1', '11:1')), '23514', 'un libro cuyo precio de 215000 empieza mañana (F): rechazado hoy');
select is(pg_temp.item('3a', 'b0', 'd1', pg_temp.comp('01:1')), '23514', 'un producto que no existe: sin precio, rechazado');
select is(pg_temp.item('3b', 'b0', 'd1', pg_temp.comp('11:1', '11:1', '12:1')), '23514', 'uno bueno, uno bueno y uno malo: se rechaza todo');
-- «MÁS CARO» también cae: la igualdad es exacta, no «hasta». Se prueba con un libro de 215001 recién cargado.
insert into public.producto (id, nombre, categoria) values (pg_temp.u('19'), 'Libro H t360', 'ESPIRITUALES');
insert into public.precio_general (id, producto_id, precio_venta, valido_desde) values (pg_temp.u('29'), pg_temp.u('19'), 215001, pg_temp.h() - 100);
select is(pg_temp.item('3c', 'b0', 'd1', pg_temp.comp('19:1', '11:1')), '23514', 'un libro MÁS CARO por un centavo (H, 215001): rechazado, es igualdad exacta');
select is(pg_temp.mensaje_de($$ insert into public.venta_item (id, venta_id, coleccion_id, cantidad, precio_unitario, subtotal, componentes)
     values ('01920000-0000-7000-8000-0000000360ed', '01920000-0000-7000-8000-0000000360b0', '01920000-0000-7000-8000-0000000360d1',
             1, 1000, 1000, '[{"producto_id": "01920000-0000-7000-8000-000000036012", "cantidad": 1}]') $$),
          'Elegiste un libro que no vale $U 2150,00 (los libros de esta colección tienen que costar exactamente eso). Cambialo por uno de ese precio y guardá la venta de nuevo.',
          'el aviso dice qué pasó y qué hacer, con el precio en pesos');
select is((select count(*)::int from public.venta_item where venta_id = pg_temp.u('b0')), 4,
          'de los ítems de la venta b0 quedaron los 4 buenos (i1 a i4)');

-- Lo fijo del combo (el producto que es o fue parte fija) nunca se juzga; solo se juzgan los otros, los elegidos.
select is(pg_temp.item('41', 'b0', 'd2', pg_temp.comp('12:1', '11:1')), 'ok', 'Receta: lo fijo (B de 140700) + el libro elegido de 215000: bien');
select is(pg_temp.item('42', 'b0', 'd2', pg_temp.comp('12:1')), 'ok', 'solo lo fijo (la venta no cuenta cuántos se eligieron): bien');
select is(pg_temp.item('43', 'b0', 'd2', pg_temp.comp('12:2')), 'ok', 'lo fijo nunca se juzga, tampoco en otra cantidad (B de 140700 dos veces): bien');
select is(pg_temp.item('44', 'b0', 'd2', pg_temp.comp('12:1', '12:1')), 'ok', 'lo mismo en dos elementos');
select is(pg_temp.item('45', 'b0', 'd2', pg_temp.comp('12:1', '13:1')), '23514', 'lo fijo + un libro elegido de otro precio (C): rechazado');
select is(pg_temp.item('46', 'b0', 'd2', pg_temp.comp('11:1')), 'ok', 'si el teléfono no anotó lo fijo, el libro elegido bueno entra igual');
-- La composición fija cambia después de la venta (la 0056 deja subir y bajar la cantidad): la venta hecha conserva su historia.
update public.producto_coleccion set cantidad = 2 where id = pg_temp.u('a1');
select is(pg_temp.item('47', 'b0', 'd2', pg_temp.comp('12:2', '11:1')), 'ok', 'control: con el fijo B en 2, [B×2, A×1] entra');
update public.producto_coleccion set cantidad = 1 where id = pg_temp.u('a1');
select is(pg_temp.item('48', 'b0', 'd2', pg_temp.comp('12:2', '11:1')), 'ok',
          'Administración bajó el fijo B de 2 a 1: un teléfono con el catálogo de antes sube [B×2, A×1] y no se rechaza');
select is(pg_temp.error_de($$ update public.venta_item set componentes = '[{"producto_id": "01920000-0000-7000-8000-000000036012", "cantidad": 2}, {"producto_id": "01920000-0000-7000-8000-000000036017", "cantidad": 1}]'
      where id = '01920000-0000-7000-8000-000000036047' $$), 'ok',
          'y la venta hecha con el fijo de antes se puede corregir (cambiar el libro elegido por otro de 215000)');
select is(pg_temp.error_de($$ update public.venta_item set componentes = '[{"producto_id": "01920000-0000-7000-8000-000000036012", "cantidad": 2}, {"producto_id": "01920000-0000-7000-8000-000000036013", "cantidad": 1}]'
      where id = '01920000-0000-7000-8000-000000036047' $$), '23514', 'pero el libro elegido sigue juzgándose (C vale 100000 en la ciudad)');
update public.producto_coleccion set deleted_at = now() where id = pg_temp.u('a1');
select is(pg_temp.item('49', 'b0', 'd2', pg_temp.comp('12:1', '11:1')), 'ok', 'un fijo dado de baja del combo tampoco se juzga: la venta ya lo traía');
update public.producto_coleccion set deleted_at = null where id = pg_temp.u('a1');
-- Una colección que no deja elegir y las que no tienen precio de libros siguen como hasta hoy.
select is(pg_temp.item('51', 'b0', 'd3', pg_temp.comp('12:1', '14:1')), 'ok', 'una colección sin precio de libros: cualquier libro (como hasta hoy)');
select is(pg_temp.item('52', 'b0', 'd4', pg_temp.comp('11:1', '12:1')), 'ok', 'un combo fijo: sin cambios');
-- Un ítem de producto suelto no pasa por el trigger.
select is(pg_temp.error_de($$ insert into public.venta_item (id, venta_id, producto_id, cantidad, precio_unitario, subtotal)
     values ('01920000-0000-7000-8000-0000000360ee', '01920000-0000-7000-8000-0000000360b0',
             '01920000-0000-7000-8000-000000036012', 1, 140700, 140700) $$), 'ok', 'un producto suelto de cualquier precio: sin cambios');

-- ---------------------------------------------------------------------------
-- 3. Cuándo no rechaza
-- ---------------------------------------------------------------------------
-- La vigencia se mide el día de la VENTA: hace 30 días E valía 215000 y F todavía no.
select is(pg_temp.item('61', 'b9', 'd1', pg_temp.comp('15:1', '11:1')), 'ok', 'venta de hace 30 días: E tenía su precio de 215000 ese día');
select is(pg_temp.item('62', 'b9', 'd1', pg_temp.comp('16:1', '11:1')), '23514', 'y F todavía no lo tenía');
-- Sin contexto de campaña, el servidor no tiene con qué comparar y no pierde la venta.
select is(pg_temp.item('71', 'b8', 'd1', pg_temp.comp('12:1', '14:1')), 'ok', 'un colportor sin inscripción ese día: sin campaña, no rechaza');
select is(pg_temp.item('72', 'b7', 'd1', pg_temp.comp('12:1', '14:1')), 'ok', 'una casa en una ciudad que no es de la campaña: sin precios que comparar, no rechaza');

-- Un cambio de precio posterior no toca la venta hecha: reenviar lo mismo (o tocar otra columna) pasa.
update public.precio_general set precio_venta = 777000 where id = pg_temp.u('21');
select is(pg_temp.error_de($$ update public.venta_item set componentes = componentes
      where id = '01920000-0000-7000-8000-000000036031' $$), 'ok', 'reenviar los mismos componentes tras cambiar el precio del libro: no se rejuzga');
select is(pg_temp.error_de($$ update public.venta_item set cantidad = 2, subtotal = 2000
      where id = '01920000-0000-7000-8000-000000036031' $$), 'ok', 'cambiar otra columna del ítem tampoco');
select is(pg_temp.error_de($$ update public.venta_item set componentes = '[{"producto_id": "01920000-0000-7000-8000-000000036011", "cantidad": 2}]'
      where id = '01920000-0000-7000-8000-000000036031' $$), '23514', 'pero corregir los componentes con un libro que hoy vale otra cosa (A subió a 777000): rechazado');
select is(pg_temp.error_de($$ update public.venta_item set componentes = '[{"producto_id": "01920000-0000-7000-8000-000000036012", "cantidad": 2}]'
      where id = '01920000-0000-7000-8000-000000036032' $$), '23514', 'corregirlos con un libro más barato: rechazado');
update public.precio_general set precio_venta = 215000 where id = pg_temp.u('21');
-- Un ítem dado de baja no se juzga; y no se puede resucitar con un libro equivocado.
select is(pg_temp.error_de($$ update public.venta_item set deleted_at = now(), componentes = '[{"producto_id": "01920000-0000-7000-8000-000000036012", "cantidad": 2}]'
      where id = '01920000-0000-7000-8000-000000036032' $$), 'ok', 'dar de baja un ítem aunque sus componentes no cumplan: no se juzga');
select is(pg_temp.error_de($$ update public.venta_item set deleted_at = null
      where id = '01920000-0000-7000-8000-000000036032' $$), '23514', 'reactivarlo con esos componentes: rechazado');

-- ---------------------------------------------------------------------------
-- 4. El push
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
create temp table r_push on commit drop as
  select pg_temp.push(jsonb_build_array(
    pg_temp.job('f1', 'venta', jsonb_build_object('id', pg_temp.u('b6'), 'espacio_persona_id', pg_temp.u('ca'),
         'numero_talonario', 'PUSH-360', 'monto_total', 400000, 'fecha', now())),
    pg_temp.job('f2', 'venta_item', jsonb_build_object('id', pg_temp.u('81'), 'venta_id', pg_temp.u('b6'),
         'coleccion_id', pg_temp.u('d1'), 'cantidad', 1, 'precio_unitario', 400000, 'subtotal', 400000,
         'componentes', pg_temp.comp('11:1', '12:1'))),
    pg_temp.job('f3', 'venta_item', jsonb_build_object('id', pg_temp.u('82'), 'venta_id', pg_temp.u('b6'),
         'coleccion_id', pg_temp.u('d1'), 'cantidad', 1, 'precio_unitario', 400000, 'subtotal', 400000,
         'componentes', pg_temp.comp('11:1', '11:1'))))) as r;
grant select on r_push to authenticated;
select is(pg_temp.resultados((select r from r_push)), array['accepted', 'invalid', 'accepted'],
          'push: el ítem con el libro de otro precio vuelve invalid y el lote sigue');
select is(pg_temp.codigos((select r from r_push)), array['-', '23514', '-'], 'con 23514');
select pg_temp.actuar_como_servidor();
select is((select array_agg(id::text order by id) from public.venta_item where venta_id = pg_temp.u('b6')),
          array[pg_temp.u('82')::text], 'quedó solo el ítem bueno');

-- ---------------------------------------------------------------------------
-- 5. Privilegios del trigger
-- ---------------------------------------------------------------------------
select is(has_function_privilege('anon', 'public.tg_venta_item_libros_a_elegir_del_precio()', 'execute'), false, 'anon no la ejecuta');
select is(has_function_privilege('authenticated', 'public.tg_venta_item_libros_a_elegir_del_precio()', 'execute'), false, 'authenticated tampoco: la dispara el trigger');
select is((select prosecdef from pg_proc where oid = 'public.tg_venta_item_libros_a_elegir_del_precio()'::regprocedure), true,
          'es DEFINER: lee catálogo, venta y precios sin importar la RLS de quien sube');

select * from finish();
rollback;
