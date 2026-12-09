-- pgTAP · los libros de la beca se calculan al consultar con el combo Pamplona a precio de compra
-- (migración 0227, backend-supabase#369).
--   1. parametro_global: la clave valor_combo_beca (264000 de arranque), su CHECK y su fila única viva.
--   2. libros_del_monto_de_beca(): redondeo al entero más cercano (mitad para arriba, como el PDF), 0 con monto 0 o negativo, null sin monto o sin parámetro; interna.
--   3. becas_de_campania(): meta_libros y libros_faltantes salen del monto y del combo, nunca de lo guardado; el
--      parámetro cambia el resultado en la misma consulta (dinámico); alcanzada = 0; sin beca = null.
--   4. meta_beca.meta_media / meta_completa pueden ir null; asignar_beca() los deriva del monto si faltan y respeta
--      el número cargado si está; carreras_de_beca() deriva siempre.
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

-- 'ok' o el SQLSTATE.
create or replace function pg_temp.cod(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;

create or replace function pg_temp.u(p_sufijo text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000227' || p_sufijo)::uuid
$$;

-- La fila de un colportor en becas_de_campania: meta_libros|libros_faltantes|compra_ces|estado ('-' si es null).
create or replace function pg_temp.beca(p_us text) returns text language plpgsql as $$
declare
  v_r text;
begin
  perform pg_temp.actuar_como(pg_temp.u('a1'));
  select format('%s|%s|%s|%s', coalesce(r.meta_libros::text, '-'), coalesce(r.libros_faltantes::text, '-'),
                r.compra_ces, coalesce(r.estado_beca, '-'))
    into v_r
    from public.becas_de_campania(pg_temp.u('e1')) r
   where r.usuario_id = pg_temp.u(p_us);
  perform pg_temp.actuar_como_servidor();
  return v_r;
end $$;

-- asignar_beca como una línea por colportor: usuario:tipo:libros:monto.
create or replace function pg_temp.asig(p_us text[], p_tipo text) returns text language plpgsql as $$
declare
  v_r text;
begin
  perform pg_temp.actuar_como(pg_temp.u('a1'));
  select string_agg(format('%s:%s:%s:%s', right(r.usuario_id::text, 2), coalesce(r.tipo_beca, '-'),
                           coalesce(r.meta_libros::text, '-'), coalesce(r.meta_monto_ces::text, '-')), ';' order by r.usuario_id)
    into v_r
    from public.asignar_beca(pg_temp.u('e1'), (select array_agg(pg_temp.u(x)) from unnest(p_us) x), p_tipo) r;
  perform pg_temp.actuar_como_servidor();
  return v_r;
end $$;

-- El catálogo de una carrera: libros_media:monto_media:libros_completa:monto_completa.
create or replace function pg_temp.catalogo(p_carrera text) returns text language plpgsql as $$
declare
  v_r text;
begin
  perform pg_temp.actuar_como(pg_temp.u('a1'));
  select format('%s:%s:%s:%s', coalesce(r.meta_media::text, '-'), coalesce(r.meta_media_monto::text, '-'),
                coalesce(r.meta_completa::text, '-'), coalesce(r.meta_completa_monto::text, '-'))
    into v_r
    from public.carreras_de_beca(pg_temp.u('e1')) r
   where r.carrera_id = pg_temp.u(p_carrera);
  perform pg_temp.actuar_como_servidor();
  return v_r;
end $$;

-- ---------------------------------------------------------------------------
-- Fixtures: a1 coordinador de e1 (Verano); ad admin; b1..b7 colportores.
-- ---------------------------------------------------------------------------
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'beca227-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','b1','b2','b3','b4','b5','b6','b7','b8']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'), ('b4','COLPORTOR'),
               ('b5','COLPORTOR'), ('b6','COLPORTOR'), ('b7','COLPORTOR'), ('b8','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'Verano t227', 'VERANO', public.hoy_montevideo() - 30, public.hoy_montevideo() + 30, pg_temp.u('a1'));
insert into public.campania_colportor (campania_id, usuario_id, created_at)
select pg_temp.u('e1'), pg_temp.u(s), now() - interval '40 days' from unnest(array['b1','b2','b3','b4','b5','b6','b7','b8']) s;

-- Carreras: c1 sin libros cargados (null), c2 con libros cargados que NO coinciden con el monto (999 / 1999).
insert into public.carrera (id, nombre) values (pg_temp.u('c1'), 'Teología t227'), (pg_temp.u('c2'), 'Sistemas t227'),
  (pg_temp.u('c3'), 'Teología PDF t227');
insert into public.meta_beca (id, carrera_id, tipo_campania, meta_media, meta_completa, meta_media_monto, meta_completa_monto) values
  (pg_temp.u('f1'), pg_temp.u('c1'), 'VERANO', null, null, 3000000, 6000000),
  (pg_temp.u('f2'), pg_temp.u('c2'), 'VERANO',  999, 1999, 2640000, 5280000),
  -- Teología como se cargó en producción el 08/12: los libros del PDF (79 / 159) y sus montos.
  (pg_temp.u('f3'), pg_temp.u('c3'), 'VERANO',   79,  159, 20923495, 41846990);
update public.usuario set carrera_id = pg_temp.u('c1') where id = pg_temp.u('b6');
update public.usuario set carrera_id = pg_temp.u('c2') where id = pg_temp.u('b7');
update public.usuario set carrera_id = pg_temp.u('c3') where id = pg_temp.u('b8');

-- Compra a la casa editora (bonificables): b1 528.000 · b2 527.999 · b4 2.000.000 · b3 y b5 nada.
insert into public.producto (id, nombre, categoria, es_bonificable, precio_base_compra) values
  (pg_temp.u('11'), 'Bonif t227', 'BONIFICABLES', true, 1000);
insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, fecha_pedido, estado, origen) values
  (pg_temp.u('a1'), pg_temp.u('b1'), pg_temp.u('a1'), now() - interval '5 days', 'RECIBIDO', 'COLPORTOR'),
  (pg_temp.u('a2'), pg_temp.u('b2'), pg_temp.u('a1'), now() - interval '5 days', 'RECIBIDO', 'COLPORTOR'),
  (pg_temp.u('a4'), pg_temp.u('b4'), pg_temp.u('a1'), now() - interval '5 days', 'RECIBIDO', 'COLPORTOR');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario, cantidad_recibida, deleted_at) values
  (pg_temp.u('b1'), pg_temp.u('a1'), pg_temp.u('11'), 528, 1000, null, null),
  (pg_temp.u('b2'), pg_temp.u('a2'), pg_temp.u('11'), 1, 527999, null, null),
  (pg_temp.u('b4'), pg_temp.u('a4'), pg_temp.u('11'), 2000, 1000, null, null);

-- Las becas, puestas a mano por el servidor. La meta_libros copiada (999) NO la lee la RPC.
update public.campania_colportor set tipo_beca = 'MEDIA', meta_libros = 999, meta_monto_ces = 1056000
 where campania_id = pg_temp.u('e1') and usuario_id in (pg_temp.u('b1'), pg_temp.u('b2'), pg_temp.u('b4'));
update public.campania_colportor set tipo_beca = 'COMPLETA', meta_libros = 999, meta_monto_ces = 41846990
 where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b5');

-- ---------------------------------------------------------------------------
-- 1. El parámetro
-- ---------------------------------------------------------------------------
select is((select valor from public.parametro_global where clave = 'valor_combo_beca' and deleted_at is null), 264000,
          'valor_combo_beca arranca en 264000 centavos ($2.640, el combo Pamplona a precio de compra)');
select is((select count(*)::int from public.parametro_global where clave = 'valor_combo_beca'), 1, 'una sola fila');
select is(pg_temp.cod($$ update public.parametro_global set valor = 0 where clave = 'valor_combo_beca' $$), '23514',
          'un valor menor a 1 lo rechaza el CHECK');
select is(pg_temp.cod($$ insert into public.parametro_global (clave, valor) values ('valor_combo_beca', 300000) $$), '23505',
          'no puede haber dos filas vivas de la misma clave');
select is(pg_temp.cod($$ insert into public.parametro_global (clave, valor) values ('otra_cosa', 5) $$), '23514',
          'una clave desconocida sigue rechazándola el CHECK');
select is((select count(*)::int from auditoria.audit_log where event_type = 'parametro_global_alta'
            and metadata ->> 'clave' = 'valor_combo_beca'), 0, 'la siembra no deja un cambio en audit_log');
select pg_temp.actuar_como(pg_temp.u('b1'));
select is((select valor from public.parametro_global where clave = 'valor_combo_beca' and deleted_at is null), 264000,
          'cualquier usuario autenticado lo lee (baja por el pull)');
select is(pg_temp.cod($$ update public.parametro_global set valor = 1 where clave = 'valor_combo_beca' $$), '42501',
          'un cliente con sesión no lo cambia: sin permiso de UPDATE (42501)');
select pg_temp.actuar_como_servidor();
select is((select valor from public.parametro_global where clave = 'valor_combo_beca' and deleted_at is null), 264000,
          'y el valor sigue igual');

-- ---------------------------------------------------------------------------
-- 2. libros_del_monto_de_beca
-- ---------------------------------------------------------------------------
select is(public.libros_del_monto_de_beca(null), null, 'sin monto: null');
select is(public.libros_del_monto_de_beca(0), 0, 'monto 0: 0 libros');
select is(public.libros_del_monto_de_beca(-5), 0, 'monto negativo: 0 libros');
select is(public.libros_del_monto_de_beca(1), 0, '1 centavo: menos de medio combo, 0 (se redondea, no es techo)');
select is(public.libros_del_monto_de_beca(131999), 0, 'justo debajo de medio combo: 0');
select is(public.libros_del_monto_de_beca(132000), 1, 'medio combo justo: sube a 1 (mitad para arriba)');
select is(public.libros_del_monto_de_beca(264000), 1, 'justo un combo: 1');
select is(public.libros_del_monto_de_beca(264001), 1, 'un centavo más de un combo: sigue en 1 (no es techo)');
select is(public.libros_del_monto_de_beca(41846990), 159, 'Teología completa: 418.469,90 ÷ 2.640 = 158,5 → 159 (el PDF)');
select is(public.libros_del_monto_de_beca(20923495), 79, 'Teología media: 209.234,95 ÷ 2.640 = 79,26 → 79 (el PDF; el techo daba 80)');
select is((select has_function_privilege('authenticated', 'public.libros_del_monto_de_beca(bigint)', 'execute')
           or has_function_privilege('anon', 'public.libros_del_monto_de_beca(bigint)', 'execute')), false,
          'libros_del_monto_de_beca es interna');

-- ---------------------------------------------------------------------------
-- 3. becas_de_campania: meta y faltantes al vuelo
-- ---------------------------------------------------------------------------
-- meta 1.056.000 = 4 combos; compra 528.000 = 2 combos: faltan exactamente 2.
select is(pg_temp.beca('b1'), '4|2|528000|EN_PROGRESO', 'b1: meta 4 libros, faltan 2 justos (528.000 ÷ 264.000)');
-- 528.001 de faltante: apenas más de 2 combos, se redondea a 2 (no hay techo).
select is(pg_temp.beca('b2'), '4|2|527999|EN_PROGRESO', 'b2: faltan 528.001 centavos, 2 libros (redondeo)');
select is(pg_temp.beca('b3'), '-|-|0|-', 'b3: sin beca, sin meta ni faltantes');
select is(pg_temp.beca('b4'), '4|0|2000000|ALCANZADA', 'b4: alcanzó la meta con el monto, faltan 0');
select is(pg_temp.beca('b5'), '159|159|0|EN_PROGRESO', 'b5: la meta de Teología, 159 libros, y no compró nada: faltan 159');
select is((select meta_libros from public.campania_colportor where campania_id = pg_temp.u('e1') and usuario_id = pg_temp.u('b1')), 999,
          'la meta_libros guardada en la inscripción no se tocó ni la lee la RPC');

-- El valor del combo cambia el resultado en la misma consulta: no hay nada guardado.
update public.parametro_global set valor = 528000 where clave = 'valor_combo_beca';
select is(pg_temp.beca('b1'), '2|1|528000|EN_PROGRESO', 'combo de 528.000: b1 con meta 2 y falta 1');
select is(pg_temp.beca('b2'), '2|1|527999|EN_PROGRESO', 'combo de 528.000: b2, 528.001 ÷ 528.000 = 1,0000019 → falta 1');
select is(pg_temp.beca('b5'), '79|79|0|EN_PROGRESO', 'combo de 528.000: b5, 41.846.990 ÷ 528.000 = 79,25 → 79');
select is(pg_temp.beca('b4'), '2|0|2000000|ALCANZADA', 'combo de 528.000: b4 sigue alcanzada');
-- Sin parámetro vivo: sin libros (la beca la sigue decidiendo el monto).
update public.parametro_global set deleted_at = now() where clave = 'valor_combo_beca' and deleted_at is null;
select is(pg_temp.beca('b1'), '-|-|528000|EN_PROGRESO', 'sin el parámetro: sin meta ni faltantes en libros, el estado sigue por el monto');
select is(pg_temp.beca('b4'), '-|0|2000000|ALCANZADA', 'sin el parámetro: b4 sigue ALCANZADA y no le faltan libros (0 no depende del combo)');
update public.parametro_global set deleted_at = null, valor = 264000 where clave = 'valor_combo_beca';
select is(pg_temp.beca('b1'), '4|2|528000|EN_PROGRESO', 'vuelto a 264.000: b1 como al principio');

-- Una compra nueva baja el faltante en la próxima consulta.
update public.pedido_item set cantidad = 1056 where id = pg_temp.u('b1');
select is(pg_temp.beca('b1'), '4|0|1056000|ALCANZADA', 'b1 compra 528 libros más: alcanzada, faltan 0');

-- Piso 1: a b2 le faltan 100 centavos (menos de medio combo, el redondeo da 0) pero no alcanzó la meta: falta 1, no 0.
update public.pedido_item set precio_unitario = 1055900 where id = pg_temp.u('b2');
select is(pg_temp.beca('b2'), '4|1|1055900|EN_PROGRESO', 'a b2 le faltan 100 centavos y no alcanzó la meta: «falta 1», nunca 0 sin alcanzarla');
update public.pedido_item set precio_unitario = 1056000 where id = pg_temp.u('b2');
select is(pg_temp.beca('b2'), '4|0|1056000|ALCANZADA', 'y con el monto justo en la meta: alcanzada, faltan 0');

-- ---------------------------------------------------------------------------
-- 4. meta_beca con los libros en null
-- ---------------------------------------------------------------------------
select col_is_null('public', 'meta_beca', 'meta_media', 'meta_beca.meta_media puede ir null');
select col_is_null('public', 'meta_beca', 'meta_completa', 'meta_beca.meta_completa puede ir null');
select is((select count(*)::int from public.meta_beca where id = pg_temp.u('f1') and meta_media is null), 1,
          'una meta sin libros se puede cargar');
select is((select count(*)::int from public.meta_beca where meta_media is not null and meta_completa is not null
            and id not in (pg_temp.u('f1'))), (select count(*)::int from public.meta_beca where id <> pg_temp.u('f1')),
          'lo ya cargado se conserva con sus libros');

-- asignar_beca con libros null en meta_beca: los deriva del monto (3.000.000 ÷ 264.000 = 11,36 → 11).
select is(pg_temp.asig(array['b6'], 'MEDIA'), 'b6:MEDIA:11:3000000', 'asignar sin libros cargados: meta_libros = 11 desde el monto');
select is(pg_temp.asig(array['b6'], 'COMPLETA'), 'b6:COMPLETA:23:6000000', 'beca completa: 6.000.000 ÷ 264.000 = 22,7 → 23');
-- Con libros cargados el respaldo es el cargado (no se pisa lo que ya hay).
select is(pg_temp.asig(array['b7'], 'MEDIA'), 'b7:MEDIA:999:2640000', 'asignar con libros cargados: queda el cargado (respaldo de la copia)');

-- La meta de producción (Teología, media beca): la copia del teléfono (asignar_beca) y Becas dicen lo mismo que el PDF: 79.
select is(pg_temp.asig(array['b8'], 'MEDIA'), 'b8:MEDIA:79:20923495', 'Teología media: la copia de la inscripción es 79, la del PDF');
select is(pg_temp.beca('b8'), '79|79|0|EN_PROGRESO', 'y Becas dice lo mismo: meta 79 y, sin compras, faltan 79 (el techo daba 80)');
select is(pg_temp.catalogo('c3'), '79:20923495:159:41846990', 'y el catálogo: 79 y 159, las del PDF');

-- carreras_de_beca: siempre derivado del monto.
select is(pg_temp.catalogo('c1'), '11:3000000:23:6000000', 'catálogo: libros derivados del monto aunque meta_beca no los tenga');
select is(pg_temp.catalogo('c2'), '10:2640000:20:5280000', 'catálogo: ignora los libros cargados (999 / 1999) y calcula 10 / 20');

select * from finish();
rollback;
