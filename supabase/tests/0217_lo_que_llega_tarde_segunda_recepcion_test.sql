-- pgTAP · migración 0217 (backend-supabase#341, BACK-HU-STK-003): lo que llega tarde, la segunda recepción por la
-- diferencia que quedó en espera o descontada.
--   1. La forma: columnas nuevas, triggers, privilegios, columnas del servidor y `falta_llegar` de cada línea.
--   2. Una diferencia en ESPERAR: llega parcial y después el resto (por sync.push como la colportora): suma al stock, deja
--      el movimiento y el evento, no toca la deuda ni lo que faltó, y un reintento no suma dos veces.
--   3. Lo que el servidor frena: RC003, RC005, 42501, 23514, la línea de otra.
--   4. Una diferencia DESCONTADA: lo que llega vuelve a la deuda con su propio registro y el descuento queda.
--   5. decidir_lo_que_no_llego sobre lo que sigue faltando (PE007, PE009, DESCONTAR del resto).
--   6. El saldo por pedido y la bandeja del panel.
-- Va en una transacción. El pull de lo nuevo, en 0217_lo_que_llega_tarde_pull_test.sql.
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
-- Ids: usuarios 35b1.., productos 35d1.., pedidos 35a1.., líneas 35e1..; client_op_id: 35 + 2 caracteres hex.
create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-00000000' || '35' || p)::uuid;
$$;
create or replace function pg_temp.op(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000035' || p)::uuid;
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
-- b1: colportora inscripta en e1; b2: inscripta en e2; c1 coordina e1; c2 coordina e2; ad es ADMIN.
-- Productos: d1 (1500), d2 (2000), d3 (100).
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'tarde35-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['b1','b2','c1','c2','ad']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('c1','COORDINADOR'), ('c2','COORDINADOR'), ('ad','ADMIN')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'e1 tarde35', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c1')),
  (pg_temp.u('e2'), 'e2 tarde35', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c2'));
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '10 days'),
  (pg_temp.u('e2'), pg_temp.u('b2'), now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  (pg_temp.u('d1'), 'Libro uno tarde35', 'ESPIRITUALES', 1500),
  (pg_temp.u('d2'), 'Revista dos tarde35', 'REVISTAS', 2000),
  (pg_temp.u('d3'), 'Libro tres tarde35', 'ESPIRITUALES', 100);

-- Pedidos RECIBIDOS ya con su decisión (un pedido que se carga ya recibido no pasa por las transiciones: lleva lo que se le
-- ponga). La colportora b1 tiene 3 del libro uno y nada de la revista dos.
--   a1 ESPERAR: 26 del libro uno (llegaron 25: faltó 1 × 1500) y 4 de la revista (llegaron 2: faltaron 2 × 2000) = 5500.
--   a2 DESCONTAR: 3 del libro uno (llegó 1: faltaron 2 × 1500 = 3000, todo descontado).
--   a3 sin decisión: 2 del libro uno (llegó 1: faltó 1 × 1500).
--   a4 DESPACHADO (todavía no confirmó). a5 de b2 en ESPERAR. a6 ESPERAR sin nada que faltara (5 de 5 del libro tres).
--   a7 ESPERAR con una línea sin contar. a8 por autorizar. a9 sin decisión: 3 del libro uno, llegaron 0 (faltaron 3 × 1500).
insert into public.stock (usuario_id, producto_id, cantidad_disponible) values (pg_temp.u('b1'), pg_temp.u('d1'), 3);
insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen,
                                        monto_faltante, faltante_decision, faltante_decidido_por, faltante_decidido_en,
                                        monto_descontado) values
  (pg_temp.u('a1'), pg_temp.u('b1'), 'RECIBIDO', 47000, 47000, 'COLPORTOR', 5500, 'ESPERAR', pg_temp.u('c1'), now() - interval '2 days', null),
  (pg_temp.u('a2'), pg_temp.u('b1'), 'RECIBIDO', 4500, 4500, 'COLPORTOR', 3000, 'DESCONTAR', pg_temp.u('c1'), now() - interval '2 days', 3000),
  (pg_temp.u('a3'), pg_temp.u('b1'), 'RECIBIDO', 3000, 3000, 'COLPORTOR', 1500, null, null, null, null),
  (pg_temp.u('a4'), pg_temp.u('b1'), 'DESPACHADO', 3000, 3000, 'COLPORTOR', null, null, null, null, null),
  (pg_temp.u('a5'), pg_temp.u('b2'), 'RECIBIDO', 3000, 3000, 'COLPORTOR', 1500, 'ESPERAR', pg_temp.u('c2'), now() - interval '2 days', null),
  (pg_temp.u('a6'), pg_temp.u('b1'), 'RECIBIDO', 500, 500, 'COLPORTOR', 100, 'ESPERAR', pg_temp.u('c1'), now() - interval '2 days', null),
  (pg_temp.u('a7'), pg_temp.u('b1'), 'RECIBIDO', 100, 100, 'COLPORTOR', 100, 'ESPERAR', pg_temp.u('c1'), now() - interval '2 days', null),
  (pg_temp.u('a8'), pg_temp.u('b1'), 'PENDIENTE_AUTORIZACION', 0, null, 'COLPORTOR', null, null, null, null, null),
  (pg_temp.u('a9'), pg_temp.u('b1'), 'RECIBIDO', 4500, 4500, 'COLPORTOR', 4500, null, null, null, null);
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, cantidad_recibida, precio_unitario) values
  (pg_temp.u('e1'), pg_temp.u('a1'), pg_temp.u('d1'), 27, 26, 25, 1500),
  (pg_temp.u('e2'), pg_temp.u('a1'), pg_temp.u('d2'), 4, null, 2, 2000),
  (pg_temp.u('e3'), pg_temp.u('a2'), pg_temp.u('d1'), 3, null, 1, 1500),
  (pg_temp.u('e4'), pg_temp.u('a3'), pg_temp.u('d1'), 2, null, 1, 1500),
  (pg_temp.u('e5'), pg_temp.u('a4'), pg_temp.u('d1'), 2, null, null, 1500),
  (pg_temp.u('e6'), pg_temp.u('a5'), pg_temp.u('d1'), 2, null, 1, 1500),
  (pg_temp.u('e7'), pg_temp.u('a6'), pg_temp.u('d3'), 5, null, 5, 100),
  (pg_temp.u('e9'), pg_temp.u('a7'), pg_temp.u('d3'), 1, null, null, 100),
  (pg_temp.u('ea'), pg_temp.u('a9'), pg_temp.u('d1'), 3, null, 0, 1500);
