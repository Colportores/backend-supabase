-- pgTAP · migración 0216 (backend-supabase#334, BACK-HU-STK-009): confirmar lo recibido de un pedido despachado.
--   1. La forma: columnas nuevas, triggers, privilegios, columnas del servidor y quién ejecuta la RPC.
--   2. Las marcas: despachado_en y recibido_en las pone el servidor.
--   3. Por sync.push como la colportora: las líneas primero y el pedido al final, sin comparar versión; lo que valida
--      el servidor (RC001 a RC003, 42501, 23514) y la idempotencia; suma al stock y deja el movimiento y el evento.
--   4. Sin pasar por el teléfono (el servidor): una línea sin contar cuenta entera.
--   5. decidir_lo_que_no_llego: descontar, esperar, repetir y los errores.
--   6. El saldo por pedido (mi_deuda_con_la_casa_editora) y la bandeja del panel.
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
-- Ids: usuarios 34b1.., productos 34d1.., pedidos 34a1.., líneas 34e1..; client_op_id: 34 + 2 caracteres hex.
create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-00000000' || '34' || p)::uuid;
$$;
create or replace function pg_temp.op(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000034' || p)::uuid;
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
-- Lo que sube el teléfono: una línea con lo recibido, y el pedido.
create or replace function pg_temp.recibida(p_linea uuid, p_cantidad integer) returns jsonb language sql as $$
  select jsonb_build_object('id', p_linea, 'cantidad_recibida', p_cantidad);
$$;
create or replace function pg_temp.confirma(p_pedido uuid, p_extra jsonb default '{}'::jsonb) returns jsonb language sql as $$
  select jsonb_build_object('id', p_pedido, 'estado', 'RECIBIDO') || p_extra;
$$;
-- «recibido_en no nulo / monto faltante / decisión / descontado» de un pedido, como lo ve el servidor.
create or replace function pg_temp.pedido(p_id uuid) returns text language sql as $$
  select p.estado || '/' || (p.recibido_en is not null)::text || '/' || coalesce(p.monto_faltante::text, '-') || '/'
         || coalesce(p.faltante_decision, '-') || '/' || coalesce(p.monto_descontado::text, '-')
    from public.pedido_casa_editora p where p.id = p_id;
$$;
create or replace function pg_temp.stock(p_usuario uuid, p_producto uuid) returns text language sql as $$
  select coalesce((select s.cantidad_disponible::text from public.stock s
                    where s.usuario_id = p_usuario and s.producto_id = p_producto and s.deleted_at is null), '-');
$$;
create or replace function pg_temp.entradas(p_pedido uuid) returns text language sql as $$
  select coalesce(string_agg(m.cantidad::text, ',' order by m.cantidad, m.producto_id), '-')
    from public.movimiento_stock m where m.pedido_id = p_pedido and m.tipo = 'ENTRADA_PEDIDO';
$$;
create or replace function pg_temp.deuda(p_usuario uuid) returns bigint language sql as $$
  select coalesce((select deuda_total from public.cuenta_colportor where usuario_id = p_usuario), 0);
$$;

-- --- fixtures (como postgres) --------------------------------------------------
-- b1: colportora inscripta en e1; b2: inscripta en e2; c1 coordina e1; c2 coordina e2; ad es ADMIN.
-- Productos: d1 (1500), d2 (2000), d3 (100).
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'recibido34-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['b1','b2','c1','c2','ad']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('c1','COORDINADOR'), ('c2','COORDINADOR'), ('ad','ADMIN')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'e1 recibido34', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c1')),
  (pg_temp.u('e2'), 'e2 recibido34', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c2'));
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '10 days'),
  (pg_temp.u('e2'), pg_temp.u('b2'), now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  (pg_temp.u('d1'), 'Libro uno recibido34', 'ESPIRITUALES', 1500),
  (pg_temp.u('d2'), 'Revista dos recibido34', 'REVISTAS', 2000),
  (pg_temp.u('d3'), 'Libro tres recibido34', 'ESPIRITUALES', 100);

-- La deuda de b1 es la suma de sus pedidos autorizados (12000 + 3000 + 1500 + 1000) y tiene 3 del libro uno.
insert into public.cuenta_colportor (usuario_id, deuda_total, dinero_por_cobrar) values (pg_temp.u('b1'), 17500, 0);
insert into public.stock (usuario_id, producto_id, cantidad_disponible) values (pg_temp.u('b1'), pg_temp.u('d1'), 3);
-- Y una fila de stock del libro tres dada de baja con 40: cuenta como cero, no suma.
insert into public.stock (usuario_id, producto_id, cantidad_disponible, deleted_at) values (pg_temp.u('b1'), pg_temp.u('d3'), 40, now());

-- p1 despachado (con una línea reducida: pidió 5, se autorizó 4), p2 despachado (se contará en cero), p3 autorizado,
-- p4 despachado de b2, p5 cancelado, p6 por autorizar y p7 despachado que lo recibe el servidor sin contar.
insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen, motivo_rechazo) values
  (pg_temp.u('a1'), pg_temp.u('b1'), 'DESPACHADO', 12500, 12000, 'COLPORTOR', null),
  (pg_temp.u('a2'), pg_temp.u('b1'), 'DESPACHADO', 3000, 3000, 'COLPORTOR', null),
  (pg_temp.u('a3'), pg_temp.u('b1'), 'AUTORIZADO', 1500, 1500, 'COLPORTOR', null),
  (pg_temp.u('a4'), pg_temp.u('b2'), 'DESPACHADO', 1500, 1500, 'COLPORTOR', null),
  (pg_temp.u('a5'), pg_temp.u('b1'), 'CANCELADO', 1500, null, 'COLPORTOR', null),
  (pg_temp.u('a6'), pg_temp.u('b1'), 'PENDIENTE_AUTORIZACION', 0, null, 'COLPORTOR', null),
  (pg_temp.u('a7'), pg_temp.u('b1'), 'DESPACHADO', 1000, 1000, 'COLPORTOR', null);
