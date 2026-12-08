-- pgTAP · migración 0221 (backend-supabase#350, BACK-HU-STK-001 y BACK-HU-STK-009; docs-organizacion#249)
--   1. La forma: columna `nota`, columnas del servidor, política de lectura, privilegios de las RPC nuevas.
--   2. Confirmar lo recibido desde AUTORIZADO (por sync.push como la colportora): completo, con menos, sin señal, con hora
--      no creíble, reintento, y RC001/RC002/RC003 desde los demás estados; DESPACHADO sigue igual.
--   3. El alta del coordinador a nombre del colportor: borrador (sin deuda, la colportora no lo ve), editar, autorizar en el
--      mismo paso (deuda y evento), reintento, deshacer (vuelve a BORRADOR), eliminar con baja lógica, cada error, los
--      permisos, la bandeja, el contexto con el borrador, y que la colportora confirma lo recibido de un pedido que cargó él.
--   4. A quién y qué se puede pedir.
-- Va en una transacción (el pull de un borrador, que necesita commits, está en 0221_..._pull_test.sql).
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
create or replace function pg_temp.actuar_sin_jwt() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
  perform set_config('role', 'authenticated', true);
end $$;
-- Ids: usuarios b1.., productos d1.., pedidos a1.., líneas e1..; client_op_id: otro prefijo.
create or replace function pg_temp.u(p text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000221' || p)::uuid;
$$;
create or replace function pg_temp.op(p text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000222' || p)::uuid;
$$;
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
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
-- Corre una consulta como ese usuario (null = sin sesión) y devuelve sus filas como jsonb; si tira, {"error": SQLSTATE,
-- "mensaje": texto}. Al volver, el test sigue siendo el servidor.
create or replace function pg_temp.como(p_uid uuid, p_sql text) returns jsonb language plpgsql as $$
declare
  v_r jsonb;
begin
  if p_uid is null then
    perform pg_temp.actuar_sin_jwt();
  else
    perform pg_temp.actuar_como(p_uid);
  end if;
  begin
    execute format('select coalesce(jsonb_agg(to_jsonb(t)), ''[]''::jsonb) from (%s) t', p_sql) into v_r;
  exception when others then
    v_r := jsonb_build_object('error', sqlstate, 'mensaje', sqlerrm);
  end;
  perform pg_temp.actuar_como_servidor();
  return v_r;
end $$;
create or replace function pg_temp.push1(p_op uuid, p_entidad text, p_tipo text, p_payload jsonb, p_version bigint default null)
returns jsonb language sql as $$
  select sync.push(jsonb_build_array(jsonb_strip_nulls(jsonb_build_object(
           'client_op_id', p_op, 'entity', p_entidad, 'op', p_tipo,
           'sync_version', p_version, 'payload', p_payload)))) -> 'results' -> 0;
$$;
create or replace function pg_temp.recibida(p_linea uuid, p_cantidad integer) returns jsonb language sql as $$
  select jsonb_build_object('id', p_linea, 'cantidad_recibida', p_cantidad);
$$;
create or replace function pg_temp.confirma(p_pedido uuid, p_extra jsonb default '{}'::jsonb) returns jsonb language sql as $$
  select jsonb_build_object('id', p_pedido, 'estado', 'RECIBIDO') || p_extra;
$$;
-- Lo que hay de un pedido, como lo ve el servidor: estado / recibido_en puesta / monto faltante.
create or replace function pg_temp.pedido(p_id uuid) returns text language sql as $$
  select p.estado || '/' || (p.recibido_en is not null)::text || '/' || coalesce(p.monto_faltante::text, '-')
    from public.pedido_casa_editora p where p.id = p_id;
$$;
create or replace function pg_temp.stock(p_usuario uuid, p_producto uuid) returns integer language sql as $$
  select coalesce((select s.cantidad_disponible from public.stock s
                    where s.usuario_id = p_usuario and s.producto_id = p_producto and s.deleted_at is null), 0);
$$;
create or replace function pg_temp.entradas(p_pedido uuid) returns text language sql as $$
  select coalesce(string_agg(m.cantidad::text, ',' order by m.cantidad, m.producto_id), '-')
    from public.movimiento_stock m where m.pedido_id = p_pedido and m.tipo = 'ENTRADA_PEDIDO';
$$;
create or replace function pg_temp.deuda(p_usuario text) returns bigint language sql as $$
  select coalesce((select deuda_total from public.cuenta_colportor where usuario_id = pg_temp.u(p_usuario)), 0);
$$;
create or replace function pg_temp.eventos(p_evento text, p_fila uuid) returns bigint language sql as $$
  select count(*) from auditoria.audit_log where event_type = p_evento and fila_id = p_fila;
$$;
-- Las líneas de un pedido que se carga: l('d1', '2', 'd2', '3') = [{producto d1, cantidad 2}, {producto d2, cantidad 3}].
create or replace function pg_temp.l(variadic p text[]) returns jsonb language sql as $$
  select coalesce(jsonb_agg(jsonb_build_object('producto_id', pg_temp.u(p[i]), 'cantidad', p[i + 1]::integer) order by i),
                  '[]'::jsonb)
    from generate_subscripts(p, 1) i where i % 2 = 1;
$$;
-- Cargar un pedido a nombre del colportor, como ese usuario: [fila] o {"error": ...}.
create or replace function pg_temp.carga(p_uid uuid, p_colp uuid, p_lineas jsonb, p_nota text default null,
                                         p_aut boolean default false, p_ped uuid default null) returns jsonb language sql as $$
  select pg_temp.como(p_uid, format('select * from public.cargar_pedido_a_nombre_del_colportor(%L, %L::jsonb, %L, %L, %L)',
                                    p_colp, p_lineas, p_nota, p_aut, p_ped));
$$;
create or replace function pg_temp.des(p_uid uuid, p_ped uuid) returns jsonb language sql as $$
  select pg_temp.como(p_uid, format('select * from public.deshacer_decision_de_pedido(%L)', p_ped));
$$;
create or replace function pg_temp.elim(p_uid uuid, p_ped uuid) returns jsonb language sql as $$
  select pg_temp.como(p_uid, format('select * from public.eliminar_borrador_de_pedido(%L)', p_ped));
$$;
create or replace function pg_temp.lista(p_uid uuid, p_camp text) returns jsonb language sql as $$
  select pg_temp.como(p_uid, format('select * from public.pedidos_de_campania(%L)', pg_temp.u(p_camp)));
$$;
-- Los pedidos que cargué en este test, por nombre.
create temp table t_ids (k text primary key, id uuid not null);
grant all on t_ids to public;
create or replace function pg_temp.pid(p_k text) returns uuid language sql as $$
  select id from t_ids where k = p_k;
$$;
-- Hace que lo decidido haya sido hace p_seg segundos (para probar el plazo sin esperar).
create or replace function pg_temp.decidido_hace(p_ped uuid, p_seg numeric) returns void language sql as $$
  update public.pedido_casa_editora set decidido_en = clock_timestamp() - p_seg * interval '1 second' where id = p_ped;
$$;

-- --- fixtures (como postgres) --------------------------------------------------
-- b1 colportora inscripta en e1 (de c1); b2 inscripta en e2 (de c2); b3 sin campaña; b4 con la inscripción de baja en e1;
-- b5 inscripta en e3 (de c1), ya cerrada hace más de 15 días. c1 coordina e1 y e3, c2 coordina e2; ad es ADMIN.
-- Productos: d1 (1500), d2 (2000), d3 (100), d4 sin precio de compra, d5 dado de baja. El límite de e1 es 20000.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'alta221-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['b1','b2','b3','b4','b5','c1','c2','ad']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'), ('b4','COLPORTOR'), ('b5','COLPORTOR'),
               ('c1','COORDINADOR'), ('c2','COORDINADOR'), ('ad','ADMIN')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id, limite_deuda) values
  (pg_temp.u('e1'), 'e1 alta221', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c1'), 20000),
  (pg_temp.u('e2'), 'e2 alta221', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c2'), null),
  (pg_temp.u('e3'), 'e3 alta221', 'VERANO', public.hoy_montevideo() - 60, public.hoy_montevideo() - 20, pg_temp.u('c1'), null);
insert into public.campania_colportor (campania_id, usuario_id, created_at, deleted_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '10 days', null),
  (pg_temp.u('e2'), pg_temp.u('b2'), now() - interval '10 days', null),
  (pg_temp.u('e1'), pg_temp.u('b4'), now() - interval '10 days', now() - interval '1 day'),
  (pg_temp.u('e3'), pg_temp.u('b5'), now() - interval '60 days', null);
insert into public.producto (id, nombre, categoria, precio_base_compra, deleted_at) values
  (pg_temp.u('d1'), 'Libro uno alta221', 'ESPIRITUALES', 1500, null),
  (pg_temp.u('d2'), 'Revista dos alta221', 'REVISTAS', 2000, null),
  (pg_temp.u('d3'), 'Libro tres alta221', 'ESPIRITUALES', 100, null),
  (pg_temp.u('d4'), 'Libro sin precio alta221', 'ESPIRITUALES', null, null),
  (pg_temp.u('d5'), 'Libro de baja alta221', 'ESPIRITUALES', 500, now());
insert into public.cuenta_colportor (usuario_id, deuda_total, dinero_por_cobrar) values (pg_temp.u('b1'), 10000, 700);
insert into public.stock (usuario_id, producto_id, cantidad_disponible) values (pg_temp.u('b1'), pg_temp.u('d1'), 3);

-- Los pedidos del colportor para confirmar lo recibido (todos de b1 salvo ab, de b2).
insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen, motivo_rechazo) values
  (pg_temp.u('a1'), pg_temp.u('b1'), 'AUTORIZADO', 13500, 12000, 'COLPORTOR', null),
  (pg_temp.u('a2'), pg_temp.u('b1'), 'DESPACHADO', 3000, 3000, 'COLPORTOR', null),
  (pg_temp.u('a3'), pg_temp.u('b1'), 'PENDIENTE_AUTORIZACION', 1500, null, 'COLPORTOR', null),
  (pg_temp.u('a4'), pg_temp.u('b1'), 'RECHAZADO', 1500, null, 'COLPORTOR', 'No alcanza'),
  (pg_temp.u('a5'), pg_temp.u('b1'), 'CANCELADO', 1500, null, 'COLPORTOR', null),
  (pg_temp.u('a6'), pg_temp.u('b1'), 'AUTORIZADO', 100, 100, 'COLPORTOR', null),
  (pg_temp.u('a7'), pg_temp.u('b1'), 'AUTORIZADO', 100, 100, 'COLPORTOR', null),
  (pg_temp.u('a8'), pg_temp.u('b1'), 'AUTORIZADO', 100, 100, 'COLPORTOR', null),
  (pg_temp.u('a9'), pg_temp.u('b1'), 'AUTORIZADO', 100, 100, 'COLPORTOR', null),
  (pg_temp.u('aa'), pg_temp.u('b1'), 'AUTORIZADO', 2100, 2100, 'COLPORTOR', null),
  (pg_temp.u('ab'), pg_temp.u('b2'), 'AUTORIZADO', 100, 100, 'COLPORTOR', null);
-- a7 ya tiene despachado_en (salió hace 2 días): un pedido que pasó por el despacho.
update public.pedido_casa_editora set despachado_en = now() - interval '2 days' where id = pg_temp.u('a7');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, precio_unitario) values
  (pg_temp.u('e1'), pg_temp.u('a1'), pg_temp.u('d1'), 5, 4, 1500),
  (pg_temp.u('e2'), pg_temp.u('a1'), pg_temp.u('d2'), 2, null, 2000),
  (pg_temp.u('e3'), pg_temp.u('a1'), pg_temp.u('d3'), 20, null, 100),
  (pg_temp.u('e4'), pg_temp.u('a2'), pg_temp.u('d1'), 2, null, 1500),
  (pg_temp.u('e5'), pg_temp.u('a3'), pg_temp.u('d1'), 1, null, 1500),
  (pg_temp.u('e6'), pg_temp.u('a4'), pg_temp.u('d1'), 1, null, 1500),
  (pg_temp.u('e7'), pg_temp.u('a5'), pg_temp.u('d1'), 1, null, 1500),
  (pg_temp.u('e8'), pg_temp.u('a6'), pg_temp.u('d3'), 1, null, 100),
  (pg_temp.u('e9'), pg_temp.u('a7'), pg_temp.u('d3'), 1, null, 100),
  (pg_temp.u('ea'), pg_temp.u('a8'), pg_temp.u('d3'), 1, null, 100),
  (pg_temp.u('eb'), pg_temp.u('a9'), pg_temp.u('d3'), 1, null, 100),
  (pg_temp.u('ec'), pg_temp.u('aa'), pg_temp.u('d3'), 1, null, 100),
  (pg_temp.u('ed'), pg_temp.u('aa'), pg_temp.u('d2'), 1, null, 2000),
  (pg_temp.u('ee'), pg_temp.u('ab'), pg_temp.u('d3'), 1, null, 100);

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select has_column('public', 'pedido_casa_editora', 'nota', 'pedido_casa_editora.nota existe');
select is((select columnas_servidor @> array['nota'] from sync.entidad where nombre = 'pedido_casa_editora'), true,
          'la nota es del servidor: se descarta del payload del teléfono');
select is((select count(*)::int from pg_policies
            where schemaname = 'public' and tablename = 'pedido_casa_editora' and policyname = 'pedido_casa_editora_select'
              and qual like '%BORRADOR%'), 1, 'la política de lectura de pedido_casa_editora esconde el borrador a su dueña');
select is((select count(*)::int
             from unnest(array['cargar_pedido_a_nombre_del_colportor(uuid,jsonb,text,boolean,uuid)',
                               'eliminar_borrador_de_pedido(uuid)', 'colportores_para_pedir(uuid)',
                               'productos_para_pedir()']) f
            where has_function_privilege('authenticated', 'public.' || f, 'execute')
              and not has_function_privilege('anon', 'public.' || f, 'execute')
              and not has_function_privilege('service_role', 'public.' || f, 'execute')), 4,
          'las cuatro RPC nuevas: solo authenticated las ejecuta');
select is((select proargnames from pg_proc where oid = 'public.cargar_pedido_a_nombre_del_colportor(uuid,jsonb,text,boolean,uuid)'::regprocedure),
          array['p_colportor_id','p_lineas','p_nota','p_autorizar','p_pedido_id','pedido_id','numero','estado','monto_total',
                'monto_autorizado','limite_deuda','supera_limite_por','cargado_en','decidido_en','deshacer_hasta','ya_estaba'],
          'cargar_pedido_a_nombre_del_colportor: parámetros y columnas');
select is((select proargnames from pg_proc where oid = 'public.colportores_para_pedir(uuid)'::regprocedure),
          array['p_campania_id','colportor_id','nombre','apellido','ciudad_id','ciudad_nombre','departamento','deuda_actual',
                'por_cobrar','libros_por_entregar','ultimo_deposito_fecha','ultimo_deposito_monto','stock','limite_deuda'],
          'colportores_para_pedir: parámetros y columnas');
select is((select proargnames from pg_proc where oid = 'public.productos_para_pedir()'::regprocedure),
          array['producto_id','nombre','categoria','precio_base_compra'], 'productos_para_pedir: columnas');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set nota = repeat('x', 501) where id = '01920000-0000-7000-8000-0000000221a1' $$),
          '23514', 'la nota de más de 500 la frena el CHECK');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set nota = '   ' where id = '01920000-0000-7000-8000-0000000221a1' $$),
          '23514', 'y una nota en blanco también (es null)');

