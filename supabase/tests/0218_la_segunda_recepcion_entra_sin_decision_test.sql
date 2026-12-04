-- pgTAP · migración 0218 (backend-supabase#344, BACK-HU-STK-003): la segunda recepción entra aunque la coordinadora todavía
-- no haya decidido qué hacer con lo que faltó (decisión de Cristian del 03/12, «Llegó antes»).
--   1. Llega parte y llega todo SIN decisión (por sync.push como la colportora): suma al stock, deja el movimiento y el
--      evento pedido_faltante_llego, la deuda no cambia y la decisión queda sin tomar.
--   2. decidir_lo_que_no_llego después: decide solo sobre lo que sigue faltando (parcial) o da PE007 (llegó todo).
--   3. RC005 sigue saliendo por las otras dos causas: el pedido que no está RECIBIDO y la línea sin contar.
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
create or replace function pg_temp.actuar_como_anon() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'anon')::text, true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', 'anon', true);
  perform set_config('role', 'anon', true);
end $$;
-- Ids: usuarios 44b1.., productos 44d1.., pedidos 44a1.., líneas 44e1..; client_op_id: 44 + 2 caracteres hex.
create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-00000000' || '44' || p)::uuid;
$$;
create or replace function pg_temp.op(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000044' || p)::uuid;
$$;
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
declare
  v_restriccion text;
begin
  execute p_sql;
  return 'ok';
exception when others then
  get stacked diagnostics v_restriccion = constraint_name;
  return sqlstate || ' ' || coalesce(v_restriccion, '');
end $$;
create or replace function pg_temp.mensaje_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlerrm;
end $$;
create or replace function pg_temp.filas(p_sql text) returns integer language plpgsql as $$
declare
  v_n integer;
begin
  execute p_sql;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
create or replace function pg_temp.push1(p_op uuid, p_entidad text, p_tipo text, p_payload jsonb, p_version bigint default null)
returns jsonb language sql as $$
  select sync.push(jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
           'client_op_id', p_op, 'entity', p_entidad, 'op', p_tipo,
           'sync_version', p_version, 'payload', p_payload)))) -> 'results' -> 0;
$$;
-- Lo que sube el teléfono: el total de lo que llegó tarde de una línea.
create or replace function pg_temp.tarde(p_linea uuid, p_total integer) returns jsonb language sql as $$
  select jsonb_build_object('id', p_linea, 'cantidad_recibida_tarde', p_total);
$$;
-- Lo que lleva el pedido, como lo ve el servidor: estado / faltó / decisión / descontado / llegado tarde / devuelto.
create or replace function pg_temp.pedido(p_id uuid) returns text language sql as $$
  select p.estado || '/' || coalesce(p.monto_faltante::text, '-') || '/' || coalesce(p.faltante_decision, '-') || '/'
         || coalesce(p.monto_descontado::text, '-') || '/' || coalesce(p.monto_llegado_tarde::text, '-') || '/'
         || coalesce(p.monto_devuelto::text, '-')
    from public.pedido_casa_editora p where p.id = p_id;
$$;
-- La línea: cuánto contó la primera vez, cuánto llegó después y cuánto falta llegar.
create or replace function pg_temp.linea(p_id uuid) returns text language sql as $$
  select coalesce(i.cantidad_recibida::text, '-') || '/' || coalesce(i.cantidad_recibida_tarde::text, '-') || '/'
         || coalesce(i.falta_llegar::text, '-')
    from public.pedido_item i where i.id = p_id;
$$;
create or replace function pg_temp.stock(p_usuario uuid, p_producto uuid) returns text language sql as $$
  select coalesce((select s.cantidad_disponible::text from public.stock s
                    where s.usuario_id = p_usuario and s.producto_id = p_producto and s.deleted_at is null), '-');
$$;
create or replace function pg_temp.entradas(p_pedido uuid) returns text language sql as $$
  select coalesce(string_agg(m.cantidad::text, ',' order by m.fecha, m.cantidad, m.producto_id), '-')
    from public.movimiento_stock m where m.pedido_id = p_pedido and m.tipo = 'ENTRADA_PEDIDO';
$$;
create or replace function pg_temp.deuda(p_usuario uuid) returns bigint language sql as $$
  select coalesce((select deuda_total from public.cuenta_colportor where usuario_id = p_usuario), 0);