-- a2 salió hace dos días (un pedido que se carga ya recibido no pasa por la transición: la marca se pone a mano).
update public.pedido_casa_editora set despachado_en = now() - interval '2 days' where id = pg_temp.u('a2');
-- La deuda de b1 es la suma de sus pedidos autorizados, descontado lo que se descontó.
insert into public.cuenta_colportor (usuario_id, deuda_total, dinero_por_cobrar)
select pg_temp.u('b1'),
       sum(coalesce(p.monto_autorizado, p.monto_total) - coalesce(p.monto_descontado, 0)), 0
  from public.pedido_casa_editora p
 where p.colportor_id = pg_temp.u('b1') and p.estado in ('AUTORIZADO', 'DESPACHADO', 'RECIBIDO');

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select has_column('public', 'pedido_item', c, 'pedido_item.' || c) from unnest(array['cantidad_recibida_tarde', 'recibido_tarde_en', 'falta_llegar']) c;
select has_column('public', 'pedido_casa_editora', c, 'pedido_casa_editora.' || c)
  from unnest(array['monto_llegado_tarde', 'monto_devuelto']) c;
select has_trigger('public', 'pedido_item', 'pedido_item_llego_tarde', 'trigger que suma al stock lo que llegó tarde');
select has_trigger('public', 'pedido_item', 'pedido_item_recibido_falta_llegar', 'trigger de falta_llegar');
select has_trigger('public', 'pedido_item', 'pedido_item_alta_sin_lo_que_llego_tarde', 'trigger del alta');
select is((select columnas_servidor @> array['monto_llegado_tarde', 'monto_devuelto'] from sync.entidad where nombre = 'pedido_casa_editora'),
          true, 'lo llegado tarde y lo devuelto son del servidor (columnas_servidor del pedido)');
select is((select columnas_servidor @> array['falta_llegar'] from sync.entidad where nombre = 'pedido_item'),
          true, 'falta_llegar es del servidor');
select is((select columnas_servidor @> array['cantidad_recibida_tarde'] from sync.entidad where nombre = 'pedido_item'),
          false, 'cantidad_recibida_tarde la manda el teléfono');
