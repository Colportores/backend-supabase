-- pgTAP · migración 0217 (backend-supabase#341, BACK-HU-STK-003): lo que llega tarde, en el pull. El teléfono baja
-- por línea lo que falta llegar (`falta_llegar`, para «Falta llegar: N») y lo que llegó después (`cantidad_recibida_tarde`),
-- y por pedido lo llegado tarde y lo devuelto a la deuda; y nadie baja lo de otra.
--
-- Como 0124_pedido_del_colportor_pull, NO va en una transacción: el pull solo sirve filas commiteadas. Las filas se cargan
-- como postgres (sin pasar por la llegada, que deja un evento en audit_log y trabaría la limpieza: es solo lectura).
-- Limpia al final, y también al empezar.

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

-- Ids (prefijo 87): usuarios 87b1.., productos 8711.., pedidos 87a1.., líneas 87e1...
create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-00000000' || '87' || p)::uuid;
$$;

create or replace function pg_temp.limpiar() returns void language plpgsql as $$
begin
  delete from public.pedido_item where colportor_id in (pg_temp.u('b1'), pg_temp.u('b2'));
  delete from public.pedido_casa_editora where colportor_id in (pg_temp.u('b1'), pg_temp.u('b2'));
  delete from public.campania_colportor where usuario_id in (pg_temp.u('b1'), pg_temp.u('b2'));
  delete from public.campania where id = pg_temp.u('e1');
  delete from public.producto where id in (pg_temp.u('11'), pg_temp.u('12'));
  delete from public.usuario_rol where usuario_id in (pg_temp.u('b1'), pg_temp.u('b2'), pg_temp.u('c1'));
  delete from auth.users where id in (pg_temp.u('b1'), pg_temp.u('b2'), pg_temp.u('c1'));
end $$;

-- Una columna de las filas de la entidad en un pull, ordenadas por id.
create or replace function pg_temp.col(p_delta jsonb, p_entidad text, p_col text) returns text[] language sql as $$
  select coalesce(array_agg(coalesce(e ->> p_col, '-') order by e ->> 'id'), array[]::text[])
    from jsonb_array_elements(coalesce(p_delta -> 'rows' -> p_entidad, '[]'::jsonb)) e;
$$;

-- ---------------------------------------------------------------------------
-- Fixtures (como postgres). b1 y b2 colportoras en la campaña e1, c1 la coordina.
-- ---------------------------------------------------------------------------
select pg_temp.limpiar();
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'tarde87-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['b1','b2','c1']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('c1','COORDINADOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'e1 tarde87', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30, pg_temp.u('c1'));
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  (pg_temp.u('e1'), pg_temp.u('b1'), now() - interval '10 days'),
  (pg_temp.u('e1'), pg_temp.u('b2'), now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  (pg_temp.u('11'), 'Libro 1 t87', 'ESPIRITUALES', 700),
  (pg_temp.u('12'), 'Libro 2 t87', 'ESPIRITUALES', 300);

-- b1: un pedido recibido y descontado (de 5 libros llegaron 2: faltaron 3 × 700 = 2100, todo descontado; después llegó 1:
-- 700 volvieron a la deuda) y uno despachado. b2: uno recibido con una diferencia en espera.
insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen,
                                        monto_faltante, faltante_decision, faltante_decidido_por, faltante_decidido_en,
                                        monto_descontado, monto_llegado_tarde, monto_devuelto) values
  (pg_temp.u('a1'), pg_temp.u('b1'), 'RECIBIDO', 3500, 3500, 'COLPORTOR', 2100, 'DESCONTAR', pg_temp.u('c1'), now(), 2100, 700, 700),
  (pg_temp.u('a2'), pg_temp.u('b1'), 'DESPACHADO', 300, 300, 'COLPORTOR', null, null, null, null, null, null, null),
  (pg_temp.u('a3'), pg_temp.u('b2'), 'RECIBIDO', 700, 700, 'COLPORTOR', 700, 'ESPERAR', pg_temp.u('c1'), now(), null, null, null);
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, cantidad_recibida,
                                cantidad_recibida_tarde, precio_unitario) values
  (pg_temp.u('e1'), pg_temp.u('a1'), pg_temp.u('11'), 5, null, 2, 1, 700),
  (pg_temp.u('e2'), pg_temp.u('a2'), pg_temp.u('12'), 1, null, null, null, 300),
  (pg_temp.u('e3'), pg_temp.u('a3'), pg_temp.u('11'), 1, null, 0, null, 700);

-- ---------------------------------------------------------------------------
-- El pull de cero
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('b1'));
create temp table pull_b1 as
select sync.pull(array['pedido_casa_editora', 'pedido_item'], '{}'::jsonb, 1000) as d;
select is(pg_temp.col(d, 'pedido_item', 'cantidad_recibida'), array['2', '-'], 'b1 baja lo que contó de cada línea') from pull_b1;
select is(pg_temp.col(d, 'pedido_item', 'cantidad_recibida_tarde'), array['1', '-'], 'lo que llegó después') from pull_b1;
select is(pg_temp.col(d, 'pedido_item', 'falta_llegar'), array['2', '-'],
          'y lo que falta llegar (5 − 2 − 1 = 2; la línea sin contar, nada)') from pull_b1;
select is(pg_temp.col(d, 'pedido_casa_editora', 'monto_llegado_tarde'), array['700', '-'], 'del pedido, lo llegado tarde') from pull_b1;
select is(pg_temp.col(d, 'pedido_casa_editora', 'monto_devuelto'), array['700', '-'], 'lo devuelto a la deuda') from pull_b1;
select is(pg_temp.col(d, 'pedido_casa_editora', 'monto_descontado'), array['2100', '-'], 'y el descuento, que queda') from pull_b1;

select pg_temp.actuar_como(pg_temp.u('b2'));
select is(pg_temp.col(sync.pull(array['pedido_item'], '{}'::jsonb, 1000), 'pedido_item', 'falta_llegar'), array['1'],
          'b2 baja lo suyo (1 libro por llegar)');
select is(pg_temp.col(sync.pull(array['pedido_casa_editora'], '{}'::jsonb, 1000), 'pedido_casa_editora', 'faltante_decision'),
          array['ESPERAR'], 'con la decisión en espera');

select pg_temp.como_servidor();
select pg_temp.limpiar();
select is((select count(*)::int from public.pedido_casa_editora where colportor_id in (pg_temp.u('b1'), pg_temp.u('b2'))), 0,
          'limpio: no quedó nada de este archivo');

select * from finish();