$$;
create or replace function pg_temp.eventos(p_tipo text, p_pedido uuid) returns integer language sql as $$
  select count(*)::int from auditoria.audit_log where event_type = p_tipo and fila_id = p_pedido;
$$;

-- --- fixtures (como postgres) --------------------------------------------------
-- b1: colportora inscripta en e1; c1 coordina e1. Producto d1 (1500).
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'antes44-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['b1','c1']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('b1','COLPORTOR'), ('c1','COORDINADOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'e1 antes44', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c1'));
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  (pg_temp.u('d1'), 'Libro uno antes44', 'ESPIRITUALES', 1500);

-- Pedidos RECIBIDOS con la decisión SIN tomar (faltante_decision null):
--   a1: 26 del libro, llegaron 25 (faltó 1 × 1500). a2: 3 del libro, llegaron 0 (faltaron 3 × 1500).
--   a3: DESPACHADO (todavía no confirmó). a4: RECIBIDO con una línea sin contar.
insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen, monto_faltante) values
  (pg_temp.u('a1'), pg_temp.u('b1'), 'RECIBIDO', 39000, 39000, 'COLPORTOR', 1500),
  (pg_temp.u('a2'), pg_temp.u('b1'), 'RECIBIDO', 4500, 4500, 'COLPORTOR', 4500),
  (pg_temp.u('a3'), pg_temp.u('b1'), 'DESPACHADO', 3000, 3000, 'COLPORTOR', null),
  (pg_temp.u('a4'), pg_temp.u('b1'), 'RECIBIDO', 1500, 1500, 'COLPORTOR', null);
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, cantidad_recibida, precio_unitario) values
  (pg_temp.u('e1'), pg_temp.u('a1'), pg_temp.u('d1'), 26, null, 25, 1500),
  (pg_temp.u('e2'), pg_temp.u('a2'), pg_temp.u('d1'), 3, null, 0, 1500),
  (pg_temp.u('e3'), pg_temp.u('a3'), pg_temp.u('d1'), 2, null, null, 1500),
  (pg_temp.u('e4'), pg_temp.u('a4'), pg_temp.u('d1'), 1, null, null, 1500);
insert into public.stock (usuario_id, producto_id, cantidad_disponible) values (pg_temp.u('b1'), pg_temp.u('d1'), 25);
insert into public.cuenta_colportor (usuario_id, deuda_total, dinero_por_cobrar)
select pg_temp.u('b1'),
       sum(coalesce(p.monto_autorizado, p.monto_total) - coalesce(p.monto_descontado, 0)), 0
  from public.pedido_casa_editora p
 where p.colportor_id = pg_temp.u('b1') and p.estado in ('AUTORIZADO', 'DESPACHADO', 'RECIBIDO');

select is(pg_temp.deuda(pg_temp.u('b1')), 48000::bigint, 'arranca con la deuda de sus cuatro pedidos (39000 + 4500 + 3000 + 1500)');

-- ---------------------------------------------------------------------------
-- 1. Llega lo que faltaba sin que la coordinadora haya decidido
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('01'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e1'), 1), 999) ->> 'outcome',
          'accepted', 'a1 sin decisión: llega el libro que faltaba y la confirmación entra (completo)');