select is(has_function_privilege('anon', 'public.pedido_no_acepta_lo_que_llego_tarde(uuid)', 'execute'), false,
          'el ayudante de la línea no lo ejecuta anon');
select is(has_column_privilege('authenticated', 'public.pedido_item', 'cantidad_recibida_tarde', 'update'), true,
          'la dueña actualiza cantidad_recibida_tarde de la línea');
select is(has_column_privilege('authenticated', 'public.pedido_item', 'recibido_tarde_en', 'update'), true,
          'y la hora de la llegada (la manda el teléfono)');
select is(has_column_privilege('authenticated', 'public.pedido_item', 'falta_llegar', 'update'), false, 'y no falta_llegar');
select is(has_column_privilege('authenticated', 'public.pedido_casa_editora', 'monto_llegado_tarde', 'update'), false,
          'ni lo llegado tarde del pedido');
select is(has_column_privilege('authenticated', 'public.pedido_casa_editora', 'monto_devuelto', 'update'), false,
          'ni lo devuelto a la deuda');
select is(pg_temp.linea(pg_temp.u('e1')) || ' ' || pg_temp.linea(pg_temp.u('e2')) || ' ' || pg_temp.linea(pg_temp.u('e5'))
          || ' ' || pg_temp.linea(pg_temp.u('ea')),
          '25/-/1 2/-/2 -/-/- 0/-/3',
          'falta_llegar sale de lo que se cargó: despachado − recibido (la reducida cuenta lo autorizado), vacía si no se contó');

-- ---------------------------------------------------------------------------
-- 2. Una diferencia en ESPERAR: llega de a poco
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
-- Llega 1 de los 2 que faltaban de la revista, aunque la versión que trae el teléfono no sea la del servidor.
select is(pg_temp.push1(pg_temp.op('01'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e2'), 1), 999) ->> 'outcome',
          'accepted', 'llega 1 de los 2 que faltaban de la revista: se acepta sin comparar versión');
select pg_temp.actuar_como_servidor();
select is(pg_temp.linea(pg_temp.u('e2')), '2/1/1', 'la línea: contó 2, llegó 1 después, falta llegar 1');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d2')), '1', 'la revista entra al stock de la colportora');
select is(pg_temp.entradas(pg_temp.u('a1')), '1', 'con un movimiento de entrada por lo que llegó');
select is((select abs(extract(epoch from now() - recibido_tarde_en)) < 5 from public.pedido_item where id = pg_temp.u('e2')), true,
          'sin hora del teléfono, la de la llegada es la del servidor');
select is((select count(*)::int from public.movimiento_stock m join public.pedido_item i on i.id = pg_temp.u('e2')
            where m.pedido_id = pg_temp.u('a1') and m.fecha = i.recibido_tarde_en), 1, 'y el movimiento de stock lleva esa hora');
select is(pg_temp.pedido(pg_temp.u('a1')), 'RECIBIDO/5500/ESPERAR/-/2000/-',
          'el pedido: lo que faltó no cambia, llegaron 2000 (1 × 2000), nada devuelto');
select is(pg_temp.deuda(pg_temp.u('b1')), 59600::bigint, 'la deuda ya estaba cargada y no cambia');
select is(pg_temp.eventos('pedido_faltante_llego', pg_temp.u('a1')), 1, 'queda el evento pedido_faltante_llego');
select is((select (metadata ->> 'unidades') || '/' || (metadata ->> 'monto_llegado') || '/' || (metadata ->> 'faltante_decision')
             from auditoria.audit_log where event_type = 'pedido_faltante_llego' and fila_id = pg_temp.u('a1')),
          '1/2000/ESPERAR', 'con lo que llegó y la decisión');

select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('01'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e2'), 1), 999) ->> 'outcome',
          'duplicate', 'el mismo client_op_id: duplicate');
select is(pg_temp.push1(pg_temp.op('02'), 'pedido_item', 'update',
                        pg_temp.tarde(pg_temp.u('e2'), 1) || jsonb_build_object('recibido_tarde_en', now() - interval '1 day')) ->> 'outcome',
          'accepted', 'el mismo total con otro client_op_id y otra hora: éxito idempotente');
select pg_temp.actuar_como_servidor();
select is((select abs(extract(epoch from now() - recibido_tarde_en)) < 5 from public.pedido_item where id = pg_temp.u('e2')), true,
          'y la hora queda la primera');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d2')), '1', 'no suma dos veces');
select is(pg_temp.entradas(pg_temp.u('a1')), '1', 'ni deja otro movimiento');

select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('03'), 'pedido_item', 'update',
                        pg_temp.tarde(pg_temp.u('e2'), 2) || jsonb_build_object('recibido_tarde_en', now() - interval '3 hours')) ->> 'outcome',
          'accepted', 'llega el segundo de la revista (el total pasa de 1 a 2), con la hora de su teléfono (hace 3 h)');
