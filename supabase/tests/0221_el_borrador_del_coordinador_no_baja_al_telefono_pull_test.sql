-- pgTAP · migración 0221 (backend-supabase#350): el borrador que cargó el coordinador a nombre de una colportora NO baja a su
-- teléfono (ni el pedido ni sus líneas), y cuando se autoriza sí, con su nota, su monto y sus líneas; el pedido que ella misma
-- armó baja como siempre. Una colportora de otra campaña no baja nada de esto.
--
-- Como 0004, 0014, 0124 y 0130, NO va en una transacción: el delta solo sirve filas commiteadas (en producción el push y el
-- pull son dos requests). Limpia al final, y también al empezar. Los pedidos se cargan con SQL directo (no con la RPC): la RPC
-- deja eventos en audit_log, que no se pueden borrar y atan al usuario (AU001). Confirmar lo recibido de un pedido que cargó
-- el coordinador está en 0221_confirmar_desde_autorizado_y_alta_del_coordinador_test.sql.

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

-- Ids (prefijo 22): usuarios 22b1.., pedidos 22a1.., líneas 22e1..
create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-00000000' || '22' || p)::uuid;
$$;

create or replace function pg_temp.limpiar() returns void language plpgsql as $$
begin
  delete from public.pedido_item where colportor_id in (pg_temp.u('b1'), pg_temp.u('b2'));
  delete from public.pedido_casa_editora where colportor_id in (pg_temp.u('b1'), pg_temp.u('b2'));
  delete from public.producto where id = pg_temp.u('d1');
  delete from public.campania_colportor where usuario_id in (pg_temp.u('b1'), pg_temp.u('b2'));
  delete from public.campania where id in (pg_temp.u('e1'), pg_temp.u('e2'));
  delete from public.usuario_rol where usuario_id in (pg_temp.u('b1'), pg_temp.u('b2'), pg_temp.u('c1'), pg_temp.u('c2'));
  delete from auth.users where id in (pg_temp.u('b1'), pg_temp.u('b2'), pg_temp.u('c1'), pg_temp.u('c2'));
end $$;

-- Los ids (últimos dos caracteres) de las filas de la entidad en un pull, ordenadas por id.
create or replace function pg_temp.ids(p_delta jsonb, p_entidad text) returns text[] language sql as $$
  select coalesce(array_agg(right(e ->> 'id', 2) order by e ->> 'id'), array[]::text[])
    from jsonb_array_elements(coalesce(p_delta -> 'rows' -> p_entidad, '[]'::jsonb)) e;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (como postgres). b1 colportora de e1 (la coordina c1); b2 de e2 (la coordina c2).
-- ---------------------------------------------------------------------------
select pg_temp.limpiar();
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'borrador22-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['b1','b2','c1','c2']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('c1','COORDINADOR'), ('c2','COORDINADOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'e1 borrador22', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c1')),
  (pg_temp.u('e2'), 'e2 borrador22', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c2'));
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '10 days'),
  (pg_temp.u('e2'), pg_temp.u('b2'), now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  (pg_temp.u('d1'), 'Libro borrador22', 'ESPIRITUALES', 1500);

-- a1: un pedido que armó b1 (por autorizar); a2: un borrador del coordinador a nombre de b1, con dos líneas; a3: un borrador a
-- nombre de b2.
insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, estado, monto_total, origen, nota) values
  (pg_temp.u('a1'), pg_temp.u('b1'), null, 'PENDIENTE_AUTORIZACION', 1500, 'COLPORTOR', null),
  (pg_temp.u('a2'), pg_temp.u('b1'), pg_temp.u('c1'), 'BORRADOR', 4500, 'COORDINADOR', 'me lo pidió por teléfono'),
  (pg_temp.u('a3'), pg_temp.u('b2'), pg_temp.u('c2'), 'BORRADOR', 1500, 'COORDINADOR', null);
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario) values
  (pg_temp.u('e1'), pg_temp.u('a1'), pg_temp.u('d1'), 1, 1500),
  (pg_temp.u('e2'), pg_temp.u('a2'), pg_temp.u('d1'), 3, 1500),
  (pg_temp.u('e3'), pg_temp.u('a3'), pg_temp.u('d1'), 1, 1500);

-- ---------------------------------------------------------------------------
-- 1. Con el borrador: la colportora baja solo lo suyo
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
create temp table pull_b1 as
select sync.pull(array['pedido_casa_editora', 'pedido_item'], '{}'::jsonb, 1000) as d;
select is(pg_temp.ids(d, 'pedido_casa_editora'), array['a1'], 'b1 baja su pedido y NO el borrador del coordinador') from pull_b1;
select is(pg_temp.ids(d, 'pedido_item'), array['e1'], 'ni las líneas del borrador') from pull_b1;
select pg_temp.actuar_como(pg_temp.u('b2'));
select is(pg_temp.ids(sync.pull(array['pedido_casa_editora', 'pedido_item'], '{}'::jsonb, 1000), 'pedido_casa_editora'), array[]::text[],
          'b2 no baja el borrador que tiene a su nombre ni el de b1');

-- ---------------------------------------------------------------------------
-- 2. Se autoriza: baja, con su nota, su monto y sus líneas
-- ---------------------------------------------------------------------------
select pg_temp.como_servidor();
update public.pedido_casa_editora
   set estado = 'AUTORIZADO', monto_autorizado = 4500, decidido_por = pg_temp.u('c1'), decidido_en = now()
 where id = pg_temp.u('a2');

select pg_temp.actuar_como(pg_temp.u('b1'));
create temp table pull_b1_2 as
select sync.pull(array['pedido_casa_editora', 'pedido_item'], (select d -> 'watermark' from pull_b1), 1000) as d;
select is(pg_temp.ids(d, 'pedido_casa_editora'), array['a2'], 'autorizado, baja el pedido del coordinador') from pull_b1_2;
select is(pg_temp.ids(d, 'pedido_item'), array['e2'], 'con su línea') from pull_b1_2;
select is((select e ->> 'estado' || '/' || (e ->> 'origen') || '/' || (e ->> 'nota') || '/' || (e ->> 'monto_autorizado')
             from pull_b1_2, jsonb_array_elements(d -> 'rows' -> 'pedido_casa_editora') e),
          'AUTORIZADO/COORDINADOR/me lo pidió por teléfono/4500', 'AUTORIZADO, origen COORDINADOR, su nota y su monto autorizado') from pull_b1_2 limit 1;

select pg_temp.como_servidor();
select pg_temp.limpiar();
select * from finish();