select is(pg_temp.push1(pg_temp.op('02'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e2'), 1)) ->> 'outcome',
          'accepted', 'a2 sin decisión: llega 1 de los 3 que faltaban (parcial)');
select pg_temp.actuar_como_servidor();
select is(pg_temp.linea(pg_temp.u('e1')) || ' ' || pg_temp.linea(pg_temp.u('e2')), '25/1/0 0/1/2',
          'las líneas: a1 sin nada por llegar, a2 con 2 por llegar');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '27', 'los dos libros entran al stock (25 + 1 + 1)');
select is(pg_temp.entradas(pg_temp.u('a1')) || ' ' || pg_temp.entradas(pg_temp.u('a2')), '1 1', 'cada uno con su movimiento de entrada');
select is(pg_temp.pedido(pg_temp.u('a1')), 'RECIBIDO/1500/-/-/1500/-', 'a1: sin decisión, llegó lo que faltó y nada vuelve a la deuda');
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/4500/-/-/1500/-', 'a2: sin decisión, llegaron 1500 de los 4500 que faltaron');
select is(pg_temp.deuda(pg_temp.u('b1')), 48000::bigint, 'la deuda no cambia');
select is(pg_temp.eventos('pedido_faltante_llego', pg_temp.u('a1')) + pg_temp.eventos('pedido_faltante_llego', pg_temp.u('a2')), 2,
          'queda el evento pedido_faltante_llego de cada uno');
select is(pg_temp.eventos('pedido_faltante_devuelto_a_la_deuda', pg_temp.u('a1'))
          + pg_temp.eventos('pedido_faltante_devuelto_a_la_deuda', pg_temp.u('a2')), 0, 'y ninguno de devolución a la deuda');

-- Un reintento (el mismo total, otro client_op_id) o el mismo client_op_id no suman dos veces.
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('01'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e1'), 1), 999) ->> 'outcome', 'duplicate',
          'el mismo client_op_id: duplicate');
select is(pg_temp.push1(pg_temp.op('03'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e1'), 1)) ->> 'outcome', 'accepted',
          'el mismo total con otro client_op_id: éxito idempotente');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000044e1' $$),
          'ok', 'y por SQL directo también (sin decisión)');
select pg_temp.actuar_como_servidor();
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '27', 'no suma dos veces');
select is(pg_temp.entradas(pg_temp.u('a1')), '1', 'ni deja otro movimiento');

-- Lo de siempre sigue valiendo sin decisión: no más de lo que faltó, y el total no baja.
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('04'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e1'), 2)) ->> 'code', 'RC003',
          'más de lo que faltó (2 de 1): RC003');
select is(pg_temp.push1(pg_temp.op('05'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e1'), 0)) ->> 'code', '42501',
          'el total no baja: 42501');

-- ---------------------------------------------------------------------------
-- 2. La coordinadora decide después, solo sobre lo que sigue faltando
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000044a1', 'DESCONTAR') $$),
          'PE007 ', 'a1: si ya llegó todo, no hay nada que decidir: PE007');
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000044a1', 'ESPERAR') $$),
          'PE007 ', 'ni esperar: PE007');
select is((select to_jsonb(r) - 'decidido_en' from public.decidir_lo_que_no_llego(pg_temp.u('a2'), 'DESCONTAR') r),
          jsonb_build_object('pedido_id', pg_temp.u('a2'), 'estado', 'RECIBIDO', 'faltante_decision', 'DESCONTAR',
                             'monto_faltante', 4500, 'monto_descontado', 3000, 'ya_estaba', false),
          'a2: descuenta solo lo que sigue faltando (3000, no los 4500)');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/4500/DESCONTAR/3000/1500/-', 'el pedido queda con lo descontado y lo llegado');
select is(pg_temp.deuda(pg_temp.u('b1')), 45000::bigint, 'la deuda baja 3000, no 4500');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('06'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e2'), 3)) ->> 'outcome', 'accepted',
          'llegan los otros 2 después de la decisión');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/4500/DESCONTAR/3000/4500/3000', 'lo descontado vuelve a la deuda y el descuento queda');
select is(pg_temp.deuda(pg_temp.u('b1')), 48000::bigint, 'la deuda vuelve a 48000');

-- ---------------------------------------------------------------------------
-- 3. RC005 sigue saliendo por las otras dos causas
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('07'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e3'), 1)) ->> 'code', 'RC005',
          'un pedido todavía despachado (sin confirmar lo recibido): invalid RC005');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000044e3' $$),
          'Este pedido todavía no está recibido. Primero confirmá lo que recibiste y después, si algo llega más tarde, lo confirmás acá.',
          'con su aviso');
select is(pg_temp.push1(pg_temp.op('08'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e4'), 1)) ->> 'code', 'RC005',
          'una línea que no estaba contada: invalid RC005');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000044e4' $$),
          'Este producto no estaba contado en lo que recibiste, así que no hay nada que haya llegado tarde. Avisale a tu coordinador.',
          'con su aviso');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a3')) || ' ' || pg_temp.pedido(pg_temp.u('a4')), 'DESPACHADO/-/-/-/-/- RECIBIDO/-/-/-/-/-',
          'nada de lo rechazado dejó marcas');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '29', 'ni tocó el stock (27 + 2 de a2)');

select * from finish();
rollback;
