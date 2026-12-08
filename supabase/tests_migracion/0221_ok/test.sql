-- pgTAP · 0221 sobre los datos de antes: solo suma. Los pedidos y las líneas de antes quedan idénticos (con su versión de sync y
-- su xmin_w: ni se enteran los teléfonos) salvo la columna `nota`, vacía; el registro de sync solo cambia en lo que 0221 dice;
-- la colportora sigue viendo todos sus pedidos; confirma lo recibido de un pedido que estaba AUTORIZADO y de uno DESPACHADO; y el
-- coordinador le carga un pedido a su nombre, que ella ve cuando se autoriza. Ver scripts/db-test-migracion.sh y datos.sql.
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
select is((select count(*)::int from public.pedido_casa_editora p join public.prueba_0221_pedido s using (id)
            where to_jsonb(p) - 'nota' is distinct from to_jsonb(s)), 0,
          'idénticos en todo lo que ya tenían, sync_version y xmin_w incluidos: ni se enteran los teléfonos');
select is((select count(*)::int from public.pedido_casa_editora where nota is not null), 0, 'y la nota queda vacía');
select is((select count(*)::int from public.pedido_item i join public.prueba_0221_item s using (id)
            where to_jsonb(i) is distinct from to_jsonb(s)), 0, 'las líneas quedaron idénticas');

-- --- el registro de sync -----------------------------------------------------------------------
select is((select array_agg(nombre order by nombre) from sync.entidad e
            join public.prueba_0221_entidad s using (nombre)
           where (e.tabla::text, e.columna_pk, e.permite_push, e.columnas_servidor, e.sigue_campanias, e.columna_duenio)
                 is distinct from (s.tabla, s.columna_pk, s.permite_push, s.columnas_servidor, s.sigue_campanias, s.columna_duenio)),
          array['pedido_casa_editora'], 'solo cambia una entidad: el pedido (la nota es del servidor)');
select is((select count(*)::int from sync.entidad e where not exists (select 1 from public.prueba_0221_entidad s where s.nombre = e.nombre)),
          0, 'y no hay entidades nuevas');

-- --- la colportora ve todo lo suyo y confirma lo recibido -------------------------------------
select pg_temp.actuar_como('01920000-0000-7000-8000-0000000221b1');
select is((select count(*)::int from public.pedido_casa_editora), 4, 'b1 sigue viendo sus cuatro pedidos');
select is((select count(*)::int from public.pedido_item), 5, 'y sus cinco líneas');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida = 4 where id = '01920000-0000-7000-8000-0000000221c1' $$),
          'ok', 'cuenta la línea reducida del pedido AUTORIZADO (4 de 4)');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida = 1 where id = '01920000-0000-7000-8000-0000000221c2' $$),
          'ok', 'y la otra (1 de 1)');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000221f1' $$),
          'ok', 'y confirma el pedido que estaba AUTORIZADO: antes era RC001');
select is(pg_temp.error_de($$ update public.pedido_item set cantidad_recibida = 2 where id = '01920000-0000-7000-8000-0000000221c3' $$),
          'ok', 'el DESPACHADO de antes se sigue confirmando igual (línea)');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000221f2' $$),
          'ok', 'y el pedido');
select is(pg_temp.error_de($$ update public.pedido_casa_editora set estado = 'RECIBIDO' where id = '01920000-0000-7000-8000-0000000221f3' $$),
          'RC001', 'el que sigue por autorizar no se confirma: RC001');
select pg_temp.actuar_como_servidor();
select is((select estado || '/' || monto_faltante from public.pedido_casa_editora where id = '01920000-0000-7000-8000-0000000221f1'),
          'RECIBIDO/0', 'el servidor lo deja RECIBIDO, sin faltante');
select is((select string_agg(cantidad::text, ',' order by cantidad) from public.movimiento_stock
            where pedido_id = '01920000-0000-7000-8000-0000000221f1' and tipo = 'ENTRADA_PEDIDO'), '1,4', 'entran al stock las dos líneas');

-- --- el coordinador carga un pedido a nombre de la colportora ---------------------------------
select pg_temp.actuar_como('01920000-0000-7000-8000-0000000221c1');
create temp table carga as
select * from public.cargar_pedido_a_nombre_del_colportor(
  '01920000-0000-7000-8000-0000000221b1',
  '[{"producto_id": "01920000-0000-7000-8000-0000000221a1", "cantidad": 3}]'::jsonb, 'por teléfono', true);
select pg_temp.actuar_como_servidor();
select is((select estado || '/' || monto_autorizado from carga), 'AUTORIZADO/3000', 'lo carga y lo autoriza en el mismo paso');
select is((select deuda_total from public.cuenta_colportor where usuario_id = '01920000-0000-7000-8000-0000000221b1'), 11000::bigint,
          'la deuda de antes (8000) más el pedido (3000)');
select pg_temp.actuar_como('01920000-0000-7000-8000-0000000221b1');
select is((select count(*)::int from public.pedido_casa_editora where origen = 'COORDINADOR' and nota = 'por teléfono'), 1,
          'la colportora ve el pedido autorizado');
select pg_temp.actuar_como_servidor();

select * from finish();
rollback;
