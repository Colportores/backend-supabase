-- pgTAP · migración 0231 (backend-supabase#383, parte de front-colportores-mobile#874, HU-BEC-003), el pull: la beca del colportor
-- baja con la fila de su inscripción (`campania_colportor`): tipo_beca y meta_monto_ces (columnas) más compra_ces, libros_faltantes
-- y libros_de_la_compra (calculados en el servidor con la cuenta de becas_de_campania, 0227 y 0229).
--   1. La forma: la fila trae las cinco claves y no la maquinaria del delta; la RPC solo la ejecuta authenticated.
--   2. Los valores: con beca sin alcanzar, alcanzada, con el piso de 1 libro, sin beca (con y sin compra) y sin compra.
--   3. Coinciden con becas_de_campania() del panel para las mismas personas.
--   4. Cada persona ve solo la suya: otro colportor de la misma campaña, el coordinador y el administrador no bajan la de nadie
--      más, y la RPC devuelve null para la inscripción de otra persona.
--   5. Una campaña permanente no tiene becas: los tres valores van en null aunque haya compras.
--   6. El delta: sin cambios no baja nada; un pedido que pasa a RECIBIDO, una línea que cambia, un producto que deja de ser
--      bonificable y un pedido que se cancela vuelven a bajar la inscripción con los números nuevos; el valor del combo la baja
--      para todas; todo en una transacción sube la versión una sola vez.
-- Como 0145 y 0201, NO va en una transacción (el delta solo sirve lo commiteado). Las inscripciones nacen con la beca ya
-- asignada (un UPDATE de tipo_beca deja un evento en audit_log, que solo se agrega, y la FK al usuario impediría limpiar).
-- Limpia al empezar y al final.

select * from no_plan();

create or replace function pg_temp.actuar_como(p_uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, false);
  perform set_config('request.jwt.claim.sub', p_uid::text, false);
  perform set_config('role', 'authenticated', false);
end $$;

create or replace function pg_temp.como_servidor() returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', false);
  perform set_config('request.jwt.claims', '', false);
  perform set_config('request.jwt.claim.sub', '', false);
end $$;

-- Ids con el prefijo 231: usuarios 231b1.., campañas 231e1.., productos 23111.., pedidos 231a1.., líneas 231c1..
create or replace function pg_temp.u(p_sufijo text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000231' || p_sufijo)::uuid;
$$;

create or replace function pg_temp.limpiar() returns void language plpgsql as $$
declare v uuid[] := array[pg_temp.u('a1'), pg_temp.u('b1'), pg_temp.u('b2'), pg_temp.u('b3'), pg_temp.u('b4'), pg_temp.u('b5'),
                          pg_temp.u('b6'), pg_temp.u('ad')];
begin
  delete from public.pedido_item where pedido_id in (select id from public.pedido_casa_editora where colportor_id = any (v));
  delete from public.pedido_casa_editora where colportor_id = any (v);
  delete from public.producto where id in (pg_temp.u('11'), pg_temp.u('12'));
  delete from public.campania_colportor where usuario_id = any (v);
  delete from public.campania where id in (pg_temp.u('e1'), pg_temp.u('e2'));
  delete from public.usuario_rol where usuario_id = any (v);
  delete from auth.users where id = any (v);
end $$;

create or replace function pg_temp.pull_de(p text, p_marca jsonb default '{}'::jsonb) returns jsonb
language plpgsql as $$
declare d jsonb;
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  d := sync.pull(array['campania_colportor'], p_marca, 1000);
  perform pg_temp.como_servidor();
  return d;
end $$;

-- Las filas de campania_colportor de un pull.
create or replace function pg_temp.filas(p_delta jsonb) returns setof jsonb language sql as $$
  select e from jsonb_array_elements(coalesce(p_delta -> 'rows' -> 'campania_colportor', '[]'::jsonb)) e
$$;

-- Lo que baja de la inscripción de una persona en una campaña, para comparar:
-- «tipo|meta|compra|faltantes|libros_de_la_compra» con '-' donde hay null.
create or replace function pg_temp.beca(p_delta jsonb, p_campania text, p_usuario text) returns text language sql as $$
  select format('%s|%s|%s|%s|%s', coalesce(e ->> 'tipo_beca', '-'), coalesce(e ->> 'meta_monto_ces', '-'),
                coalesce(e ->> 'compra_ces', '-'), coalesce(e ->> 'libros_faltantes', '-'), coalesce(e ->> 'libros_de_la_compra', '-'))
    from pg_temp.filas(p_delta) e
   where e ->> 'campania_id' = pg_temp.u(p_campania)::text and e ->> 'usuario_id' = pg_temp.u(p_usuario)::text
$$;

-- La versión de la inscripción de una persona en la campaña e1.
create or replace function pg_temp.version(p_usuario text) returns bigint language sql as $$
  select sync_version from public.campania_colportor
   where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u(p_usuario)
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (como postgres). a1 coordina e1 (verano) y e2 (permanente). b1..b4 son colportores de e1 y b5 de e2; b6 está en e1 sin
-- compras. Se compra a la casa editora (producto bonificable a 1000 el ejemplar):
--   b1 media beca, meta 2.640.000 (10 libros), compró 1.000.000   -> faltan ROUND(1.640.000 ÷ 264.000 = 6,21) = 6; cubre 4
--   b2 media beca, meta 1.056.000 (4 libros), compró 1.056.000      -> alcanzada: faltan 0; cubre 4
--   b3 sin beca, compró 132.000                                     -> faltantes null; cubre 1 (medio combo justo, mitad arriba)
--   b4 media beca, meta 1.056.000, compró 1.050.000                 -> faltan 6.000 = 0,02 libros → piso 1; cubre 4
--   b5 (campaña permanente), compró 500.000                         -> nada (no hay becas)
--   b6 media beca, meta 1.056.000, sin compras                      -> faltan los 4 de la meta; cubre 0
-- ---------------------------------------------------------------------------
select pg_temp.limpiar();
alter table public.parametro_global disable trigger parametro_global_auditar_cambio;
-- Un pedido que pasa a RECIBIDO suma al stock y deja un evento en audit_log (0216): eso no se puede limpiar, y no es lo que
-- se prueba acá.
alter table public.pedido_casa_editora disable trigger pedido_casa_editora_recibido_suma_al_stock;
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'beca231p-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','b1','b2','b3','b4','b5','b6','ad']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'), ('b4','COLPORTOR'),
               ('b5','COLPORTOR'), ('b6','COLPORTOR'), ('ad','ADMIN')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'e1 beca231', 'VERANO', public.hoy_montevideo() - 30, public.hoy_montevideo() + 30, pg_temp.u('a1')),
  (pg_temp.u('e2'), 'e2 beca231', 'PERMANENTE', public.hoy_montevideo() - 30, null, pg_temp.u('a1'));