select pg_temp.actuar_como_servidor();
select is((select abs(extract(epoch from (now() - interval '3 hours') - recibido_tarde_en)) < 5 from public.pedido_item where id = pg_temp.u('e2')),
          true, 'la línea guarda la hora de la última llegada');
select is((select count(*)::int from public.movimiento_stock m join public.pedido_item i on i.id = pg_temp.u('e2')
            where m.pedido_id = pg_temp.u('a1') and m.fecha = i.recibido_tarde_en), 1, 'el movimiento nuevo lleva esa hora y el anterior queda con la suya');
select is(pg_temp.linea(pg_temp.u('e2')), '2/2/0', 'la línea ya no tiene nada por llegar');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d2')), '2', 'el stock suma solo la diferencia (1 + 1)');
select is(pg_temp.entradas(pg_temp.u('a1')), '1,1', 'un movimiento por cada vez, sin tocar los anteriores');
select is(pg_temp.pedido(pg_temp.u('a1')), 'RECIBIDO/5500/ESPERAR/-/4000/-', 'llegaron 4000 de los 5500 que faltaron');

select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('0f'), 'pedido_item', 'update',
                        pg_temp.tarde(pg_temp.u('e1'), 1) || jsonb_build_object('recibido_tarde_en', now() + interval '1 hour')) ->> 'code',
          'RC004', 'una hora de llegada futura: invalid RC004');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1, recibido_tarde_en = now() + interval '1 day'
                               where id = '01920000-0000-7000-8000-0000000035e1' $$),
          'La hora en que confirmaste lo que llegó no es válida (no puede ser futura ni anterior al despacho del pedido). Revisá la fecha y la hora de tu teléfono y volvé a confirmar.',
          'con el aviso de qué hacer');
select is(pg_temp.push1(pg_temp.op('04'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e1'), 1)) ->> 'outcome',
          'accepted', 'llega el libro que faltaba (1 de 1)');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a1')), 'RECIBIDO/5500/ESPERAR/-/5500/-', 'llegó todo lo que faltaba: 5500 de 5500');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '4', 'el libro uno: 3 + 1');
select is(pg_temp.deuda(pg_temp.u('b1')), 59600::bigint, 'y la deuda sigue igual: ya la tenía cargada');
select is(pg_temp.eventos('pedido_faltante_llego', pg_temp.u('a1')), 3, 'un evento por cada llegada');

-- ---------------------------------------------------------------------------
-- 3. Lo que el servidor frena
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('10'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e2'), 3)) ->> 'code',
          'RC003', 'más de lo que faltaba (3 de 2 que faltaron): invalid RC003');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 3 where id = '01920000-0000-7000-8000-0000000035e2' $$),
          'No podés confirmar más de lo que faltaba: de este producto faltaban como máximo 2 en total.',
          'con el máximo en el aviso');