-- p1 salió hace dos días (un pedido que se carga ya despachado no pasa por la transición: la marca se pone a mano).
update public.pedido_casa_editora set despachado_en = now() - interval '2 days' where id = pg_temp.u('a1');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, precio_unitario) values
  (pg_temp.u('e1'), pg_temp.u('a1'), pg_temp.u('d1'), 5, 4, 1500),
  (pg_temp.u('e2'), pg_temp.u('a1'), pg_temp.u('d2'), 2, null, 2000),
  (pg_temp.u('e3'), pg_temp.u('a1'), pg_temp.u('d3'), 20, null, 100),
  (pg_temp.u('e4'), pg_temp.u('a2'), pg_temp.u('d1'), 2, null, 1500),
  (pg_temp.u('e5'), pg_temp.u('a3'), pg_temp.u('d1'), 1, null, 1500),
  (pg_temp.u('e6'), pg_temp.u('a4'), pg_temp.u('d1'), 1, null, 1500),
  (pg_temp.u('e7'), pg_temp.u('a7'), pg_temp.u('d3'), 10, null, 100),
  (pg_temp.u('ec'), pg_temp.u('a6'), pg_temp.u('d2'), 1, null, 2000);

-- Tres pedidos despachados con la línea ya contada en 0 (no mueven el stock) para las horas de recepción que no son
-- creíbles: a8 (hora futura) y a9 (anterior al despacho: salió hace 2 días), y uno que sube 5 días después (aa: salió hace
-- 7 días).
insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen) values
  (pg_temp.u('a8'), pg_temp.u('b1'), 'DESPACHADO', 0, null, 'COLPORTOR'),
  (pg_temp.u('a9'), pg_temp.u('b1'), 'DESPACHADO', 0, null, 'COLPORTOR'),
  (pg_temp.u('aa'), pg_temp.u('b1'), 'DESPACHADO', 0, null, 'COLPORTOR');
update public.pedido_casa_editora set despachado_en = now() - interval '2 days' where id = pg_temp.u('a9');
update public.pedido_casa_editora set despachado_en = now() - interval '7 days' where id = pg_temp.u('aa');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_recibida, precio_unitario) values
  (pg_temp.u('e9'), pg_temp.u('a8'), pg_temp.u('d3'), 1, 0, 100),
  (pg_temp.u('ea'), pg_temp.u('a9'), pg_temp.u('d3'), 1, 0, 100),
  (pg_temp.u('eb'), pg_temp.u('aa'), pg_temp.u('d3'), 1, 0, 100);

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select has_column('public', 'pedido_casa_editora', c, 'pedido_casa_editora.' || c)
  from unnest(array['despachado_en', 'recibido_en', 'monto_faltante', 'monto_descontado', 'faltante_decision',
                    'faltante_decidido_por', 'faltante_decidido_en']) c;
