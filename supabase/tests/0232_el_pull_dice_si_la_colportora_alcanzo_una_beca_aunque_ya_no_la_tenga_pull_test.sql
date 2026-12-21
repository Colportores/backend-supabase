-- pgTAP · migración 0232 (backend-supabase#388, pendiente P1 de #383; parte de front-colportores-mobile#874 y la card 33E-04 de la
-- vista 33), el pull: la fila de `campania_colportor` baja con `beca_alcanzada_tipo` (MEDIA | COMPLETA | null), el tipo de beca que la
-- colportora alcanzó aunque después le hayan cambiado el tipo o se la hayan quitado.
--   1. La forma: la fila trae la clave nueva (con valor null cuando no alcanzó nada).
--   2. Los valores: alcanzada con la beca de ahora; alcanzada y después quitada («Lucía»); nunca alcanzada, con y sin compra;
--      cambio de tipo a uno más alto (se conserva el logro de antes); el mayor entre el de ahora y el de antes (COMPLETA > MEDIA).
--   3. Coincide con `beca_alcanzada_tipo` de becas_de_campania() del panel para las mismas personas.
--   4. Cada persona ve solo el suyo (otro colportor de la misma campaña, el coordinador y el administrador no bajan el de nadie más,
--      y la RPC devuelve null para la inscripción de otra persona); una campaña permanente va en null.
--   5. El delta: quitar la beca y alcanzar la meta con una compra nueva vuelven a bajar la inscripción con el tipo alcanzado.
-- Como 0145, 0201 y 0231, NO va en una transacción (el delta solo sirve lo commiteado). Cambiar el tipo o la meta de una inscripción
-- deja un evento `beca_alcanzada` en audit_log, que solo se agrega y tiene una FK al usuario: limpiar() apaga el trigger de solo
-- agregar un momento para borrar los eventos de las fixtures. Limpia al empezar y al final.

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

-- Ids con el prefijo 232: usuarios 232b1.., campañas 232e1.., productos 23211, pedidos 232a1.., líneas 232c1..
create or replace function pg_temp.u(p_sufijo text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000232' || p_sufijo)::uuid;
$$;

create or replace function pg_temp.limpiar() returns void language plpgsql as $$
declare v uuid[] := array[pg_temp.u('a1'), pg_temp.u('b1'), pg_temp.u('b2'), pg_temp.u('b3'), pg_temp.u('b4'), pg_temp.u('b5'),
                          pg_temp.u('b6'), pg_temp.u('ad')];
begin
  delete from public.pedido_item where pedido_id in (select id from public.pedido_casa_editora where colportor_id = any (v));
  delete from public.pedido_casa_editora where colportor_id = any (v);
  delete from public.producto where id = pg_temp.u('11');
  -- Los eventos beca_alcanzada de las fixtures (solo se agrega: se apaga el trigger lo justo para borrarlos).
  alter table auditoria.audit_log disable trigger audit_log_solo_agregar_fila;
  delete from auditoria.audit_log where target_user_id = any (v) or actor_user_id = any (v);
  alter table auditoria.audit_log enable trigger audit_log_solo_agregar_fila;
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

-- Lo que baja de la inscripción de una persona en una campaña: «tipo_beca|beca_alcanzada_tipo|libros_faltantes» con '-' donde hay null.
create or replace function pg_temp.beca(p_delta jsonb, p_campania text, p_usuario text) returns text language sql as $$
  select format('%s|%s|%s', coalesce(e ->> 'tipo_beca', '-'), coalesce(e ->> 'beca_alcanzada_tipo', '-'),
                coalesce(e ->> 'libros_faltantes', '-'))
    from pg_temp.filas(p_delta) e
   where e ->> 'campania_id' = pg_temp.u(p_campania)::text and e ->> 'usuario_id' = pg_temp.u(p_usuario)::text
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (como postgres). a1 coordina e1 (verano) y e2 (permanente). b1..b4 y b6 son colportores de e1 y b5 de e2. Se compra a la
-- casa editora (producto bonificable a 1000 el ejemplar; el combo vale 264.000):
--   b1 media beca, meta 1.056.000, compró 1.056.000   -> alcanzada ahora (después le quitan la beca)
--   b2 media beca, meta 2.640.000, compró 1.000.000   -> sin alcanzar (después le quitan la beca: sigue sin alcanzar)
--   b3 sin beca, compró 132.000                       -> nunca alcanzó nada
--   b4 media beca, meta 1.056.000, compró 1.056.000   -> alcanzada ahora (después le asignan COMPLETA con una meta mayor)
--   b5 (campaña permanente), compró 500.000           -> nada (no hay becas)
--   b6 COMPLETA, meta 1.056.000, compró 1.056.000     -> alcanzada ahora (después le bajan a MEDIA con una meta menor)
-- ---------------------------------------------------------------------------
select pg_temp.limpiar();
alter table public.pedido_casa_editora disable trigger pedido_casa_editora_recibido_suma_al_stock;
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'beca232p-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','b1','b2','b3','b4','b5','b6','ad']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'), ('b4','COLPORTOR'),
               ('b5','COLPORTOR'), ('b6','COLPORTOR'), ('ad','ADMIN')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'e1 beca232', 'VERANO', public.hoy_montevideo() - 30, public.hoy_montevideo() + 30, pg_temp.u('a1')),
  (pg_temp.u('e2'), 'e2 beca232', 'PERMANENTE', public.hoy_montevideo() - 30, null, pg_temp.u('a1'));