insert into public.campania_colportor (campania_id, usuario_id, created_at, tipo_beca, meta_monto_ces) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '40 days', 'MEDIA', 2640000),
  (pg_temp.u('e1'), pg_temp.u('b2'), now() - interval '40 days', 'MEDIA', 1056000),
  (pg_temp.u('e1'), pg_temp.u('b3'), now() - interval '40 days', null, null),
  (pg_temp.u('e1'), pg_temp.u('b4'), now() - interval '40 days', 'MEDIA', 1056000),
  (pg_temp.u('e1'), pg_temp.u('b6'), now() - interval '40 days', 'MEDIA', 1056000),
  (pg_temp.u('e2'), pg_temp.u('b5'), now() - interval '40 days', null, null);
insert into public.producto (id, nombre, categoria, es_bonificable, precio_base_compra) values
  (pg_temp.u('11'), 'Bonif t231', 'BONIFICABLES', true, 1000);
insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, fecha_pedido, estado, origen)
select pg_temp.u('a' || right(s, 1)), pg_temp.u(s), pg_temp.u('a1'), now() - interval '5 days', 'RECIBIDO', 'COLPORTOR'
  from unnest(array['b1','b2','b3','b4','b5']) s;
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario) values
  (pg_temp.u('c1'), pg_temp.u('a1'), pg_temp.u('11'), 1000, 1000),
  (pg_temp.u('c2'), pg_temp.u('a2'), pg_temp.u('11'), 1056, 1000),
  (pg_temp.u('c3'), pg_temp.u('a3'), pg_temp.u('11'), 132, 1000),
  (pg_temp.u('c4'), pg_temp.u('a4'), pg_temp.u('11'), 1050, 1000),
  (pg_temp.u('c5'), pg_temp.u('a5'), pg_temp.u('11'), 500, 1000);

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
create temp table p1 as select pg_temp.pull_de('b1') as d;
select ok((select bool_and(e ?& array['id', 'usuario_id', 'campania_id', 'tipo_beca', 'meta_monto_ces', 'compra_ces',
                                      'libros_faltantes', 'libros_de_la_compra', 'sync_version', 'deleted_at'])
             from pg_temp.filas((select d from p1)) e),
          'la fila trae tipo_beca, meta_monto_ces, compra_ces, libros_faltantes y libros_de_la_compra (y lo que ya traía)');
