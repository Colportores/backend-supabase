-- pgTAP · 0217 sobre los datos de antes: solo suma. Los pedidos y las líneas de antes quedan idénticos (con su versión de
-- sync y su xmin_w: ni se enteran los teléfonos) salvo las columnas nuevas, vacías; no se inventan movimientos de stock;
-- el registro de sync solo cambia en lo que 0217 dice; y la colportora confirma lo que llegó tarde de lo que ya estaba
-- descontado o en espera, y no de lo que no tiene decisión. Ver scripts/db-test-migracion.sh y datos.sql.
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
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;

-- --- los datos de antes siguen ---------------------------------------------------------------
select is((select count(*)::int from public.pedido_casa_editora), 4, 'los cuatro pedidos siguen');
select is((select count(*)::int from public.pedido_casa_editora p join public.prueba_0217_pedido s using (id)
            where to_jsonb(p) - 'monto_llegado_tarde' - 'monto_devuelto' is distinct from to_jsonb(s)), 0,
          'idénticos en todo lo que ya tenían, sync_version y xmin_w incluidos: ni se enteran los teléfonos');
select is((select count(*)::int from public.pedido_casa_editora where coalesce(monto_llegado_tarde, monto_devuelto) is not null), 0,
          'y las columnas nuevas quedan vacías');
select is((select count(*)::int from public.pedido_item i join public.prueba_0217_item s using (id)
            where to_jsonb(i) - 'cantidad_recibida_tarde' - 'falta_llegar' - 'recibido_tarde_en' is distinct from to_jsonb(s)), 0,
          'las líneas quedaron idénticas salvo las columnas nuevas');
select is((select count(*)::int from public.pedido_item where coalesce(cantidad_recibida_tarde, falta_llegar) is not null or recibido_tarde_en is not null), 0,
          'que quedan vacías (lo contado antes no se reconstruye)');
select is((select count(*)::int from public.movimiento_stock m left join public.prueba_0217_movimiento s using (id)
            where s.id is null), 0, 'no se inventan movimientos de stock');
select is((select cantidad_disponible from public.stock
            where usuario_id = '01920000-0000-7000-8000-0000000217b1'
              and producto_id = '01920000-0000-7000-8000-0000000217a1'), 7, 'ni se toca el stock');
select is((select deuda_total from public.cuenta_colportor where usuario_id = '01920000-0000-7000-8000-0000000217b1'),
          6500::bigint, 'ni la deuda');

-- --- el registro de sync -----------------------------------------------------------------------
select is((select count(*)::int
             from sync.entidad e
             join public.prueba_0217_entidad s using (nombre)
            where (e.tabla::text, e.columna_pk, e.permite_push, e.columnas_servidor, e.sigue_campanias, e.columna_duenio)
                  is distinct from (s.tabla, s.columna_pk, s.permite_push, s.columnas_servidor, s.sigue_campanias, s.columna_duenio)),
          2, 'solo cambian dos entidades (las columnas del servidor)');
select is((select array_agg(nombre order by nombre) from sync.entidad e
            join public.prueba_0217_entidad s using (nombre)
           where e.columnas_servidor is distinct from s.columnas_servidor),
          array['pedido_casa_editora', 'pedido_item'], 'el pedido y la línea');
select is((select count(*)::int from sync.entidad e where not exists (select 1 from public.prueba_0217_entidad s where s.nombre = e.nombre)),
          0, 'y no hay entidades nuevas');

-- --- la colportora confirma lo que llegó tarde ------------------------------------------------------
select pg_temp.actuar_como('01920000-0000-7000-8000-0000000217b1');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1
                              where id = '01920000-0000-7000-8000-0000000217c1' $$), 'ok',
          'llega 1 de los 2 libros que se habían descontado');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 3
                              where id = '01920000-0000-7000-8000-0000000217c1' $$), 'RC003',
          'más de lo que faltó (3 de 2): RC003');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1
                              where id = '01920000-0000-7000-8000-0000000217c2' $$), 'ok',
          'llega el libro que se esperaba');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1
                              where id = '01920000-0000-7000-8000-0000000217c3' $$), 'RC005',
          'el pedido de antes de 0216 no tiene decisión: no hay nada que cerrar (RC005)');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida_tarde = 1
                              where id = '01920000-0000-7000-8000-0000000217c4' $$), 'RC005',
          'el despachado todavía no se confirmó: RC005');
select pg_temp.actuar_como_servidor();
select is((select monto_llegado_tarde::text || '/' || monto_devuelto::text || '/' || monto_descontado::text
             from public.pedido_casa_editora where id = '01920000-0000-7000-8000-0000000217f1'),
          '1500/1500/3000', 'el descontado: llegaron 1500, vuelven 1500 y el descuento queda');
select is((select monto_llegado_tarde::text || '/' || coalesce(monto_devuelto::text, '-')
             from public.pedido_casa_editora where id = '01920000-0000-7000-8000-0000000217f2'),
          '1000/-', 'el que esperaba: llegó todo y no se devuelve nada');
select is((select deuda_total from public.cuenta_colportor where usuario_id = '01920000-0000-7000-8000-0000000217b1'),
          8000::bigint, 'la deuda sube solo lo que estaba descontado (6500 + 1500)');
select is((select cantidad_disponible from public.stock
            where usuario_id = '01920000-0000-7000-8000-0000000217b1'
              and producto_id = '01920000-0000-7000-8000-0000000217a1'), 8, 'el libro uno: 7 + 1');
select is((select string_agg(falta_llegar::text, ',' order by id) from public.pedido_item
            where id in ('01920000-0000-7000-8000-0000000217c1', '01920000-0000-7000-8000-0000000217c2')),
          '1,0', 'falta llegar de las dos líneas que cambiaron (3 − 1 − 1 y 2 − 1 − 1)');

select * from finish();
rollback;