insert into public.campania_colportor (campania_id, usuario_id, created_at, tipo_beca, meta_monto_ces) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '40 days', 'MEDIA', 1056000),
  (pg_temp.u('e1'), pg_temp.u('b2'), now() - interval '40 days', 'MEDIA', 2640000),
  (pg_temp.u('e1'), pg_temp.u('b3'), now() - interval '40 days', null, null),
  (pg_temp.u('e1'), pg_temp.u('b4'), now() - interval '40 days', 'MEDIA', 1056000),
  (pg_temp.u('e1'), pg_temp.u('b6'), now() - interval '40 days', 'COMPLETA', 1056000),
  (pg_temp.u('e2'), pg_temp.u('b5'), now() - interval '40 days', null, null);
insert into public.producto (id, nombre, categoria, es_bonificable, precio_base_compra) values
  (pg_temp.u('11'), 'Bonif t232', 'BONIFICABLES', true, 1000);
insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, fecha_pedido, estado, origen)
select pg_temp.u('a' || right(s, 1)), pg_temp.u(s), pg_temp.u('a1'), now() - interval '5 days', 'RECIBIDO', 'COLPORTOR'
  from unnest(array['b1','b2','b3','b4','b5','b6']) s;
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario) values
  (pg_temp.u('c1'), pg_temp.u('a1'), pg_temp.u('11'), 1056, 1000),
  (pg_temp.u('c2'), pg_temp.u('a2'), pg_temp.u('11'), 1000, 1000),
  (pg_temp.u('c3'), pg_temp.u('a3'), pg_temp.u('11'), 132, 1000),
  (pg_temp.u('c4'), pg_temp.u('a4'), pg_temp.u('11'), 1056, 1000),
  (pg_temp.u('c5'), pg_temp.u('a5'), pg_temp.u('11'), 500, 1000),
  (pg_temp.u('c6'), pg_temp.u('a6'), pg_temp.u('11'), 1056, 1000);

-- ---------------------------------------------------------------------------
-- 1. La forma y los valores iniciales (tipo_beca|beca_alcanzada_tipo|libros_faltantes)
-- ---------------------------------------------------------------------------
create temp table p1 as select pg_temp.pull_de('b1') as d;
select ok((select bool_and(e ? 'beca_alcanzada_tipo' and e ?& array['tipo_beca', 'meta_monto_ces', 'compra_ces', 'libros_faltantes',
                                                                      'libros_de_la_compra'])
             from pg_temp.filas((select d from p1)) e),
          'la fila trae beca_alcanzada_tipo (y lo que ya traía de la beca)');
select is((select count(*)::int from information_schema.columns
            where table_schema = 'public' and table_name = 'campania_colportor' and column_name = 'beca_alcanzada_tipo'), 0,
          'la tabla no suma columnas: la clave se calcula al bajar');
select is(has_function_privilege('authenticated', 'public.beca_de_mi_inscripcion(uuid)', 'execute')
          and not has_function_privilege('anon', 'public.beca_de_mi_inscripcion(uuid)', 'execute')
          and not has_function_privilege('public', 'public.beca_de_mi_inscripcion(uuid)', 'execute'), true,
          'beca_de_mi_inscripcion sigue con authenticated sí; anon y PUBLIC no');

select is(pg_temp.beca((select d from p1), 'e1', 'b1'), 'MEDIA|MEDIA|0', 'alcanzada ahora con media beca: beca_alcanzada_tipo = MEDIA');
create temp table p2 as select pg_temp.pull_de('b2') as d;
select is(pg_temp.beca((select d from p2), 'e1', 'b2'), 'MEDIA|-|6', 'con media beca sin alcanzar: beca_alcanzada_tipo null (le faltan 6 libros)');
create temp table p3 as select pg_temp.pull_de('b3') as d;
select is(pg_temp.beca((select d from p3), 'e1', 'b3'), '-|-|-',
          'sin beca y sin logro: null aunque haya compras (132.000): el teléfono no lo deduce de compra_ces > 0');