select ok((select bool_and(not (e ? 'xmin_w')) from pg_temp.filas((select d from p1)) e), 'y no trae la maquinaria del delta (xmin_w)');
select is((select count(*)::int from information_schema.columns
            where table_schema = 'public' and table_name = 'campania_colportor'
              and column_name in ('compra_ces', 'libros_faltantes', 'libros_de_la_compra')), 0,
          'la tabla no suma columnas: las tres claves se calculan al bajar');
select is(has_function_privilege('authenticated', 'public.beca_de_mi_inscripcion(uuid)', 'execute')
          and not has_function_privilege('anon', 'public.beca_de_mi_inscripcion(uuid)', 'execute')
          and not has_function_privilege('public', 'public.beca_de_mi_inscripcion(uuid)', 'execute'), true,
          'beca_de_mi_inscripcion: authenticated sí; anon y PUBLIC no');

-- ---------------------------------------------------------------------------
-- 2. Los valores (tipo|meta|compra|faltantes|libros de la compra)
-- ---------------------------------------------------------------------------
select is(pg_temp.beca((select d from p1), 'e1', 'b1'), 'MEDIA|2640000|1000000|6|4',
          'con beca sin alcanzar: 1.000.000 comprado; le faltan 6 libros (6,21) y lo comprado cubre 4 (3,79)');
create temp table p2 as select pg_temp.pull_de('b2') as d;
select is(pg_temp.beca((select d from p2), 'e1', 'b2'), 'MEDIA|1056000|1056000|0|4', 'alcanzada: no le falta ninguno (0) y cubre 4');
create temp table p3 as select pg_temp.pull_de('b3') as d;
select is(pg_temp.beca((select d from p3), 'e1', 'b3'), '-|-|132000|-|1',
          'sin beca con compra: faltantes null y lo comprado cubre 1 (medio combo justo sube, mitad para arriba)');
create temp table p4 as select pg_temp.pull_de('b4') as d;
select is(pg_temp.beca((select d from p4), 'e1', 'b4'), 'MEDIA|1056000|1050000|1|4',
          'faltan 6.000 (0,02 libros): el piso es 1 mientras no alcance la meta, nunca «faltan 0»');
create temp table p6 as select pg_temp.pull_de('b6') as d;
select is(pg_temp.beca((select d from p6), 'e1', 'b6'), 'MEDIA|1056000|0|4|0', 'sin compras: faltan los 4 de la meta y la compra cubre 0 (no null)');

-- ---------------------------------------------------------------------------
-- 3. Los mismos números que el panel (becas_de_campania, 0227 y 0229)
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
create temp table panel as
  select r.usuario_id, format('%s|%s|%s|%s|%s', coalesce(r.tipo_beca, '-'), coalesce(r.meta_monto_ces::text, '-'), r.compra_ces,
                              coalesce(r.libros_faltantes::text, '-'), coalesce(r.libros_de_la_compra::text, '-')) as fila
    from public.becas_de_campania(pg_temp.u('e1')) r;
select pg_temp.como_servidor();
select is((select fila from panel where usuario_id = pg_temp.u('b1')), pg_temp.beca((select d from p1), 'e1', 'b1'), 'b1: el pull y el panel dicen lo mismo');
select is((select fila from panel where usuario_id = pg_temp.u('b2')), pg_temp.beca((select d from p2), 'e1', 'b2'), 'b2: el pull y el panel dicen lo mismo');
select is((select fila from panel where usuario_id = pg_temp.u('b3')), pg_temp.beca((select d from p3), 'e1', 'b3'), 'b3: el pull y el panel dicen lo mismo');
select is((select fila from panel where usuario_id = pg_temp.u('b4')), pg_temp.beca((select d from p4), 'e1', 'b4'), 'b4: el pull y el panel dicen lo mismo');
select is((select fila from panel where usuario_id = pg_temp.u('b6')), pg_temp.beca((select d from p6), 'e1', 'b6'), 'b6: el pull y el panel dicen lo mismo');