-- ---------------------------------------------------------------------------
-- 2. Confirmar lo recibido desde AUTORIZADO (por sync.push como b1)
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
-- a1: cuenta cada línea (4 de 4 autorizados, 1 de 2, 20 de 20) y confirma el pedido, sin comparar versión.
select is(pg_temp.push1(pg_temp.op('01'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 4), 999) ->> 'outcome',
          'accepted', 'cuenta la línea reducida de un pedido AUTORIZADO (4 de 4): antes era RC001, aun con una versión vieja');
select is(pg_temp.push1(pg_temp.op('02'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e2'), 1)) ->> 'outcome',
          'accepted', 'cuenta menos de lo autorizado (1 de 2)');
select is(pg_temp.push1(pg_temp.op('03'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e3'), 20)) ->> 'outcome',
          'accepted', 'y la tercera (20 de 20)');
select is(pg_temp.push1(pg_temp.op('04'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a1'))) ->> 'outcome',
          'accepted', 'confirma el pedido AUTORIZADO: pasa a RECIBIDO');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a1')), 'RECIBIDO/true/2000', 'RECIBIDO, con la hora puesta y 2000 de lo que no llegó (1 × 2000)');
select is(pg_temp.entradas(pg_temp.u('a1')), '1,4,20', 'un movimiento ENTRADA_PEDIDO por línea con algo recibido');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')) || '/' || pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d2')) || '/'
          || pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d3')), '7/1/20', 'y suma lo recibido al stock (3 + 4, 0 + 1, 0 + 20)');
select is(pg_temp.eventos('pedido_recibido', pg_temp.u('a1')), 1::bigint, 'deja el evento pedido_recibido');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('05'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a1'))) ->> 'outcome',
          'accepted', 'un reintento con otro id de operación es un éxito idempotente');
select is(pg_temp.push1(pg_temp.op('06'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 4)) ->> 'outcome',
          'accepted', 'y la misma cantidad en una línea también');
select pg_temp.actuar_como_servidor();
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')) || '/' || pg_temp.entradas(pg_temp.u('a1')) || '/' || pg_temp.eventos('pedido_recibido', pg_temp.u('a1')),
          '7/1,4,20/1', 'sin sumar el stock dos veces ni repetir movimientos ni el evento');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('07'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e1'), 3)) ->> 'code',
          '42501', 'otra cantidad en una línea ya confirmada: 42501 («después no se cambia»)');

-- DESPACHADO sigue igual.
select is(pg_temp.push1(pg_temp.op('08'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e4'), 2)) ->> 'outcome',
          'accepted', 'desde DESPACHADO la línea se cuenta como siempre');
select is(pg_temp.push1(pg_temp.op('09'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a2'))) ->> 'outcome',
          'accepted', 'y el pedido DESPACHADO se confirma como siempre');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('a2')), 'RECIBIDO/true/0', 'RECIBIDO sin faltante');

-- Los demás estados: RC001 con su aviso.
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('10'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e5'), 1)) ->> 'code',
          'RC001', 'una línea de un pedido por autorizar: RC001');
select is(pg_temp.mensaje_de($$ update public.pedido_item set cantidad_recibida = 1 where id = '01920000-0000-7000-8000-0000000221e5' $$),
          'Este pedido no está autorizado, así que no se puede confirmar lo recibido de sus productos. Revisá cómo quedó en tus pedidos.',
          'con el aviso de qué hacer');
select is(pg_temp.push1(pg_temp.op('11'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a3'))) ->> 'code',
          'RC001', 'el pedido por autorizar: RC001');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000221a3' $$),
          'Este pedido todavía no está autorizado, así que no se puede confirmar lo recibido. Esperá a que tu coordinador lo autorice.',
          'con el aviso de a quién esperar');
select is(pg_temp.push1(pg_temp.op('12'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a4'))) ->> 'code',
          'RC001', 'el rechazado: RC001');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000221a4' $$),
          'Este pedido está rechazado: no hay nada que recibir.', 'y dice por qué');
select is(pg_temp.push1(pg_temp.op('13'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('a5'))) ->> 'code',
          'RC001', 'el cancelado: RC001');
select is(pg_temp.mensaje_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000221a5' $$),
          'Este pedido está cancelado: no hay nada que recibir.', 'y dice por qué');
select is(pg_temp.push1(pg_temp.op('14'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('ab'))) ->> 'outcome',
          'invalid', 'el pedido de otra no existe para quien lo manda');
select is(pg_temp.push1(pg_temp.op('15'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('ee'), 1)) ->> 'outcome',
          'invalid', 'ni su línea');

-- Más de lo autorizado: RC003. Con una línea sin contar: RC002.
select is(pg_temp.push1(pg_temp.op('16'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('eb'), 2)) ->> 'code',
          'RC003', 'más de lo autorizado en una línea (1 → 2): RC003');
select is(pg_temp.push1(pg_temp.op('17'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('ec'), 1)) ->> 'outcome',
          'accepted', 'cuenta una de las dos líneas de aa');
select is(pg_temp.push1(pg_temp.op('18'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.u('aa'))) ->> 'code',
          'RC002', 'el pedido con una línea sin contar: RC002');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.u('aa')), 'AUTORIZADO/false/-', 'y sigue AUTORIZADO, sin marcas');

-- La hora de recepción.
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('19'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e8'), 1)) ->> 'outcome',
          'accepted', 'cuenta la línea de a6');
select is(pg_temp.push1(pg_temp.op('1a'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('a6'), jsonb_build_object('recibido_en', now() + interval '1 hour'))) ->> 'code',
          'RC004', 'una hora futura: RC004');
select is(pg_temp.push1(pg_temp.op('1b'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('e9'), 1)) ->> 'outcome',
          'accepted', 'cuenta la línea de a7 (con despachado_en)');
select is(pg_temp.push1(pg_temp.op('1c'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('a7'), jsonb_build_object('recibido_en', now() - interval '3 days'))) ->> 'code',
          'RC004', 'una hora anterior al despacho, si el pedido lo tiene: RC004');
select is(pg_temp.push1(pg_temp.op('1d'), 'pedido_item', 'update', pg_temp.recibida(pg_temp.u('ea'), 1)) ->> 'outcome',
          'accepted', 'cuenta la línea de a8 (sin despachado_en)');
select is(pg_temp.push1(pg_temp.op('1e'), 'pedido_casa_editora', 'update',
                        pg_temp.confirma(pg_temp.u('a8'), jsonb_build_object('recibido_en', now() - interval '4 days'))) ->> 'outcome',
          'accepted', 'sin señal 4 días y sin despacho: entra con la hora del teléfono (sin cota por abajo mientras se decide P1)');
select pg_temp.actuar_como_servidor();
select is((select estado || '/' || (abs(extract(epoch from (now() - interval '4 days') - recibido_en)) < 5)::text
             from public.pedido_casa_editora where id = pg_temp.u('a8')), 'RECIBIDO/true', 'y queda con esa hora');
select is(pg_temp.pedido(pg_temp.u('a6')) || ' ' || pg_temp.pedido(pg_temp.u('a7')), 'AUTORIZADO/false/- AUTORIZADO/false/-',
          'los de hora no creíble siguen AUTORIZADOS');

-- ---------------------------------------------------------------------------
-- 3. El alta del coordinador a nombre del colportor
-- ---------------------------------------------------------------------------
create temp table t_n as select count(*) as n from public.pedido_casa_editora where origen = 'COORDINADOR';
grant all on t_n to public;

-- 3.1 Un borrador: sin deuda, con costo copiado y número.
insert into t_ids select 'id1', (pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '2', 'd2', '3'), 'me lo pidió por teléfono') -> 0 ->> 'pedido_id')::uuid;
select is((select count(*)::int from t_ids where k = 'id1'), 1, 'el coordinador carga un borrador a nombre de b1');
select is((select (r.estado, r.origen, r.coordinador_id, r.colportor_id, r.monto_total, r.monto_autorizado, r.nota, r.excede_limite,
                   r.numero is not null, r.decidido_por, r.deleted_at)::text
             from public.pedido_casa_editora r where r.id = pg_temp.pid('id1')),
          '(BORRADOR,COORDINADOR,' || pg_temp.u('c1') || ',' || pg_temp.u('b1') || ',9000,,"me lo pidió por teléfono",f,t,,)',
          'BORRADOR, origen COORDINADOR, a cargo de c1, 9000 de monto, con su nota, sin aviso de límite ni autorización');
select is((select string_agg(it.producto_id::text || ':' || it.cantidad || ':' || it.precio_unitario || ':' || it.colportor_id::text, ' ' order by it.cantidad)
             from public.pedido_item it where it.pedido_id = pg_temp.pid('id1') and it.deleted_at is null),
          pg_temp.u('d1') || ':2:1500:' || pg_temp.u('b1') || ' ' || pg_temp.u('d2') || ':3:2000:' || pg_temp.u('b1'),
          'las líneas copian el costo de producto.precio_base_compra y la dueña del pedido');
select is(pg_temp.deuda('b1'), 10000::bigint, 'un borrador no suma deuda');
select is(pg_temp.eventos('pedido_autorizado', pg_temp.pid('id1')), 0::bigint, 'ni deja el evento de autorizado');
select is((select r ->> 'estado' from (select pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d3', '1')) -> 0 as r) q),
          'BORRADOR', 'la respuesta dice el estado en que quedó');

-- 3.2 La colportora no lo ve; quien la coordina, sí.
select is(pg_temp.como(pg_temp.u('b1'), format('select id from public.pedido_casa_editora where id = %L', pg_temp.pid('id1'))),
          '[]'::jsonb, 'la colportora no ve su borrador');
select is(pg_temp.como(pg_temp.u('b1'), format('select id from public.pedido_item where pedido_id = %L', pg_temp.pid('id1'))),
          '[]'::jsonb, 'ni sus líneas');
select is(jsonb_array_length(pg_temp.como(pg_temp.u('c1'), format('select id from public.pedido_casa_editora where id = %L', pg_temp.pid('id1')))),
          1, 'el coordinador que la coordina lo ve');
select is(jsonb_array_length(pg_temp.como(pg_temp.u('ad'), format('select id from public.pedido_casa_editora where id = %L', pg_temp.pid('id1')))),
          1, 'el administrador también');
select is(pg_temp.como(pg_temp.u('c2'), format('select id from public.pedido_casa_editora where id = %L', pg_temp.pid('id1'))),
          '[]'::jsonb, 'y un coordinador de otra campaña, no');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('20'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.pid('id1'))) ->> 'outcome',
          'invalid', 'el teléfono no puede confirmar un borrador: no existe para él');
select is(pg_temp.filas(format($f$ update public.pedido_casa_editora set estado = 'CANCELADO' where id = %L $f$, pg_temp.pid('id1'))),
          0, 'ni cancelarlo');
select pg_temp.actuar_como_servidor();

-- 3.3 La bandeja lista los borradores de quien los cargó.
select is((select to_jsonb(r) - 'pedido_id' - 'numero' - 'fecha_pedido' - 'ciudad_id' - 'ciudad_nombre' - 'departamento'
             from jsonb_to_recordset(pg_temp.lista(pg_temp.u('c1'), 'e1')) r(pedido_id uuid, numero bigint, fecha_pedido timestamptz,
                  ciudad_id uuid, ciudad_nombre text, departamento text, estado text, origen text, nota text, monto_total bigint,
                  monto_autorizado bigint, deshacer_hasta timestamptz, supera_limite_por bigint, productos integer, unidades integer,
                  colportor_id uuid, limite_deuda bigint)
            where r.pedido_id = pg_temp.pid('id1')),
          jsonb_build_object('estado', 'BORRADOR', 'origen', 'COORDINADOR', 'nota', 'me lo pidió por teléfono', 'monto_total', 9000,
                             'monto_autorizado', null, 'deshacer_hasta', null, 'supera_limite_por', null, 'productos', 2, 'unidades', 5,
                             'colportor_id', pg_temp.u('b1'), 'limite_deuda', 20000),
          'c1 lo ve en la bandeja como BORRADOR, con su nota, sin plazo para deshacer ni aviso de límite');
select is(pg_temp.lista(pg_temp.u('c2'), 'e1') ->> 'error', '42501', 'un coordinador de otra campaña no lista e1');
select is((select count(*)::int from jsonb_array_elements(pg_temp.lista(pg_temp.u('ad'), 'e1')) e where e ->> 'estado' = 'BORRADOR'), 0,
          'el administrador no ve en la bandeja los borradores que cargó otro');
select is((select count(*)::int from jsonb_array_elements(pg_temp.lista(pg_temp.u('c1'), 'e1')) e
            where e ->> 'estado' in ('PENDIENTE_AUTORIZACION', 'AUTORIZADO', 'RECIBIDO', 'DESPACHADO', 'RECHAZADO')), 9,
          'y los pedidos del colportor siguen saliendo como antes (a1 a a9 salvo el cancelado: nueve de b1)');

-- 3.4 El contexto con el borrador, y el aviso del límite.
select is(pg_temp.como(pg_temp.u('c1'), format('select deuda_actual, deuda_con_pedido, limite_deuda, supera_limite_por, estado from public.pedido_contexto(%L)', pg_temp.pid('id1'))),
          jsonb_build_array(jsonb_build_object('deuda_actual', 10000, 'deuda_con_pedido', 19000, 'limite_deuda', 20000,
                                               'supera_limite_por', null, 'estado', 'BORRADOR')),
          'el contexto del borrador: la deuda con este pedido (10000 + 9000), sin pasar el límite');
insert into t_ids select 'id2', (pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d2', '6'), null) -> 0 ->> 'pedido_id')::uuid;
select is(pg_temp.como(pg_temp.u('c1'), format('select deuda_con_pedido, supera_limite_por from public.pedido_contexto(%L)', pg_temp.pid('id2'))),
          jsonb_build_array(jsonb_build_object('deuda_con_pedido', 22000, 'supera_limite_por', 2000)),
          'uno de 12000 pasa el límite por 2000: lo avisa, pero lo deja guardar');
select is((select excede_limite from public.pedido_casa_editora where id = pg_temp.pid('id2')), true, 'y queda marcado excede_limite');
select is((select r ->> 'supera_limite_por' from (select pg_temp.lista(pg_temp.u('c1'), 'e1') as l) q,
            lateral (select e as r from jsonb_array_elements(q.l) e where e ->> 'pedido_id' = pg_temp.pid('id2')::text) z),
          '2000', 'también en la bandeja');

-- 3.5 Editar el borrador: otras líneas, otra nota, una línea que vuelve.
select is((pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1', 'd3', '10'), '  ', false, pg_temp.pid('id1')) -> 0 ->> 'monto_total')::bigint,
          2500::bigint, 'editar: 1 × 1500 + 10 × 100 = 2500');
select is((select (nota is null)::text || '/' || (select count(*) from public.pedido_item where pedido_id = pg_temp.pid('id1') and deleted_at is null) || '/'
                  || (select count(*) from public.pedido_item where pedido_id = pg_temp.pid('id1'))
             from public.pedido_casa_editora where id = pg_temp.pid('id1')),
          'true/2/3', 'la nota en blanco queda en null; la línea que sobra queda con baja lógica (no se borra la fila)');
select is((pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d2', '2'), 'otra nota', false, pg_temp.pid('id1')) -> 0 ->> 'monto_total')::bigint,
          4000::bigint, 'la línea de baja vuelve (d2 × 2 = 4000)');
select is((select (select count(*) from public.pedido_item where pedido_id = pg_temp.pid('id1') and deleted_at is null) || '/'
                  || (select count(*) from public.pedido_item where pedido_id = pg_temp.pid('id1')) || '/' || nota
             from public.pedido_casa_editora where id = pg_temp.pid('id1')),
          '1/3/otra nota', 'una viva, tres filas en total (la de d2 revivió: sin repetir producto)');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b2'), pg_temp.l('d1', '1'), null, false, pg_temp.pid('id1')) ->> 'error', '42501',
          'no se pasa a un colportor de una campaña ajena (b2)');
select is(pg_temp.carga(pg_temp.u('c2'), pg_temp.u('b1'), pg_temp.l('d1', '1'), null, false, pg_temp.pid('id1')) ->> 'error', '42501',
          'ni lo edita un coordinador de otra campaña');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1'), null, false, pg_temp.u('a3')) ->> 'error', 'PE013',
          'editar el pedido que armó el colportor: PE013');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1'), null, false, pg_temp.u('ff')) ->> 'error', 'PE001',
          'un borrador que no existe: PE001');

-- 3.6 Autorizar el borrador: deuda, evento, el colportor lo ve.
select is((select r ->> 'estado' || '/' || (r ->> 'monto_autorizado') || '/' || (r ->> 'ya_estaba') || '/' || (r ->> 'deshacer_hasta' is not null)::text
             from (select pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '2', 'd2', '3'), 'me lo pidió por teléfono', true, pg_temp.pid('id1')) -> 0 as r) q),
          'AUTORIZADO/9000/false/true', 'autorizar el borrador: AUTORIZADO sin pasar por «Por autorizar», 9000, con plazo para deshacer');
select is((select (estado, monto_total, monto_autorizado, decidido_por, decidido_en is not null, excede_limite)::text
             from public.pedido_casa_editora where id = pg_temp.pid('id1')),
          '(AUTORIZADO,9000,9000,' || pg_temp.u('c1') || ',t,f)', 'queda autorizado por c1');
select is(pg_temp.deuda('b1'), 19000::bigint, 'carga la deuda (10000 + 9000)');
select is(pg_temp.eventos('pedido_autorizado', pg_temp.pid('id1')), 1::bigint, 'y deja el evento pedido_autorizado');
select is((select metadata ->> 'origen' || '/' || (metadata ->> 'monto_autorizado') from auditoria.audit_log
            where event_type = 'pedido_autorizado' and fila_id = pg_temp.pid('id1')), 'COORDINADOR/9000', 'con su origen y su monto');
select is((select count(*)::int from push.evento where tipo = 'pedido_autorizado' and entidad_id = pg_temp.pid('id1') and usuario_id = pg_temp.u('b1')), 1,
          'y la colportora recibe el aviso de que se lo autorizaron');
select is(jsonb_array_length(pg_temp.como(pg_temp.u('b1'), format('select id from public.pedido_casa_editora where id = %L', pg_temp.pid('id1')))), 1,
          'ahora la colportora lo ve');
select is(jsonb_array_length(pg_temp.como(pg_temp.u('b1'), format('select id from public.pedido_item where pedido_id = %L and deleted_at is null', pg_temp.pid('id1')))), 2,
          'con sus dos líneas');
-- Un reintento no suma la deuda otra vez.
select is((select r ->> 'ya_estaba' from (select pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d2', '3', 'd1', '2'), 'me lo pidió por teléfono', true, pg_temp.pid('id1')) -> 0 as r) q),
          'true', 'el reintento de quien ya lo autorizó con lo mismo: ya_estaba');
select is(pg_temp.deuda('b1') || '/' || pg_temp.eventos('pedido_autorizado', pg_temp.pid('id1')), '19000/1', 'sin sumar la deuda ni repetir el evento');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1'), null, true, pg_temp.pid('id1')) ->> 'error', 'PE013',
          'pero con otras líneas ya no es un borrador: PE013');
select is(pg_temp.elim(pg_temp.u('c1'), pg_temp.pid('id1')) ->> 'error', 'PE013', 'y uno autorizado no se elimina: PE013');

-- 3.7 La colportora lo confirma como recibido desde el teléfono, igual que uno suyo.
select pg_temp.actuar_como(pg_temp.u('b1'));
select is(pg_temp.push1(pg_temp.op('30'), 'pedido_item', 'update',
                        pg_temp.recibida((select id from public.pedido_item where pedido_id = pg_temp.pid('id1') and producto_id = pg_temp.u('d1') and deleted_at is null), 2)) ->> 'outcome',
          'accepted', 'cuenta la primera línea (2 de 2)');
select is(pg_temp.push1(pg_temp.op('31'), 'pedido_item', 'update',
                        pg_temp.recibida((select id from public.pedido_item where pedido_id = pg_temp.pid('id1') and producto_id = pg_temp.u('d2') and deleted_at is null), 2)) ->> 'outcome',
          'accepted', 'y la segunda (2 de 3)');
select is(pg_temp.push1(pg_temp.op('32'), 'pedido_casa_editora', 'update', pg_temp.confirma(pg_temp.pid('id1'))) ->> 'outcome',
          'accepted', 'confirma el pedido que cargó el coordinador');
select pg_temp.actuar_como_servidor();
select is(pg_temp.pedido(pg_temp.pid('id1')) || ' ' || pg_temp.entradas(pg_temp.pid('id1')), 'RECIBIDO/true/2000 2,2', 'RECIBIDO, 2000 que no llegó y dos movimientos de entrada');
select is(pg_temp.stock(pg_temp.u('b1'), pg_temp.u('d1')), 11, 'suma al stock (3 + 4 + 2 de a2 + 2)');

-- 3.8 Cargar y autorizar en un paso, y «Deshacer» (8 s) vuelve a BORRADOR.
insert into t_ids select 'id3', (pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d2', '1'), null, true) -> 0 ->> 'pedido_id')::uuid;
select is((select (estado, monto_autorizado, origen)::text from public.pedido_casa_editora where id = pg_temp.pid('id3')),
          '(AUTORIZADO,2000,COORDINADOR)', 'cargar con p_autorizar: AUTORIZADO en el mismo paso');
select is(pg_temp.deuda('b1'), 21000::bigint, 'suma la deuda');
select is(pg_temp.des(pg_temp.u('ad'), pg_temp.pid('id3')) ->> 'error', 'PE005', 'solo quien lo autorizó lo deshace');
select is(pg_temp.des(pg_temp.u('c2'), pg_temp.pid('id3')) ->> 'error', '42501', 'y uno ajeno, ni el permiso');
select is(pg_temp.des(pg_temp.u('c1'), pg_temp.pid('id3')) -> 0 ->> 'estado', 'BORRADOR', 'deshacer el alta vuelve a BORRADOR (no a «Por autorizar»)');
select is((select (estado, monto_autorizado, decidido_por, decidido_en, motivo_rechazo)::text from public.pedido_casa_editora where id = pg_temp.pid('id3')),
          '(BORRADOR,,,,)', 'sin monto autorizado ni quién decidió');
select is((select count(*)::int from public.pedido_item where pedido_id = pg_temp.pid('id3') and cantidad_autorizada is not null), 0,
          'ni cantidades autorizadas');
select is(pg_temp.deuda('b1'), 19000::bigint, 'resta la deuda que había sumado');
select is((select metadata ->> 'decision_deshecha' || '/' || (metadata ->> 'vuelve_a') from auditoria.audit_log
            where event_type = 'pedido_decision_deshecha' and fila_id = pg_temp.pid('id3')), 'AUTORIZADO/BORRADOR', 'y lo deja en la auditoría');
select is(pg_temp.como(pg_temp.u('b1'), format('select id from public.pedido_casa_editora where id = %L', pg_temp.pid('id3'))), '[]'::jsonb,
          'la colportora deja de verlo');
select is(pg_temp.des(pg_temp.u('c1'), pg_temp.pid('id3')) -> 0 ->> 'ya_estaba', 'true', 'deshacer de nuevo es un reintento: ya_estaba');
select is(pg_temp.deuda('b1'), 19000::bigint, 'y no resta dos veces');
select is((select r ->> 'estado' from (select pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d2', '1'), null, true, pg_temp.pid('id3')) -> 0 as r) q),
          'AUTORIZADO', 'se vuelve a autorizar el mismo borrador');
select is(pg_temp.deuda('b1'), 21000::bigint, 'y la deuda vuelve a sumar una vez');
select pg_temp.decidido_hace(pg_temp.pid('id3'), 20);
select is(pg_temp.des(pg_temp.u('c1'), pg_temp.pid('id3')) ->> 'error', 'PE005', 'pasados 10 s ya no se deshace: PE005');
select is((select estado from public.pedido_casa_editora where id = pg_temp.pid('id3')), 'AUTORIZADO', 'y sigue autorizado');
select is((select estado from (select (pg_temp.des(pg_temp.u('c1'), pg_temp.u('a3')) -> 0 ->> 'ya_estaba') estado) q), 'true',
          'el pedido del colportor que sigue por autorizar no se toca (ya_estaba)');

-- 3.9 Eliminar un borrador: baja lógica, sin borrar filas.
create temp table t_antes as select
  (select count(*) from public.pedido_casa_editora) as pedidos, (select count(*) from public.pedido_item) as lineas;
grant all on t_antes to public;
select is(pg_temp.elim(pg_temp.u('c2'), pg_temp.pid('id2')) ->> 'error', '42501', 'un coordinador ajeno no elimina el borrador');
select is(pg_temp.elim(pg_temp.u('b1'), pg_temp.pid('id2')) ->> 'error', '42501', 'ni la colportora');
select is(pg_temp.elim(null, pg_temp.pid('id2')) ->> 'error', '42501', 'ni sin sesión');
select is(pg_temp.elim(pg_temp.u('c1'), pg_temp.u('a3')) ->> 'error', 'PE013', 'el pedido que armó el colportor no se elimina: PE013');
select is(pg_temp.elim(pg_temp.u('c1'), pg_temp.u('ff')) ->> 'error', 'PE001', 'uno que no existe: PE001');
select is(pg_temp.elim(pg_temp.u('c1'), pg_temp.pid('id2')) -> 0 ->> 'ya_estaba', 'false', 'el coordinador elimina su borrador');
select is((select (p.deleted_at is not null)::text || '/' || (select count(*) from public.pedido_item where pedido_id = p.id and deleted_at is null)
             || '/' || (select count(*) from public.pedido_item where pedido_id = p.id)
             from public.pedido_casa_editora p where p.id = pg_temp.pid('id2')),
          'true/0/1', 'baja lógica del pedido y de su línea: la fila sigue');
select is((select pedidos || '/' || lineas from t_antes),
          (select count(*) || '/' || (select count(*) from public.pedido_item) from public.pedido_casa_editora), 'no se borró ninguna fila');
select is(pg_temp.eventos('pedido_borrador_eliminado', pg_temp.pid('id2')), 1::bigint, 'deja el evento pedido_borrador_eliminado');
select is((select count(*)::int from jsonb_array_elements(pg_temp.lista(pg_temp.u('c1'), 'e1')) e where e ->> 'pedido_id' = pg_temp.pid('id2')::text), 0,
          'ya no sale en la bandeja');
select is(pg_temp.elim(pg_temp.u('c1'), pg_temp.pid('id2')) -> 0 ->> 'ya_estaba', 'true', 'eliminarlo de nuevo es un reintento: ya_estaba');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1'), null, false, pg_temp.pid('id2')) ->> 'error', 'PE001',
          'y un borrador eliminado no se vuelve a guardar: PE001');
-- El administrador elimina un borrador que cargó otro coordinador.
insert into t_ids select 'id4', (pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d3', '5')) -> 0 ->> 'pedido_id')::uuid;
select is(pg_temp.elim(pg_temp.u('ad'), pg_temp.pid('id4')) -> 0 ->> 'ya_estaba', 'false', 'el administrador también puede eliminarlo');

-- 3.10 Los errores y los permisos de cargar.
select is(pg_temp.carga(pg_temp.u('b1'), pg_temp.u('b1'), pg_temp.l('d1', '1')) ->> 'error', '42501', 'la colportora no carga pedidos');
select is(pg_temp.carga(null, pg_temp.u('b1'), pg_temp.l('d1', '1')) ->> 'error', '42501', 'sin sesión, no');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b2'), pg_temp.l('d1', '1')) ->> 'error', '42501', 'un coordinador no carga a una colportora de otra campaña');
select is(pg_temp.carga(pg_temp.u('c2'), pg_temp.u('b1'), pg_temp.l('d1', '1')) ->> 'error', '42501', 'ni c2 a b1');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b4'), pg_temp.l('d1', '1')) ->> 'error', '42501', 'ni a una cuya inscripción está de baja');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b5'), pg_temp.l('d1', '1')) ->> 'error', '42501', 'ni de una campaña cerrada hace más de 15 días');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b3'), pg_temp.l('d1', '1')) ->> 'error', '42501', 'ni a una sin campaña (c1 no la coordina)');
select is(pg_temp.carga(pg_temp.u('ad'), pg_temp.u('b3'), pg_temp.l('d1', '1')) ->> 'error', 'PE010', 'el administrador a una sin campaña: PE010');
select is(pg_temp.carga(pg_temp.u('ad'), pg_temp.u('b4'), pg_temp.l('d1', '1')) ->> 'error', 'PE010', 'o con la inscripción de baja: PE010');
select is(pg_temp.carga(pg_temp.u('ad'), pg_temp.u('ff'), pg_temp.l('d1', '1')) ->> 'error', 'PE010', 'o que no existe: PE010');
select is(pg_temp.carga(pg_temp.u('ad'), null, pg_temp.l('d1', '1')) ->> 'error', 'PE010', 'o sin elegir: PE010');
select is((select r ->> 'estado' from (select pg_temp.carga(pg_temp.u('ad'), pg_temp.u('b2'), pg_temp.l('d1', '1')) -> 0 as r) q), 'BORRADOR',
          'el administrador sí carga a una colportora de cualquier campaña inscripta (b2)');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), null) ->> 'error', 'PE011', 'sin líneas (null): PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), '[]'::jsonb) ->> 'error', 'PE011', 'lista vacía: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), '{"a": 1}'::jsonb) ->> 'error', 'PE011', 'no es una lista: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), '["x"]'::jsonb) ->> 'error', 'PE011', 'una línea que no es objeto: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), '[{"producto_id": "abc", "cantidad": 1}]'::jsonb) ->> 'error', 'PE011', 'un producto que no es uuid: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), jsonb_build_array(jsonb_build_object('producto_id', pg_temp.u('d1'), 'cantidad', 'dos'))) ->> 'error',
          'PE011', 'una cantidad que no es número: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), jsonb_build_array(jsonb_build_object('producto_id', pg_temp.u('d1'), 'cantidad', 1.5))) ->> 'error',
          'PE011', 'una cantidad con decimales: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), jsonb_build_array(jsonb_build_object('producto_id', pg_temp.u('d1')))) ->> 'error',
          'PE011', 'sin cantidad: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '0')) ->> 'error', 'PE011', 'cantidad 0: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '-3')) ->> 'error', 'PE011', 'cantidad negativa: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '10000')) ->> 'error', 'PE011', 'más de 9.999: PE011');