select has_trigger('public', 'pedido_casa_editora', 'pedido_casa_editora_marcas_de_la_entrega', 'trigger de las marcas');
select has_trigger('public', 'pedido_casa_editora', 'pedido_casa_editora_recibido_suma_al_stock', 'trigger que suma al stock');
select has_trigger('public', 'pedido_item', 'pedido_item_recibido_del_cliente', 'trigger de lo recibido de la línea');
select is((select columnas_servidor @> array['despachado_en', 'monto_faltante', 'monto_descontado',
                                              'faltante_decision', 'faltante_decidido_por', 'faltante_decidido_en']
             from sync.entidad where nombre = 'pedido_casa_editora'),
          true, 'el despacho y lo que no llegó son del servidor (columnas_servidor del pedido)');
select is((select columnas_servidor @> array['recibido_en'] from sync.entidad where nombre = 'pedido_casa_editora'),
          false, 'la hora de recepción la manda el teléfono (decisión del 30/11)');
select is((select columnas_servidor @> array['cantidad_recibida'] from sync.entidad where nombre = 'pedido_item'),
          false, 'cantidad_recibida ya no es del servidor: la manda el teléfono');
select is((select array_agg(p.policyname::text order by p.policyname)
             from pg_policies p where p.schemaname = 'public' and p.tablename = 'pedido_item'),
          array['pedido_item_insert_propio', 'pedido_item_select', 'pedido_item_update_propio'],
          'pedido_item: lectura, alta y cambio de la dueña; sin DELETE');
select is(has_function_privilege('authenticated', 'public.decidir_lo_que_no_llego(uuid, text)', 'execute'), true,
          'decidir_lo_que_no_llego: authenticated la ejecuta');
select is(has_function_privilege('anon', 'public.decidir_lo_que_no_llego(uuid, text)', 'execute'), false, 'anon no');
select is(has_function_privilege('public', 'public.decidir_lo_que_no_llego(uuid, text)', 'execute'), false, 'PUBLIC no');
select is(has_function_privilege('anon', 'public.pedido_no_acepta_lo_recibido(uuid)', 'execute'), false,
          'el ayudante de la línea tampoco lo ejecuta anon');
select is(has_column_privilege('authenticated', 'public.pedido_item', 'cantidad_recibida', 'update'), true,
          'la dueña actualiza cantidad_recibida de la línea');
select is(has_column_privilege('authenticated', 'public.pedido_item', 'precio_unitario', 'update'), false,
          'y no el precio');
select is(has_column_privilege('authenticated', 'public.pedido_casa_editora', 'recibido_en', 'update'), true,
          'el teléfono actualiza la hora de recepción');
select is(has_column_privilege('authenticated', 'public.pedido_casa_editora', 'monto_faltante', 'update'), false,
          'ni lo que faltó del pedido');
select is(has_column_privilege('authenticated', 'public.pedido_casa_editora', 'monto_descontado', 'update'), false,
          'ni lo descontado');

-- ---------------------------------------------------------------------------
-- 2. Las marcas de la entrega
-- ---------------------------------------------------------------------------
select is((select (despachado_en is null)::text || '/' || (recibido_en is null)::text
             from public.pedido_casa_editora where id = pg_temp.u('a2')),
          'true/true', 'un pedido que se carga ya DESPACHADO queda como lo cargaron: sin marcas (no pasó por la transición)');
select is((select despachado_en is null from public.pedido_casa_editora where id = pg_temp.u('a3')), true,
          'uno autorizado no tiene despachado_en');
update public.pedido_casa_editora set estado = 'DESPACHADO' where id = pg_temp.u('a3');
select is((select abs(extract(epoch from now() - despachado_en)) < 5 from public.pedido_casa_editora where id = pg_temp.u('a3')),
          true, 'al pasar a DESPACHADO el servidor guarda cuándo');