-- ---------------------------------------------------------------------------
-- 4. Cada persona ve solo la suya
-- ---------------------------------------------------------------------------
select is((select count(*)::int from pg_temp.filas((select d from p1))), 1, 'b1 baja una sola inscripción: la suya');
select is((select array_agg(e ->> 'usuario_id') from pg_temp.filas((select d from p1)) e), array[pg_temp.u('b1')::text],
          'y es la de b1: la beca de b2, b3 y b4 (misma campaña) no baja');
create temp table pa1 as select pg_temp.pull_de('a1') as d;
select is((select count(*)::int from pg_temp.filas((select d from pa1))), 0,
          'el coordinador, que la RLS deja leer todas las inscripciones de su campaña, no baja la de nadie');
create temp table pad as select pg_temp.pull_de('ad') as d;
select is((select count(*)::int from pg_temp.filas((select d from pad))), 0, 'el administrador tampoco');
-- La RPC, llamada a mano por otro colportor (authenticated puede ejecutarla): null.
create temp table insc_b1 as
  select cc.id from public.campania_colportor cc where cc.campania_id = pg_temp.u('e1') and cc.usuario_id = pg_temp.u('b1');
grant select on insc_b1 to authenticated;
select pg_temp.actuar_como(pg_temp.u('b3'));
select is((select public.beca_de_mi_inscripcion((select id from insc_b1))),
          jsonb_build_object('compra_ces', null, 'libros_faltantes', null, 'libros_de_la_compra', null, 'beca_alcanzada_tipo', null),
          'otro colportor de la misma campaña que llama a la RPC con la inscripción de b1 recibe todo en null');
select is(public.beca_de_mi_inscripcion('00000000-0000-0000-0000-000000000000'),
          jsonb_build_object('compra_ces', null, 'libros_faltantes', null, 'libros_de_la_compra', null, 'beca_alcanzada_tipo', null),
          'con una inscripción que no existe también');
select pg_temp.como_servidor();

-- ---------------------------------------------------------------------------
-- 5. Campaña permanente: sin becas
-- ---------------------------------------------------------------------------
create temp table p5 as select pg_temp.pull_de('b5') as d;
select is(pg_temp.beca((select d from p5), 'e2', 'b5'), '-|-|-|-|-',
          'en una campaña permanente la fila baja pero sin beca: los tres valores en null aunque haya compras (500.000)');

-- ---------------------------------------------------------------------------
-- 6. El delta
-- ---------------------------------------------------------------------------
create temp table w1 as select d -> 'watermark' as w from p1;
create temp table dsin as select pg_temp.pull_de('b1', (select w from w1)) as d;
select is((select count(*)::int from pg_temp.filas((select d from dsin))), 0, 'sin cambios, el delta no trae nada');

-- (a) Una línea de un pedido ya RECIBIDO que cambia de cantidad: de 1000 a 1056 ejemplares (1.056.000 comprados).
update public.pedido_item set cantidad = 1056 where id = pg_temp.u('c1');
create temp table da as select pg_temp.pull_de('b1', (select w from w1)) as d;
select is(pg_temp.beca((select d from da), 'e1', 'b1'), 'MEDIA|2640000|1056000|6|4',
          'una línea que cambia en un pedido RECIBIDO: la inscripción baja otra vez con la compra nueva (1.056.000: faltan 6 y cubre 4)');
select is((select (e ->> 'sync_version')::bigint from pg_temp.filas((select d from da)) e), pg_temp.version('b1'),
          'con la sync_version que tiene el servidor');
create temp table w2 as select d -> 'watermark' as w from da;