create temp table p4 as select pg_temp.pull_de('b4') as d;
select is(pg_temp.beca((select d from p4), 'e1', 'b4'), 'MEDIA|MEDIA|0', 'b4 alcanzada con media beca');
create temp table p6 as select pg_temp.pull_de('b6') as d;
select is(pg_temp.beca((select d from p6), 'e1', 'b6'), 'COMPLETA|COMPLETA|0', 'b6 alcanzada con beca completa');

-- ---------------------------------------------------------------------------
-- 2. Lo alcanzado no se pierde: le quitan la beca (el caso de Lucía), la cambian de tipo o de meta
-- ---------------------------------------------------------------------------
create temp table w1 as select d -> 'watermark' as w from p1;
create temp table w2 as select d -> 'watermark' as w from p2;
create temp table w4 as select d -> 'watermark' as w from p4;
create temp table w6 as select d -> 'watermark' as w from p6;

-- b1: alcanzó la media beca y después se la quitan.
update public.campania_colportor set tipo_beca = null, meta_monto_ces = null
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b1');
-- b2: sin alcanzar y se la quitan: no queda nada alcanzado.
update public.campania_colportor set tipo_beca = null, meta_monto_ces = null
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b2');
-- b4: alcanzó la media y le asignan la completa, con una meta que todavía no alcanza (5.280.000 = 20 combos).
update public.campania_colportor set tipo_beca = 'COMPLETA', meta_monto_ces = 5280000
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b4');
-- b6: alcanzó la completa y le bajan a media con una meta menor (528.000), que también alcanza.
update public.campania_colportor set tipo_beca = 'MEDIA', meta_monto_ces = 528000
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b6');

create temp table d1 as select pg_temp.pull_de('b1', (select w from w1)) as d;
select is(pg_temp.beca((select d from d1), 'e1', 'b1'), '-|MEDIA|-',
          'Lucía: le quitaron la beca y el delta la baja otra vez, sin tipo ni meta pero con beca_alcanzada_tipo = MEDIA');
select is((select e ->> 'compra_ces' || '|' || (e ->> 'libros_de_la_compra') from pg_temp.filas((select d from d1)) e), '1056000|4',
          'y con los libros de la compra (1.056.000 = 4 libros) para la card alcanzada');
create temp table d1n as select pg_temp.pull_de('b1') as d;
select is(pg_temp.beca((select d from d1n), 'e1', 'b1'), '-|MEDIA|-', 'un teléfono nuevo, desde cero, baja lo mismo');

create temp table d2 as select pg_temp.pull_de('b2', (select w from w2)) as d;
select is(pg_temp.beca((select d from d2), 'e1', 'b2'), '-|-|-', 'b2 nunca alcanzó la meta: sin beca queda en null, no «alcanzada»');

create temp table d4 as select pg_temp.pull_de('b4', (select w from w4)) as d;
select is(pg_temp.beca((select d from d4), 'e1', 'b4'), 'COMPLETA|MEDIA|16',
          'b4: con la completa asignada (le faltan 16 libros) conserva lo alcanzado antes: MEDIA');
create temp table d6 as select pg_temp.pull_de('b6', (select w from w6)) as d;
select is(pg_temp.beca((select d from d6), 'e1', 'b6'), 'MEDIA|COMPLETA|0',
          'b6: alcanzó la media de ahora y la completa de antes: gana COMPLETA (COMPLETA > MEDIA)');

-- El delta de una compra nueva: b4 compra hasta alcanzar la completa (5.280 ejemplares = 5.280.000) -> alcanzada ahora, COMPLETA.
create temp table w4b as select d -> 'watermark' as w from d4;
update public.pedido_item set cantidad = 5280 where id = pg_temp.u('c4');
create temp table d4b as select pg_temp.pull_de('b4', (select w from w4b)) as d;
select is(pg_temp.beca((select d from d4b), 'e1', 'b4'), 'COMPLETA|COMPLETA|0',
          'b4 compra hasta la meta de la completa: el delta la baja con beca_alcanzada_tipo = COMPLETA');