update public.pedido_casa_editora set estado = 'AUTORIZADO', despachado_en = null where id = pg_temp.u('a3');
select is((select estado from public.pedido_casa_editora where id = pg_temp.u('a3')), 'AUTORIZADO',
          'el servidor lo devuelve a autorizado (para probar que el teléfono no lo recibe)');

-- ---------------------------------------------------------------------------
-- 3. Por sync.push, como la colportora: las líneas primero y el pedido al final
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));

-- Una línea con lo recibido, aunque la versión que trae el teléfono no sea la del servidor (no compara versión).
select is(pg_temp.push1(pg_temp.op('01'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 3), 999) ->> 'outcome',
          'accepted', 'la línea con lo recibido (3 de 4) se acepta sin comparar versión');
select is(pg_temp.push1(pg_temp.op('02'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 3), 12345) ->> 'outcome',
          'accepted', 'lo mismo con otro client_op_id: éxito idempotente');
select is(pg_temp.push1(pg_temp.op('01'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 3), 999) ->> 'outcome',
          'duplicate', 'el mismo client_op_id: duplicate');
select is(pg_temp.push1(pg_temp.op('03'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 2)) ->> 'code',
          '42501', 'otra cantidad después de confirmada: invalid 42501 («después no se cambia»)');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida = 2 where id = '01920000-0000-7000-8000-0000000034e1' $$),
          'Lo que recibiste de este producto ya está confirmado y después no se cambia. Si falta algo, avisale a tu coordinador.',
          'y el aviso dice qué hacer');
select is(pg_temp.push1(pg_temp.op('04'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e2'), 3)) ->> 'code',
          'RC003', 'más de lo despachado (3 de 2): invalid RC003');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida = 3 where id = '01920000-0000-7000-8000-0000000034e2' $$),
          'No podés confirmar más de lo que te mandaron: de este producto vinieron como máximo 2 en el pedido.',
          'con el máximo en el aviso');
select is(pg_temp.push1(pg_temp.op('05'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 5)) ->> 'code',
          '42501', 'la línea reducida: el tope es lo autorizado (4), no lo pedido; ya confirmada, 42501 antes que RC003');
select is(pg_temp.push1(pg_temp.op('06'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e2'), -1)) ->> 'code',
          '23514', 'una cantidad negativa: invalid 23514');
select is(pg_temp.push1(pg_temp.op('07'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a1'))) ->> 'code',
          'RC002', 'el pedido con líneas sin contar no se confirma: invalid RC002');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000034a1' $$),
          'Falta contar algún producto del pedido. Contá todos y volvé a confirmar lo recibido.', 'con el aviso de qué hacer');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a1')), 'DESPACHADO/false/-/-/-', 'y el pedido sigue despachado, sin nada a medias');
select is(pg_temp.entradas(pg_temp.u('a1')), '-', 'sin movimientos de stock');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '3', 'ni stock sumado');
select pg_temp.actuar_como(pg_temp.u('b1'));

select is(pg_temp.push1(pg_temp.op('08'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e2'), 2)) ->> 'outcome',
          'accepted', 'se cuenta la segunda línea (2 de 2)');
select is(pg_temp.push1(pg_temp.op('09'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e3'), 18)) ->> 'outcome',
          'accepted', 'y la tercera (18 de 20)');
select pg_temp.actuar_como(pg_temp.u('b1'));
-- El pedido, con la hora de su teléfono y lo que decide el servidor: eso se descarta.
select is(pg_temp.push1(pg_temp.op('0a'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('a1'), jsonb_build_object('monto_faltante', 1, 'recibido_en', now() - interval '1 hour',
                                                                            'monto_descontado', 1500, 'faltante_decision', 'DESCONTAR')),
                        777) ->> 'outcome',
          'accepted', 'el pedido RECIBIDO se acepta sin comparar versión, aunque el payload traiga lo que decide el servidor');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a1')), 'RECIBIDO/true/1700/-/-',
          'RECIBIDO: lo que faltó lo calcula el servidor (1 × 1500 + 0 + 2 × 100 = 1700), sin decisión');
select is((select abs(extract(epoch from (now() - interval '1 hour') - recibido_en)) < 5
             from public.pedido_casa_editora where id = pg_temp.u('a1')),
          true, 'la hora de la recepción es la que mandó el teléfono (hace 1 h)');
select is((select count(*)::int from public.movimiento_stock m join public.pedido_casa_editora p on p.id = m.pedido_id
            where p.id = pg_temp.u('a1') and m.fecha = p.recibido_en), 3, 'y los movimientos de entrada llevan esa hora');
select is(pg_temp.entradas(pg_temp.u('a1')), '2,3,18', 'un movimiento de entrada por línea (2, 3 y 18)');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '6', 'el libro uno: 3 + 3 recibidos');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d2')), '2', 'el dos: la fila de stock nace con lo recibido');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d3')), '18', 'y el tres: 18 (la fila de stock dada de baja con 40 cuenta como cero)');
select is((select count(*)::int from auditoria.audit_log where event_type = 'pedido_recibido' and fila_id = pg_temp.u('a1')), 1,
          'queda el evento pedido_recibido');
select is((select (metadata ->> 'unidades_despachadas') || '/' || (metadata ->> 'unidades_recibidas') || '/' || (metadata ->> 'monto_faltante')
             from auditoria.audit_log where event_type = 'pedido_recibido' and fila_id = pg_temp.u('a1')),
          '26/23/1700', 'con lo despachado, lo recibido y lo que faltó');
select is(pg_temp.deuda(pg_temp.u('b1')), 17500::bigint, 'la deuda no cambia sola');

select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('0b'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('a1'), jsonb_build_object('recibido_en', now()))) ->> 'outcome',
          'accepted', 'confirmar otra vez lo mismo, con otra hora: éxito idempotente');