select is(pg_temp.push1(pg_temp.op('11'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e2'), 1)) ->> 'code',
          '42501', 'un total menor al ya confirmado: invalid 42501 (no se baja)');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035e2' $$),
          'Lo que llegó después de este producto ya está confirmado y no se baja. Si te equivocaste, avisale a tu coordinador.',
          'y el aviso dice qué hacer');
select is(pg_temp.push1(pg_temp.op('12'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e2'), -1)) ->> 'code',
          '23514', 'un total negativo: invalid 23514');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = null where id = '01920000-0000-7000-8000-0000000035e2' $$),
          '42501 ', 'vaciarlo después de confirmado tampoco: 42501');
select is(pg_temp.push1(pg_temp.op('13'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e7'), 1)) ->> 'code',
          'RC003', 'una línea a la que no le faltó nada: invalid RC003');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035e7' $$),
          'De este producto no faltaba nada: no hay nada que confirmar como llegado.', 'con su aviso');
select is(pg_temp.push1(pg_temp.op('14'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e4'), 1)) ->> 'code',
          'RC005', 'con la decisión sin tomar: invalid RC005');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035e4' $$),
          'Tu coordinador todavía no decidió qué hacer con lo que faltó de este pedido. Cuando lo decida vas a poder confirmar lo que llegó.',
          'con el aviso de qué hacer');
select is(pg_temp.push1(pg_temp.op('15'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e5'), 1)) ->> 'code',
          'RC005', 'un pedido todavía despachado (sin confirmar lo recibido): invalid RC005');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035e5' $$),
          'Este pedido todavía no está recibido. Primero confirmá lo que recibiste y después, si algo llega más tarde, lo confirmás acá.',
          'con su aviso');
select is(pg_temp.push1(pg_temp.op('16'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e9'), 1)) ->> 'code',
          'RC005', 'una línea que no estaba contada: invalid RC005');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035e9' $$),
          'Este producto no estaba contado en lo que recibiste, así que no hay nada que haya llegado tarde. Avisale a tu coordinador.',
          'con su aviso');
select is(pg_temp.push1(pg_temp.op('17'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e6'), 1)) ->> 'outcome',
          'invalid', 'la línea de un pedido ajeno no existe para quien la manda: invalid');
select is(pg_temp.filas($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035e6' $$), 0,
          'el SQL directo sobre la línea ajena no toca nada (RLS)');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1, cantidad_recibida = 1 where id = '01920000-0000-7000-8000-0000000035ea' $$),
          '42501 ', 'lo recibido y lo que llegó tarde no cambian en la misma subida: 42501');
select is(pg_temp.error_de($$ update public.pedido_item set falta_llegar = 0 where id = '01920000-0000-7000-8000-0000000035ea' $$),
          '42501 ', 'falta_llegar no la escribe el teléfono (permission denied)');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set monto_llegado_tarde = 1 where id = '01920000-0000-7000-8000-0000000035a3' $$),
          '42501 ', 'ni lo llegado tarde del pedido');
select pg_temp.actuar_como_anon();
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035ea' $$),
          '42501 ', 'anon no cambia nada');
-- El alta ignora lo que llegó tarde: una línea nace sin eso.
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('18'), 'pedido_item', 'insert',
                        jsonb_build_object('id', pg_temp.u('eb'), 'pedido_id', pg_temp.u('a8'), 'producto_id', pg_temp.u('d1'),
                                           'cantidad', 2, 'cantidad_recibida_tarde', 5)) ->> 'outcome',
          'accepted', 'una línea nueva con cantidad_recibida_tarde en el alta se acepta');
select pg_temp.actuar_como_servidor();
select is(pg_temp.linea(pg_temp.u('eb')), '-/-/-', 'y nace sin contar y sin nada que haya llegado');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '4', 'sin tocar el stock');
select is(pg_temp.pedido(pg_temp.u('a3')) || ' ' || pg_temp.pedido(pg_temp.u('a4')), 'RECIBIDO/1500/-/-/-/- DESPACHADO/-/-/-/-/-',
          'nada de lo rechazado dejó marcas en los pedidos');
-- Por el servidor, una línea que baja el total o que está en un pedido sin recibir no se acepta.
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 0 where id = '01920000-0000-7000-8000-0000000035e2' $$),
          '23514 pedido_item_cantidad_recibida_tarde_no_baja', 'por el servidor, el total tampoco baja');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1 where id = '01920000-0000-7000-8000-0000000035e5' $$),
          '23514 pedido_item_lo_que_llego_tarde_en_pedido_recibido', 'ni una línea de un pedido que no está recibido');

-- ---------------------------------------------------------------------------
-- 4. Una diferencia DESCONTADA: lo que llega vuelve a la deuda y el descuento queda
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('1f'), 'pedido_item', 'update',
                        pg_temp.tarde(pg_temp.u('e3'), 1) || jsonb_build_object('recibido_tarde_en', now() - interval '5 days')) ->> 'code',
          'RC004', 'una hora de llegada anterior al despacho (salió hace 2 días): invalid RC004');
select is(pg_temp.push1(pg_temp.op('20'), 'pedido_item', 'update',
                        pg_temp.tarde(pg_temp.u('e3'), 1) || jsonb_build_object('recibido_tarde_en', now() - interval '1 day')) ->> 'outcome',
          'accepted', 'llega 1 de los 2 libros que se habían descontado, con la hora de ayer (sube un día después)');
