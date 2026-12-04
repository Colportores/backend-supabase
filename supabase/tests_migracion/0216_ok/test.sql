-- pgTAP · 0216 sobre los datos de antes: solo suma. Los pedidos y las líneas de antes quedan idénticos (con su versión de
-- sync y su xmin_w: ni se enteran los teléfonos) salvo las columnas nuevas, vacías; el pedido que ya estaba recibido no
-- inventa movimientos de stock ni marcas; el registro de sync solo cambia en lo que 0216 dice; y la colportora confirma lo
-- recibido de un pedido que ya estaba despachado. Ver scripts/db-test-migracion.sh y datos.sql.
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
select is((select count(*)::int from public.pedido_casa_editora), 3, 'los tres pedidos siguen');
select is((select count(*)::int from public.pedido_casa_editora p join public.prueba_0216_pedido s using (id)
            where to_jsonb(p) - 'despachado_en' - 'recibido_en' - 'monto_faltante' - 'monto_descontado' - 'faltante_decision'
                  - 'faltante_decidido_por' - 'faltante_decidido_en' is distinct from to_jsonb(s)), 0,
          'idénticos en todo lo que ya tenían, sync_version y xmin_w incluidos: ni se enteran los teléfonos');
select is((select count(*)::int from public.pedido_casa_editora
            where coalesce(despachado_en, recibido_en, faltante_decidido_en) is not null
               or coalesce(monto_faltante, monto_descontado) is not null
               or coalesce(faltante_decision, faltante_decidido_por::text) is not null), 0,
          'y las columnas nuevas quedan vacías (los datos de antes no se reconstruyen)');
select is((select count(*)::int from public.pedido_item i join public.prueba_0216_item s using (id)
            where to_jsonb(i) is distinct from to_jsonb(s)), 0, 'las líneas quedaron idénticas');
select is((select count(*)::int from public.movimiento_stock m left join public.prueba_0216_movimiento s using (id)
            where s.id is null), 0, 'el pedido que ya estaba recibido no inventa movimientos de stock');
select is((select cantidad_disponible from public.stock
            where usuario_id = '01920000-0000-7000-8000-0000000216b1'
              and producto_id = '01920000-0000-7000-8000-0000000216a1'), 7, 'ni toca el stock');

-- --- el registro de sync -----------------------------------------------------------------------
select is((select count(*)::int
             from sync.entidad e
             join public.prueba_0216_entidad s using (nombre)
            where (e.tabla::text, e.columna_pk, e.permite_push, e.columnas_servidor, e.sigue_campanias, e.columna_duenio)
                  is distinct from (s.tabla, s.columna_pk, s.permite_push, s.columnas_servidor, s.sigue_campanias, s.columna_duenio)),
          2, 'solo cambian dos entidades: el pedido (columnas del servidor) y la línea (lo recibido ya no es del servidor)');
select is((select array_agg(nombre order by nombre) from sync.entidad e
            join public.prueba_0216_entidad s using (nombre)
           where e.columnas_servidor is distinct from s.columnas_servidor),
          array['pedido_casa_editora', 'pedido_item'], 'las dos de pedidos');
select is((select count(*)::int from sync.entidad e where not exists (select 1 from public.prueba_0216_entidad s where s.nombre = e.nombre)),
          0, 'y no hay entidades nuevas');

-- --- la colportora confirma lo recibido de un pedido que ya estaba despachado ----------------------
select pg_temp.actuar_como('01920000-0000-7000-8000-0000000216b1');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida = 4
                              where id = '01920000-0000-7000-8000-0000000216c1' $$), 'ok',
          'cuenta la línea reducida (4 de 4)');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO'
                              where id = '01920000-0000-7000-8000-0000000216f1' $$), 'RC002',
          'el pedido con una línea sin contar no se confirma');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida = 2
                              where id = '01920000-0000-7000-8000-0000000216c2' $$), 'ok',
          'cuenta la otra (2 de 3)');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO'
                              where id = '01920000-0000-7000-8000-0000000216f1' $$), 'ok',
          'y ahora sí lo confirma');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO'
                              where id = '01920000-0000-7000-8000-0000000216f3' $$), 'RC001',
          'el autorizado de antes no se confirma: todavía no salió');
select pg_temp.actuar_como_servidor();
select is((select recibido_en is not null and despachado_en is null and monto_faltante = 500
             from public.pedido_casa_editora where id = '01920000-0000-7000-8000-0000000216f1'),
          true, 'queda la recepción y lo que faltó (1 × 500); el despacho de antes no se conoce');
select is((select string_agg(cantidad::text, ',' order by cantidad) from public.movimiento_stock
            where pedido_id = '01920000-0000-7000-8000-0000000216f1' and tipo = 'ENTRADA_PEDIDO'), '2,4',
          'entran al stock las dos líneas');
select is((select cantidad_disponible from public.stock
            where usuario_id = '01920000-0000-7000-8000-0000000216b1'
              and producto_id = '01920000-0000-7000-8000-0000000216a1'), 11, 'el libro uno: 7 + 4');

-- --- lo que no llegó -------------------------------------------------------------------------------
select pg_temp.actuar_como('01920000-0000-7000-8000-0000000216c1');
select is(pg_temp.error_de($$ select * from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000216f2', 'DESCONTAR') $$),
          'PE007', 'al recibido de antes no le falta nada que se sepa: PE007');
select is((select r.monto_descontado from public.decidir_lo_que_no_llego('01920000-0000-7000-8000-0000000216f1', 'DESCONTAR') r),
          500::bigint, 'el coordinador descuenta lo que faltó del despachado de antes');
select pg_temp.actuar_como_servidor();
select is((select deuda_total from public.cuenta_colportor where usuario_id = '01920000-0000-7000-8000-0000000216b1'),
          8000::bigint, 'y la deuda baja 500');
select pg_temp.actuar_como('01920000-0000-7000-8000-0000000216b1');
select is((select (public.mi_deuda_con_la_casa_editora() ->> 'suma_de_saldos')::bigint), 8000::bigint,
          'la suma de los saldos por pedido da la deuda');

select * from finish();
rollback;