select pg_temp.actuar_como_servidor();
select is((select abs(extract(epoch from (now() - interval '1 hour') - recibido_en)) < 5
             from public.pedido_casa_editora where id = pg_temp.u('a1')),
          true, 'y queda la primera hora');
select is(pg_temp.entradas(pg_temp.u('a1')), '2,3,18', 'sin movimientos de más');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '6', 'ni stock de más');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('0c'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e3'), 18)) ->> 'outcome',
          'accepted', 'una línea ya confirmada con lo mismo, con el pedido ya recibido: idempotente');
select is(pg_temp.push1(pg_temp.op('0d'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e3'), 20)) ->> 'code',
          '42501', 'y con otra cantidad: 42501');
select is(pg_temp.push1(pg_temp.op('0e'), 'pedido_casa_editora', 'update', '{"id": "01920000-0000-7000-8000-0000000034a1", "estado": "CANCELADO"}') ->> 'code',
          '42501', 'un pedido recibido no se cancela desde el teléfono');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set estado = 'DESPACHADO' where id = '01920000-0000-7000-8000-0000000034a1' $$),
          '42501 ', 'ni vuelve atrás');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'DESPACHADO' where id = '01920000-0000-7000-8000-0000000034a1' $$),
          'Desde el teléfono un pedido solo se puede cancelar o confirmar como recibido.', 'con el aviso');

-- Con todo en cero el servidor acepta (la pantalla no deja confirmar): no suma nada y la diferencia es la completa.
select is(pg_temp.push1(pg_temp.op('10'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e4'), 0)) ->> 'outcome',
          'accepted', 'un 0 es una cantidad válida');
select is(pg_temp.push1(pg_temp.op('11'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a2'))) ->> 'outcome',
          'accepted', 'el pedido con todo en cero se confirma en el servidor');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/true/3000/-/-', 'faltó todo lo autorizado (2 × 1500)');
select is((select abs(extract(epoch from now() - recibido_en)) < 5 from public.pedido_casa_editora where id = pg_temp.u('a2')),
          true, 'sin hora del teléfono (una versión vieja), la pone el servidor');
select is(pg_temp.entradas(pg_temp.u('a2')), '-', 'sin movimientos de entrada');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), '6', 'y el stock queda como estaba');
select pg_temp.actuar_como(pg_temp.u('b1'));

-- La hora de recepción que dice el teléfono tiene que ser creíble (RC004): ni futura ni anterior al despacho. No hay tope
-- contra la hora en que sube: un teléfono que estuvo días sin señal confirma igual.
select is(pg_temp.push1(pg_temp.op('a1'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('a8'), jsonb_build_object('recibido_en', now() + interval '1 hour'))) ->> 'code',
          'RC004', 'una hora de recepción futura: invalid RC004');
select is(pg_temp.push1(pg_temp.op('a2'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('a9'), jsonb_build_object('recibido_en', now() - interval '60 hours'))) ->> 'code',
          'RC004', 'anterior al despacho (hace 60 h; salió hace 48): invalid RC004');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO', recibido_en = now() + interval '1 day'
                               where id = '01920000-0000-7000-8000-0000000034a8' $$),
          'La hora en que confirmaste lo recibido no es válida (no puede ser futura ni anterior al despacho del pedido). Revisá la fecha y la hora de tu teléfono y volvé a confirmar.',
          'con el aviso de qué hacer');
