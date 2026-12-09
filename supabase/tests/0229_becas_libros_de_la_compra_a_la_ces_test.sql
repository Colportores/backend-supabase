-- pgTAP · Becas: los libros de la compra a la CES también sin beca asignada
-- (migración 0229, backend-supabase#374).
--   1. becas_de_campania() suma libros_de_la_compra = libros_del_monto_de_beca(compra_ces) para todas las filas.
--   2. Sin beca con compra, con beca, con compra 0, redondeo mitad para arriba, sin parámetro (null).
--   3. Dinámico: el valor del combo y las compras nuevas cambian el resultado en la misma consulta.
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

create or replace function pg_temp.u(p_sufijo text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000229' || p_sufijo)::uuid
$$;

-- La fila de un colportor en becas_de_campania: libros_de_la_compra|compra_ces|tipo_beca|libros_faltantes ('-' si es null).
create or replace function pg_temp.fila(p_us text) returns text language plpgsql as $$
declare
  v_r text;
begin
  perform pg_temp.actuar_como(pg_temp.u('a1'));
  select format('%s|%s|%s|%s', coalesce(r.libros_de_la_compra::text, '-'), r.compra_ces, coalesce(r.tipo_beca, '-'),
                coalesce(r.libros_faltantes::text, '-'))
    into v_r
    from public.becas_de_campania(pg_temp.u('e1')) r
   where r.usuario_id = pg_temp.u(p_us);
  perform pg_temp.actuar_como_servidor();
  return v_r;
end $$;

-- ---------------------------------------------------------------------------
-- Fixtures: a1 coordinador de e1; b1..b5 colportores.
-- ---------------------------------------------------------------------------
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'beca229-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','b1','b2','b3','b4','b5']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'), ('b4','COLPORTOR'),
               ('b5','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'Verano t229', 'VERANO', public.hoy_montevideo() - 30, public.hoy_montevideo() + 30, pg_temp.u('a1'));
insert into public.campania_colportor (campania_id, usuario_id, created_at)
select pg_temp.u('e1'), pg_temp.u(s), now() - interval '40 days' from unnest(array['b1','b2','b3','b4','b5']) s;

-- Compra a la casa editora (bonificables): b1 1.056.000 (4 libros) · b2 132.000 (medio combo) · b3 131.999 · b4 1.000.000
-- · b5 nada.
insert into public.producto (id, nombre, categoria, es_bonificable, precio_base_compra) values
  (pg_temp.u('11'), 'Bonif t229', 'BONIFICABLES', true, 1000);
insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, fecha_pedido, estado, origen)
select pg_temp.u('a' || right(s, 1)), pg_temp.u(s), pg_temp.u('a1'), now() - interval '5 days', 'RECIBIDO', 'COLPORTOR'
  from unnest(array['b1','b2','b3','b4']) s;
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario, cantidad_recibida, deleted_at) values
  (pg_temp.u('c1'), pg_temp.u('a1'), pg_temp.u('11'), 1056, 1000, null, null),
  (pg_temp.u('c2'), pg_temp.u('a2'), pg_temp.u('11'), 132, 1000, null, null),
  (pg_temp.u('c3'), pg_temp.u('a3'), pg_temp.u('11'), 1, 131999, null, null),
  (pg_temp.u('c4'), pg_temp.u('a4'), pg_temp.u('11'), 1000, 1000, null, null);

-- Beca asignada a b1 (ya alcanzó la meta) y b4 (le falta); b2, b3 y b5 sin beca.
update public.campania_colportor set tipo_beca = 'MEDIA', meta_monto_ces = 1056000
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b1');
update public.campania_colportor set tipo_beca = 'MEDIA', meta_monto_ces = 2640000
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b4');

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
select is((select array(select k from jsonb_object_keys(
                  (select to_jsonb(r) from public.becas_de_campania(pg_temp.u('e1')) r limit 1)) k
                 order by k collate "C")),
          (select array(select k from unnest(array['apellido','carrera_elegida_en','carrera_id','carrera_nombre','meta_configurada','meta_libros','meta_recalculada_en',
                'meta_monto_ces','nombre','tipo_beca','usuario_id','libros_bonificables','compra_ces','estado_beca','beca_alcanzada_tipo','libros_faltantes',
                'libros_de_la_compra']) k order by k collate "C")),
          'becas_de_campania: la forma de la respuesta, con libros_de_la_compra al final');
select is((select pg_get_function_result('public.becas_de_campania(uuid, integer, integer)'::regprocedure) like '%libros_faltantes integer, libros_de_la_compra integer)'),
          true, 'libros_de_la_compra es la última columna (las anteriores no se corren)');
select is((select has_function_privilege('authenticated', 'public.becas_de_campania(uuid, integer, integer)', 'execute')
           and not has_function_privilege('anon', 'public.becas_de_campania(uuid, integer, integer)', 'execute')), true,
          'los permisos siguen: authenticated sí, anon no');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 2. El valor, con y sin beca
-- ---------------------------------------------------------------------------
select is(pg_temp.fila('b1'), '4|1056000|MEDIA|0', 'con beca y meta alcanzada: 1.056.000 ÷ 264.000 = 4 libros de la compra');
select is(pg_temp.fila('b4'), '4|1000000|MEDIA|6', 'con beca sin alcanzar: 1.000.000 ÷ 264.000 = 3,79 → 4 libros; le faltan 6 para la meta (2.640.000 = 10)');
select is(pg_temp.fila('b2'), '1|132000|-|-', 'sin beca con compra: medio combo justo sube a 1 (mitad para arriba)');
select is(pg_temp.fila('b3'), '0|131999|-|-', 'sin beca: un peso menos de medio combo da 0');
select is(pg_temp.fila('b5'), '0|0|-|-', 'sin beca y sin compra: 0 (no null)');

-- ---------------------------------------------------------------------------
-- 3. Dinámico y sin parámetro
-- ---------------------------------------------------------------------------
update public.parametro_global set valor = 528000 where clave = 'valor_combo_beca';
select is(pg_temp.fila('b1'), '2|1056000|MEDIA|0', 'combo de 528.000: 1.056.000 ÷ 528.000 = 2, en la misma consulta');
select is(pg_temp.fila('b2'), '0|132000|-|-', 'combo de 528.000: 132.000 es un cuarto, 0');
update public.parametro_global set deleted_at = now() where clave = 'valor_combo_beca' and deleted_at is null;
select is(pg_temp.fila('b1'), '-|1056000|MEDIA|0', 'sin el parámetro: null (el panel no inventa un valor)');
select is(pg_temp.fila('b5'), '-|0|-|-', 'sin el parámetro y sin compra: también null');
update public.parametro_global set deleted_at = null, valor = 264000 where clave = 'valor_combo_beca';
select is(pg_temp.fila('b1'), '4|1056000|MEDIA|0', 'vuelto a 264.000: como al principio');

-- Una compra nueva sube los libros en la próxima consulta.
update public.pedido_item set cantidad = 264 where id = pg_temp.u('c2');
select is(pg_temp.fila('b2'), '1|264000|-|-', 'b2 compra el doble: 264.000 = 1 combo justo, sigue sin beca');
update public.pedido_item set cantidad = 1056 where id = pg_temp.u('c2');
select is(pg_temp.fila('b2'), '4|1056000|-|-', 'b2 llega a 1.056.000: 4 libros aunque no tenga beca asignada');

select * from finish();
rollback;