select pg_temp.actuar_como_servidor();
select is((select abs(extract(epoch from (now() - interval '1 day') - recibido_tarde_en)) < 5 from public.pedido_item where id = pg_temp.u('e3')),
          true, 'una confirmación que sube un día después entra con su hora de entonces');
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/3000/DESCONTAR/3000/1500/1500',
          'el pedido: lo descontado queda (3000), llegaron 1500 y 1500 volvieron a la deuda');
select is(pg_temp.deuda(pg_temp.u('b1')), 61100::bigint, 'la deuda sube 1500: 59600 + 1500');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '5', 'el libro entra al stock (4 + 1)');
select is(pg_temp.eventos('pedido_faltante_devuelto_a_la_deuda', pg_temp.u('a2')), 1, 'queda su propio evento');
select is((select (metadata ->> 'unidades') || '/' || (metadata ->> 'monto_devuelto') || '/' || (metadata ->> 'monto_descontado')
             from auditoria.audit_log where event_type = 'pedido_faltante_devuelto_a_la_deuda' and fila_id = pg_temp.u('a2')),
          '1/1500/3000', 'con lo que llegó, lo devuelto y lo que estaba descontado');
select is(pg_temp.eventos('pedido_faltante_llego', pg_temp.u('a2')), 0, 'y no el de la espera');
select is((select deuda from public.cuenta_deuda_historial where usuario_id = pg_temp.u('b1') order by desde desc, id desc limit 1),
          61100::bigint, 'el historial de la deuda tiene el movimiento que la devuelve');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is((select (mi_deuda ->> 'deuda_total')::bigint || '/' || (mi_deuda ->> 'suma_de_saldos')::bigint
             from (select public.mi_deuda_con_la_casa_editora() as mi_deuda) x),
          '61100/61100', 'la suma de los saldos por pedido sigue dando la deuda: monto_autorizado − descontado + devuelto');
select is(pg_temp.push1(pg_temp.op('21'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e3'), 2)) ->> 'outcome',
          'accepted', 'llega el otro');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/3000/DESCONTAR/3000/3000/3000', 'ya volvió todo lo descontado, y el descuento queda');
select is(pg_temp.deuda(pg_temp.u('b1')), 62600::bigint, 'la deuda vuelve a lo que era sin el descuento (+ 1500 más)');
select is(pg_temp.linea(pg_temp.u('e3')), '1/2/0', 'la línea no tiene nada por llegar');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('22'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('e3'), 3)) ->> 'code',
          'RC003', 'y no puede llegar más de lo que faltó');

-- ---------------------------------------------------------------------------
-- 5. decidir_lo_que_no_llego sobre lo que sigue faltando
-- ---------------------------------------------------------------------------
-- a1 (esperaba y ya llegó todo): no hay nada que descontar ni esperar de más.
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000035a1', 'DESCONTAR') $$),
          'PE007 ', 'si ya llegó todo lo que se esperaba, descontar es PE007');
select is((select r.ya_estaba from public.decidir_lo_que_no_llego(pg_temp.u('a1'), 'ESPERAR') r), true,
          'repetir ESPERAR sigue siendo ya_estaba');
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000035a2', 'ESPERAR') $$),
          'PE009 ', 'lo descontado, aunque ya haya vuelto a la deuda, no pasa a esperar: PE009');
select is((select r.ya_estaba from public.decidir_lo_que_no_llego(pg_temp.u('a2'), 'DESCONTAR') r), true,
          'y repetir DESCONTAR es ya_estaba, sin volver a bajar la deuda');
select pg_temp.actuar_como_servidor();
select is(pg_temp.deuda(pg_temp.u('b1')), 62600::bigint, 'la deuda sigue como estaba');

-- a3 sin decisión: llega algo por el servidor (SQL a mano) y la coordinadora decide sobre lo que queda.
update public.pedido_item set cantidad_recibida_tarde = 1 where id = pg_temp.u('e4');
select is(pg_temp.pedido(pg_temp.u('a3')), 'RECIBIDO/1500/-/-/1500/-', 'por el servidor entra aunque no haya decisión: llegó lo que faltaba');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000035a3', 'DESCONTAR') $$),
          'PE007 ', 'sin nada por llegar, no hay qué decidir: PE007');