select is(pg_temp.push1(pg_temp.op('a3'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('aa'), jsonb_build_object('recibido_en', now() - interval '5 days'))) ->> 'outcome',
          'accepted', 'una confirmación que sube 5 días después (con su hora de entonces) entra');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a8')) || ' ' || pg_temp.pedido(pg_temp.u('a9')),
          'DESPACHADO/false/-/-/- DESPACHADO/false/-/-/-', 'los de hora no creíble siguen despachados');
select is((select p.estado || '/' || abs(extract(epoch from (now() - interval '5 days') - p.recibido_en))::int / 5
             from public.pedido_casa_editora p where p.id = pg_temp.u('aa')),
          'RECIBIDO/0', 'el de 5 días queda RECIBIDO con la hora de entonces');
select pg_temp.actuar_como(pg_temp.u('b1'));

-- Lo que no se puede confirmar.
-- (Desde 0221 uno AUTORIZADO sí se confirma: lo prueba 0221. Acá, el que todavía está por autorizar.)
select is(pg_temp.push1(pg_temp.op('12'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('ec'), 1)) ->> 'code',
          'RC001', 'una línea de un pedido por autorizar: invalid RC001');
select is(pg_temp.push1(pg_temp.op('13'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a6'))) ->> 'code',
          'RC001', 'el pedido por autorizar no se confirma: invalid RC001');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000034a6' $$),
          'Este pedido todavía no está autorizado, así que no se puede confirmar lo recibido. Esperá a que tu coordinador lo autorice.',
          'con el aviso de qué hacer');
select is(pg_temp.push1(pg_temp.op('14'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a5'))) ->> 'code',
          'RC001', 'el cancelado tampoco');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000034a5' $$),
          'Este pedido está cancelado: no hay nada que recibir.', 'y dice por qué');
select is(pg_temp.push1(pg_temp.op('15'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a6'))) ->> 'code',
          'RC001', 'el que está por autorizar tampoco');
select is(pg_temp.push1(pg_temp.op('16'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e6'), 1)) ->> 'outcome',
          'invalid', 'la línea de un pedido ajeno no existe para quien la manda: invalid');
select is(pg_temp.push1(pg_temp.op('17'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a4'))) ->> 'outcome',
          'invalid', 'el pedido ajeno tampoco');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set monto_faltante = 0 where id = '01920000-0000-7000-8000-0000000034a7' $$),
          '42501 ', 'el teléfono no escribe lo que faltó (permission denied)');
select is(pg_temp.error_de($$ update public.pedido_item set precio_unitario = 1 where id = '01920000-0000-7000-8000-0000000034e7' $$),
          '42501 ', 'ni el precio de la línea');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad = 99 where id = '01920000-0000-7000-8000-0000000034e7' $$),
          '42501 ', 'ni la cantidad (el trigger lo frena)');
select is(pg_temp.error_de($$ update public.pedido_item set deleted_at = now() where id = '01920000-0000-7000-8000-0000000034e7' $$),
          '42501 ', 'ni la saca del pedido');
select is(pg_temp.filas($$ update public.pedido_item set cantidad_recibida = 1 where id = '01920000-0000-7000-8000-0000000034e6' $$), 0,
          'el SQL directo sobre la línea ajena no toca nada (RLS)');
-- El alta de una línea ignora lo recibido: nace sin contar.
select is(pg_temp.push1(pg_temp.op('18'), 'pedido_item', 'insert',
                        jsonb_build_object('id', pg_temp.u('e8'), 'pedido_id', pg_temp.u('a6'), 'producto_id', pg_temp.u('d1'),
                                           'cantidad', 2, 'cantidad_recibida', 5)) ->> 'outcome',
          'accepted', 'una línea nueva con cantidad_recibida en el alta se acepta');
select pg_temp.actuar_como_servidor();
select is((select cantidad_recibida from public.pedido_item where id = pg_temp.u('e8')), null, 'y nace sin contar');

-- ---------------------------------------------------------------------------
-- 4. Sin pasar por el teléfono: el servidor recibe un pedido con una línea sin contar
-- ---------------------------------------------------------------------------
update public.pedido_casa_editora set estado = 'RECIBIDO' where id = pg_temp.u('a7');
select is(pg_temp.pedido(pg_temp.u('a7')), 'RECIBIDO/true/0/-/-', 'la línea sin contar cuenta entera: no faltó nada');
select is(pg_temp.entradas(pg_temp.u('a7')), '10', 'y entra al stock completa');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d3')), '28', 'el libro tres: 18 + 10');

-- ---------------------------------------------------------------------------
-- 5. decidir_lo_que_no_llego
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a1', 'DESCONTAR') $$),
          '42501 ', 'la colportora no decide lo que no llegó');
select pg_temp.actuar_como(pg_temp.u('c2'));
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a1', 'DESCONTAR') $$),
          '42501 ', 'ni el coordinador de otra campaña');
select pg_temp.actuar_como_anon();
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a1', 'DESCONTAR') $$),
          '42501 ', 'ni anon');

select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034ff', 'DESCONTAR') $$),
          'PE001 ', 'un pedido que no existe: PE001');
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a1', 'PERDONAR') $$),
          'PE008 ', 'una decisión que no es una de las dos: PE008');
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a1', null) $$),
          'PE008 ', 'ni vacía: PE008');
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a6', 'DESCONTAR') $$),
          'PE006 ', 'un pedido que no está recibido: PE006');
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a7', 'DESCONTAR') $$),
          'PE007 ', 'uno al que no le falta nada: PE007');