select is((select r ->> 'monto_total' from (select pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d3', '9999')) -> 0 as r) q), '999900',
          '9.999 entra (el tope es inclusive)');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1', 'd1', '2')) ->> 'error', 'PE011', 'un producto repetido: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d4', '1')) ->> 'error', 'PE011', 'un producto sin precio de compra: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d5', '1')) ->> 'error', 'PE011', 'un producto dado de baja: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('ff', '1')) ->> 'error', 'PE011', 'un producto que no existe: PE011');
select is(pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1'), repeat('n', 501)) ->> 'error', 'PE012', 'una nota de 501 caracteres: PE012');
select is((select length(r ->> 'pedido_id') from (select pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1'), repeat('n', 500)) -> 0 as r) q), 36,
          'una de 500 entra');
select is((select r ->> 'pedido_id' from (select pg_temp.carga(pg_temp.u('c1'), pg_temp.u('b1'), pg_temp.l('d1', '1'), '   ' || repeat('ñ', 500) || '   ') -> 0 as r) q) is not null, true,
          'la nota se recorta antes de medir: 500 con espacios a los lados entra');
-- Lo que falló no dejó nada a medias: el borrador que no se pudo guardar no creó pedido ni líneas.
select is((select count(*)::int from public.pedido_casa_editora p where p.origen = 'COORDINADOR' and p.colportor_id = pg_temp.u('b1')
              and p.created_at >= now() and not exists (select 1 from public.pedido_item i where i.pedido_id = p.id)), 0,
          'ningún pedido quedó sin líneas por un error');
-- Los permisos mínimos del servidor: sin JWT de coordinador.
select is(pg_temp.error_de($$ select * from public.cargar_pedido_a_nombre_del_colportor('01920000-0000-7000-8000-000000022101'::uuid, '[]'::jsonb) $$),
          '42501', 'el servidor sin sesión de coordinador tampoco carga (no hay auth.uid())');

-- anon no la ejecuta.
select pg_temp.actuar_como_servidor();
select pg_temp.actuar_como_anon();
select is(pg_temp.error_de($$ select * from public.cargar_pedido_a_nombre_del_colportor('01920000-0000-7000-8000-000000022101'::uuid, '[]'::jsonb) $$),
          '42501', 'anon no ejecuta cargar_pedido_a_nombre_del_colportor');
select is(pg_temp.error_de($$ select * from public.eliminar_borrador_de_pedido('01920000-0000-7000-8000-000000022101'::uuid) $$),
          '42501', 'ni eliminar_borrador_de_pedido');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 4. A quién y qué se puede pedir
-- ---------------------------------------------------------------------------
select is((select jsonb_agg(jsonb_build_object('c', e ->> 'colportor_id', 'deuda', e -> 'deuda_actual', 'xc', e -> 'por_cobrar',
                                               'limite', e -> 'limite_deuda') order by e ->> 'colportor_id')
             from jsonb_array_elements(pg_temp.como(pg_temp.u('c1'), format('select * from public.colportores_para_pedir(%L)', pg_temp.u('e1')))) e),
          jsonb_build_array(jsonb_build_object('c', pg_temp.u('b1')::text, 'deuda', 21000, 'xc', 700, 'limite', 20000)),
          'colportores_para_pedir(e1): solo b1 (b4, de baja, y los de otras campañas no), con su deuda, lo que tiene por cobrar y el límite');
select is((select e -> 'stock' from jsonb_array_elements(pg_temp.como(pg_temp.u('c1'), format('select * from public.colportores_para_pedir(%L)', pg_temp.u('e1')))) e),
          jsonb_build_array(jsonb_build_object('producto_id', pg_temp.u('d3'), 'nombre', 'Libro tres alta221', 'cantidad', 21),
                            jsonb_build_object('producto_id', pg_temp.u('d1'), 'nombre', 'Libro uno alta221', 'cantidad', 11),
                            jsonb_build_object('producto_id', pg_temp.u('d2'), 'nombre', 'Revista dos alta221', 'cantidad', 3)),
          'y su stock por nombre');
select is(pg_temp.como(pg_temp.u('c2'), format('select * from public.colportores_para_pedir(%L)', pg_temp.u('e1'))) ->> 'error', '42501',
          'un coordinador ajeno no la lee');
select is(pg_temp.como(pg_temp.u('b1'), format('select * from public.colportores_para_pedir(%L)', pg_temp.u('e1'))) ->> 'error', '42501',
          'ni la colportora');
select is(pg_temp.como(pg_temp.u('ad'), format('select * from public.colportores_para_pedir(%L)', pg_temp.u('ff'))) ->> 'error', 'CZ001',
          'una campaña que no existe: CZ001');
select is(pg_temp.como(null, format('select * from public.colportores_para_pedir(%L)', pg_temp.u('e1'))) ->> 'error', '42501', 'ni sin sesión');
select is((select jsonb_agg(e ->> 'nombre' order by e ->> 'nombre')
             from jsonb_array_elements(pg_temp.como(pg_temp.u('c1'), 'select * from public.productos_para_pedir()')) e
            where e ->> 'nombre' like '%alta221'),
          '["Libro tres alta221", "Libro uno alta221", "Revista dos alta221"]'::jsonb,
          'productos_para_pedir: sin el que no tiene precio ni el dado de baja');
select is((select e ->> 'categoria' || '/' || (e ->> 'precio_base_compra')
             from jsonb_array_elements(pg_temp.como(pg_temp.u('c1'), 'select * from public.productos_para_pedir()')) e
            where e ->> 'producto_id' = pg_temp.u('d2')::text), 'REVISTAS/2000', 'con su categoría y su costo');
select is(pg_temp.como(pg_temp.u('b1'), 'select * from public.productos_para_pedir()') ->> 'error', '42501', 'la colportora no los lee');
select is(pg_temp.como(null, 'select * from public.productos_para_pedir()') ->> 'error', '42501', 'ni sin sesión');

select * from finish();
rollback;