-- a9 sin decisión: faltaban 3 libros, llega 1 por el servidor, la coordinadora descuenta lo que sigue faltando (2) y después
-- llegan los otros 2 por la colportora.
select pg_temp.actuar_como_servidor();
update public.pedido_item set cantidad_recibida_tarde = 1 where id = pg_temp.u('ea');
select is(pg_temp.pedido(pg_temp.u('a9')), 'RECIBIDO/4500/-/-/1500/-', 'a9: de los 4500 que faltaron ya llegaron 1500');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is((select to_jsonb(r) - 'decidido_en' from public.decidir_lo_que_no_llego(pg_temp.u('a9'), 'DESCONTAR') r),
          jsonb_build_object('pedido_id', pg_temp.u('a9'), 'estado', 'RECIBIDO', 'faltante_decision', 'DESCONTAR',
                             'monto_faltante', 4500, 'monto_descontado', 3000, 'ya_estaba', false),
          'c1 descuenta solo lo que sigue faltando (3000, no los 4500)');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a9')), 'RECIBIDO/4500/DESCONTAR/3000/1500/-', 'el pedido queda con lo descontado y lo llegado');
select is(pg_temp.deuda(pg_temp.u('b1')), 59600::bigint, 'la deuda baja 3000, no 4500 (lo que ya llegó no se descuenta)');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('30'), 'pedido_item', 'update', pg_temp.tarde(pg_temp.u('ea'), 3)) ->> 'outcome',
          'accepted', 'llegan los otros 2 (el total pasa de 1 a 3)');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a9')), 'RECIBIDO/4500/DESCONTAR/3000/4500/3000',
          'llegó todo (4500) y vuelve a la deuda lo que se había descontado (3000), no lo que llegó antes');
select is(pg_temp.deuda(pg_temp.u('b1')), 62600::bigint, 'la deuda: 59600 + 3000');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '10', 'el stock del libro: 6 + 1 (e4, a mano) + 3 (a9)');

-- ---------------------------------------------------------------------------
-- 6. El saldo por pedido y la bandeja del panel
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
select is((select (mi_deuda ->> 'deuda_total')::bigint || '/' || (mi_deuda ->> 'suma_de_saldos')::bigint
             from (select public.mi_deuda_con_la_casa_editora() as mi_deuda) x),
          '62600/62600', 'después de todo, la suma de los saldos por pedido da la deuda total');

select pg_temp.actuar_como(pg_temp.u('c1'));
select is((select r.unidades_recibidas || '/' || r.unidades_por_llegar || '/' || r.monto_faltante || '/' || r.monto_llegado_tarde
                  || '/' || coalesce(r.monto_devuelto::text, '-') || '/' || r.monto_por_llegar
             from public.pedidos_de_campania(pg_temp.u('e1')) r where r.pedido_id = pg_temp.u('a1')),
          '30/0/5500/5500/-/0', 'la bandeja ve el pedido uno con todo lo que faltaba ya llegado (30 unidades recibidas)');
select is((select r.unidades_recibidas || '/' || r.unidades_por_llegar || '/' || r.monto_por_llegar || '/' || r.monto_devuelto
             from public.pedidos_de_campania(pg_temp.u('e1')) r where r.pedido_id = pg_temp.u('a2')),
          '3/0/0/3000', 'y el descontado, con lo devuelto');
select is((select r.unidades_por_llegar || '/' || r.monto_por_llegar
             from public.pedidos_de_campania(pg_temp.u('e1')) r where r.pedido_id = pg_temp.u('a6')),
          '0/100', 'uno en el que nada llegó tarde: lo que faltó sigue faltando (monto_por_llegar 100, sin unidades por llegar: la línea estaba entera)');
select is((select r.monto_por_llegar is null and r.unidades_por_llegar is null and r.monto_llegado_tarde is null
             from public.pedidos_de_campania(pg_temp.u('e1')) r where r.pedido_id = pg_temp.u('a4')),
          true, 'y uno que no está recibido no trae nada de eso');
select is((select jsonb_agg(jsonb_build_array(r.cantidad_recibida, r.cantidad_recibida_tarde, r.falta_llegar) order by r.producto_nombre)
             from public.pedido_lineas(pg_temp.u('a1')) r),
          '[[25, 1, 0], [2, 2, 0]]'::jsonb, 'las líneas (por nombre) traen lo recibido, lo que llegó tarde y lo que falta llegar');
select is((select bool_and(r.recibido_tarde_en is not null) from public.pedido_lineas(pg_temp.u('a1')) r), true,
          'y cuándo llegó (la hora de la última llegada)');

select * from finish();
rollback;