-- DESCONTAR: baja la deuda por lo que faltó y queda marcado.
select is((select to_jsonb(r) - 'decidido_en' from public.decidir_lo_que_no_llego(pg_temp.u('a1'), 'DESCONTAR') r),
          jsonb_build_object('pedido_id', pg_temp.u('a1'), 'estado', 'RECIBIDO', 'faltante_decision', 'DESCONTAR',
                             'monto_faltante', 1700, 'monto_descontado', 1700, 'ya_estaba', false),
          'c1 descuenta lo que no llegó del pedido uno');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a1')), 'RECIBIDO/true/1700/DESCONTAR/1700', 'el pedido queda con la decisión y lo descontado');
select is(pg_temp.deuda(pg_temp.u('b1')), 15800::bigint, 'la deuda baja 1700');
select is((select faltante_decidido_por from public.pedido_casa_editora where id = pg_temp.u('a1')), pg_temp.u('c1'),
          'con quien lo decidió');
select is((select (metadata ->> 'monto_descontado') from auditoria.audit_log
            where event_type = 'pedido_faltante_descontado' and fila_id = pg_temp.u('a1')), '1700', 'y queda el evento');
select is((select deuda from public.cuenta_deuda_historial where usuario_id = pg_temp.u('b1') order by desde desc, id desc limit 1),
          15800::bigint, 'el historial de la deuda tiene el movimiento');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is((select r.ya_estaba from public.decidir_lo_que_no_llego(pg_temp.u('a1'), 'DESCONTAR') r), true,
          'repetir DESCONTAR: ya_estaba, sin tocar nada');
select pg_temp.actuar_como_servidor();
select is(pg_temp.deuda(pg_temp.u('b1')), 15800::bigint, 'la deuda no baja dos veces');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000034a1', 'ESPERAR') $$),
          'PE009 ', 'lo descontado no pasa a esperar: PE009');