-- b2: el delta de la compra que alcanza lo que era su meta de antes no cuenta (ya no tiene beca): sigue en null.
create temp table w2b as select d -> 'watermark' as w from d2;
update public.pedido_item set cantidad = 2640 where id = pg_temp.u('c2');
create temp table d2b as select pg_temp.pull_de('b2', (select w from w2b)) as d;
select is(pg_temp.beca((select d from d2b), 'e1', 'b2'), '-|-|-', 'b2 sin beca compra más: sigue sin nada alcanzado (la meta ya no existe)');

-- ---------------------------------------------------------------------------
-- 3. Los mismos valores que el panel (becas_de_campania, 0149)
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
create temp table panel as
  select r.usuario_id, coalesce(r.beca_alcanzada_tipo, '-') as alcanzada from public.becas_de_campania(pg_temp.u('e1')) r;
select pg_temp.como_servidor();
create temp table pn1 as select pg_temp.pull_de('b1') as d;
create temp table pn2 as select pg_temp.pull_de('b2') as d;
create temp table pn3 as select pg_temp.pull_de('b3') as d;
create temp table pn4 as select pg_temp.pull_de('b4') as d;
create temp table pn6 as select pg_temp.pull_de('b6') as d;
select is((select alcanzada from panel where usuario_id = pg_temp.u('b1')), 'MEDIA', 'el panel dice MEDIA para b1 (quitada)');
select is((select alcanzada from panel where usuario_id = pg_temp.u('b1')), (select e ->> 'beca_alcanzada_tipo' from pg_temp.filas((select d from pn1)) e),
          'b1: el pull y el panel dicen lo mismo');
select is((select alcanzada from panel where usuario_id = pg_temp.u('b2')), coalesce((select e ->> 'beca_alcanzada_tipo' from pg_temp.filas((select d from pn2)) e), '-'),
          'b2: el pull y el panel dicen lo mismo (null)');
select is((select alcanzada from panel where usuario_id = pg_temp.u('b3')), coalesce((select e ->> 'beca_alcanzada_tipo' from pg_temp.filas((select d from pn3)) e), '-'),
          'b3: el pull y el panel dicen lo mismo (null)');
select is((select alcanzada from panel where usuario_id = pg_temp.u('b4')), (select e ->> 'beca_alcanzada_tipo' from pg_temp.filas((select d from pn4)) e),
          'b4: el pull y el panel dicen lo mismo (COMPLETA)');
select is((select alcanzada from panel where usuario_id = pg_temp.u('b6')), (select e ->> 'beca_alcanzada_tipo' from pg_temp.filas((select d from pn6)) e),
          'b6: el pull y el panel dicen lo mismo (COMPLETA)');

-- ---------------------------------------------------------------------------
-- 4. Cada persona ve solo el suyo (RLS) y la campaña permanente no tiene becas
-- ---------------------------------------------------------------------------
select is((select array_agg(e ->> 'usuario_id') from pg_temp.filas((select d from pn1)) e), array[pg_temp.u('b1')::text],
          'b1 baja una sola inscripción, la suya: el logro de b4 y b6 (misma campaña) no baja');
create temp table pa1 as select pg_temp.pull_de('a1') as d;
select is((select count(*)::int from pg_temp.filas((select d from pa1))), 0, 'el coordinador no baja el logro de nadie');
create temp table pad as select pg_temp.pull_de('ad') as d;
select is((select count(*)::int from pg_temp.filas((select d from pad))), 0, 'el administrador tampoco');
create temp table insc_b1 as
  select cc.id from public.campania_colportor cc where cc.campania_id = pg_temp.u('e1') and cc.usuario_id = pg_temp.u('b1');
grant select on insc_b1 to authenticated;
select pg_temp.actuar_como(pg_temp.u('b3'));
select is((select public.beca_de_mi_inscripcion((select id from insc_b1))),
          jsonb_build_object('compra_ces', null, 'libros_faltantes', null, 'libros_de_la_compra', null, 'beca_alcanzada_tipo', null),
          'otro colportor de la misma campaña que llama a la RPC con la inscripción de b1 recibe todo en null (no ve el logro de b1)');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is((select public.beca_de_mi_inscripcion((select id from insc_b1)) ->> 'beca_alcanzada_tipo'), 'MEDIA',
          'y la propia dueña de la inscripción sí lo recibe (MEDIA)');
select pg_temp.como_servidor();
create temp table p5 as select pg_temp.pull_de('b5') as d;
select is(pg_temp.beca((select d from p5), 'e2', 'b5'), '-|-|-', 'en una campaña permanente: beca_alcanzada_tipo null');

alter table public.pedido_casa_editora enable trigger pedido_casa_editora_recibido_suma_al_stock;
select pg_temp.limpiar();
select * from finish();