-- (b) Un pedido que pasa a RECIBIDO: b6 tenía uno autorizado.
insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, fecha_pedido, estado, origen)
values (pg_temp.u('a6'), pg_temp.u('b6'), pg_temp.u('a1'), now() - interval '5 days', 'AUTORIZADO', 'COLPORTOR');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario, cantidad_autorizada)
values (pg_temp.u('c6'), pg_temp.u('a6'), pg_temp.u('11'), 528, 1000, 528);
create temp table w6 as select pg_temp.pull_de('b6') as d;
select is(pg_temp.beca((select d from w6), 'e1', 'b6'), 'MEDIA|1056000|0|4|0', 'con el pedido sin recibir, la compra de b6 sigue en 0');
update public.pedido_casa_editora set estado = 'RECIBIDO' where id = pg_temp.u('a6');
create temp table d6 as select pg_temp.pull_de('b6', (select d -> 'watermark' from w6)) as d;
select is(pg_temp.beca((select d from d6), 'e1', 'b6'), 'MEDIA|1056000|528000|2|2',
          'el pedido pasa a RECIBIDO: la inscripción baja con la compra nueva (528.000: faltan 2 y cubre 2)');

-- (c) El pedido se da de baja: la compra vuelve a 0.
create temp table w6b as select d -> 'watermark' as w from d6;
update public.pedido_casa_editora set deleted_at = now() where id = pg_temp.u('a6');
create temp table d6b as select pg_temp.pull_de('b6', (select w from w6b)) as d;
select is(pg_temp.beca((select d from d6b), 'e1', 'b6'), 'MEDIA|1056000|0|4|0', 'el pedido recibido se da de baja: vuelve a 0 y a faltarle los 4');

-- (d) Un producto que deja de ser bonificable: sale de la compra de b3 (y de b1, b2, b4, que comparten el producto).
create temp table w3 as select d -> 'watermark' as w from p3;
update public.producto set es_bonificable = false where id = pg_temp.u('11');
create temp table d3 as select pg_temp.pull_de('b3', (select w from w3)) as d;
select is(pg_temp.beca((select d from d3), 'e1', 'b3'), '-|-|0|-|0', 'el producto deja de ser bonificable: la compra de b3 baja a 0');
update public.producto set es_bonificable = true where id = pg_temp.u('11');
create temp table d3b as select pg_temp.pull_de('b3', (select d -> 'watermark' from d3)) as d;
select is(pg_temp.beca((select d from d3b), 'e1', 'b3'), '-|-|132000|-|1', 'y vuelve a subir cuando lo es otra vez');

-- (e) El valor del combo cambia: bajan TODAS las inscripciones vivas, con los libros nuevos.
create temp table w4 as select d -> 'watermark' as w from p4;
update public.parametro_global set valor = 528000 where clave = 'valor_combo_beca';
create temp table d4 as select pg_temp.pull_de('b4', (select w from w4)) as d;
select is(pg_temp.beca((select d from d4), 'e1', 'b4'), 'MEDIA|1056000|1050000|1|2',
          'el combo vale 528.000: b4 baja otra vez y su compra cubre 2 libros (1.050.000 ÷ 528.000 = 1,99); le falta 1 por el piso');
create temp table d3c as select pg_temp.pull_de('b3', (select d -> 'watermark' from d3b)) as d;
select is(pg_temp.beca((select d from d3c), 'e1', 'b3'), '-|-|132000|-|0', 'y b3 también (132.000 ÷ 528.000 es un cuarto: 0)');
update public.parametro_global set valor = 264000 where clave = 'valor_combo_beca';

-- (f) Todo en una transacción: pedido + línea + producto suben la versión una sola vez.
create temp table v0 as select pg_temp.version('b2') as v;
begin;
update public.pedido_item set cantidad = 1100 where id = pg_temp.u('c2');
update public.pedido_casa_editora set fecha_pedido = now() - interval '4 days' where id = pg_temp.u('a2');
update public.producto set es_bonificable = false where id = pg_temp.u('11');
update public.producto set es_bonificable = true where id = pg_temp.u('11');
commit;
select is(pg_temp.version('b2'), (select v + 1 from v0), 'cuatro cambios en la misma transacción suben la versión de la inscripción una sola vez');

-- (g) Un teléfono nuevo, desde cero: lo mismo que el delta.
create temp table pn as select pg_temp.pull_de('b2') as d;
select is(pg_temp.beca((select d from pn), 'e1', 'b2'), 'MEDIA|1056000|1100000|0|4', 'desde cero baja la compra de ahora (1.100.000): alcanzada, 0 faltan');

alter table public.parametro_global enable trigger parametro_global_auditar_cambio;
alter table public.pedido_casa_editora enable trigger pedido_casa_editora_recibido_suma_al_stock;
select pg_temp.limpiar();
select * from finish();