-- ESPERAR: no toca la deuda, y después puede pasar a DESCONTAR (el administrador también decide).
select is((select r.faltante_decision || '/' || coalesce(r.monto_descontado::text, '-') || '/' || r.ya_estaba::text
             from public.decidir_lo_que_no_llego(pg_temp.u('a2'), 'ESPERAR') r), 'ESPERAR/-/false', 'c1 espera lo del pedido dos');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/true/3000/ESPERAR/-', 'queda marcado, sin descontar');
select is(pg_temp.deuda(pg_temp.u('b1')), 15800::bigint, 'la deuda sigue igual');
select is((select count(*)::int from auditoria.audit_log where event_type = 'pedido_faltante_en_espera' and fila_id = pg_temp.u('a2')), 1,
          'con su evento');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is((select r.ya_estaba from public.decidir_lo_que_no_llego(pg_temp.u('a2'), 'ESPERAR') r), true, 'repetir ESPERAR: ya_estaba');
select pg_temp.actuar_como(pg_temp.u('ad'));
select is((select r.faltante_decision || '/' || r.monto_descontado::text || '/' || r.ya_estaba::text
             from public.decidir_lo_que_no_llego(pg_temp.u('a2'), 'DESCONTAR') r), 'DESCONTAR/3000/false',
          'después el administrador lo descuenta');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/true/3000/DESCONTAR/3000', 'con lo descontado');
select is(pg_temp.deuda(pg_temp.u('b1')), 12800::bigint, 'la deuda baja 3000 más');

-- ---------------------------------------------------------------------------
-- 6. El saldo por pedido y la bandeja del panel
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
select is((select (mi_deuda ->> 'deuda_total')::bigint || '/' || (mi_deuda ->> 'suma_de_saldos')::bigint
             from (select public.mi_deuda_con_la_casa_editora() as mi_deuda) x),
          '12800/12800', 'la suma de los saldos por pedido da la deuda total, después de descontar');
select is((select jsonb_agg(jsonb_build_array(p ->> 'monto', p ->> 'saldo') order by (p ->> 'numero')::bigint)
             from jsonb_array_elements(public.mi_deuda_con_la_casa_editora() -> 'pedidos') p),
          '[["10300", "10300"], ["1500", "1500"], ["1000", "1000"]]'::jsonb,
          'cada pedido cuenta monto_autorizado − monto_descontado (y el que se descontó entero ya no figura)');

select pg_temp.actuar_como(pg_temp.u('c1'));
select is((select (r.unidades || '/' || r.unidades_recibidas || '/' || r.monto_faltante || '/' || r.faltante_decision || '/'
                   || r.monto_descontado || '/' || (r.despachado_en is not null)::text || '/' || (r.recibido_en is not null)::text)
             from public.pedidos_de_campania(pg_temp.u('e1')) r where r.pedido_id = pg_temp.u('a1')),
          '27/23/1700/DESCONTAR/1700/true/true', 'la bandeja ve el pedido uno contra lo recibido');
select is((select r.unidades_recibidas is null and r.monto_faltante is null and r.recibido_en is null
             from public.pedidos_de_campania(pg_temp.u('e1')) r where r.pedido_id = pg_temp.u('a6')),
          true, 'y uno que no está recibido no trae nada de eso');
select is((select jsonb_agg(jsonb_build_array(r.cantidad, r.cantidad_autorizada, r.cantidad_recibida) order by r.producto_nombre)
             from public.pedido_lineas(pg_temp.u('a1')) r),
          '[[20, null, 18], [5, 4, 3], [2, null, 2]]'::jsonb, 'las líneas (por nombre) traen lo recibido de cada una');
select is((select count(*)::int from public.pedido_lineas(pg_temp.u('a6')) r where r.cantidad_recibida is not null), 0,
          'y las de un pedido sin recibir, nada');

-- Lo que baja al teléfono por el pull: la fila entera, con lo de la entrega.
select pg_temp.actuar_como_servidor();
select is((select (sync_fila ->> 'recibido_en' is not null) and sync_fila ->> 'despachado_en' is not null
                  and sync_fila ->> 'monto_descontado' = '1700' and sync_fila ->> 'faltante_decision' = 'DESCONTAR'
             from (select to_jsonb(p) as sync_fila from public.pedido_casa_editora p where p.id = pg_temp.u('a1')) x),
          true, 'el pedido tiene las marcas y lo descontado para el pull');

select * from finish();
rollback;
