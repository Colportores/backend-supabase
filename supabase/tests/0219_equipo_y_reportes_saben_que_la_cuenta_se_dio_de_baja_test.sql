-- pgTAP · migración 0219 (backend-supabase#343, HU-AUTH-013; decisión de Cristian del 03/12, «Baja e insc.», y del orquestador del
-- 03/12: el aviso dice quién dio la baja): las lecturas de Equipo y Reportes traen, de la persona inscripta cuya cuenta se dio de
-- baja, cuándo y quién (cuenta_dada_de_baja_en / cuenta_dada_de_baja_origen: PROPIA o ADMIN) y NO la sacan de la lista.
--   1. La premisa: con las cuentas vivas las tres columnas nuevas son null y la lista es la de siempre.
--   2. La baja no toca la inscripción: Lucía la pide con dar_de_baja_mi_cuenta (0214) y su fila de campania_colportor queda idéntica.
--   3. Las dos lecturas (colportores_de_campania y zonas_por_colportor) muestran a Lucía con la fecha y PROPIA,
--      con su zona, y sin cambiar el orden; Mauro (ADMIN), Nora (sin evento: ADMIN), Olga (reactivada: null) y Rosa (el último
--      evento manda: ADMIN) por origen.
--   4. La paginación sigue sin repetir ni saltear filas con la persona de baja en medio; los permisos y los privilegios no cambian.
--   5. quitar_de_campania (0192) funciona sobre la inscripción de una cuenta dada de baja, la de la administración y la de sin
--      evento; después sale de las listas y la inscripción queda de baja.
--   6. Leer no escribe nada (ni en audit_log ni en usuario).
-- Va en una transacción (audit_log solo se agrega y no se puede limpiar).

begin;
select * from no_plan();

create or replace function pg_temp.actuar_como(p_uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('role', 'authenticated', true);
end $$;

create or replace function pg_temp.como_servidor() returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
end $$;

create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000219' || p)::uuid;
$$;

create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;

-- La lista de una de las tres lecturas, como texto: «Apellido=origen» (origen null = «-»), en el orden en que vuelven.
create or replace function pg_temp.lista(p_fn text, p_camp text, p_limite integer default null, p_desde integer default 0)
returns text language plpgsql as $$
declare v text;
begin
  execute format($f$
    select coalesce(string_agg(r.apellido || '=' || coalesce(r.cuenta_dada_de_baja_origen, '-'), ',' order by o), '(vacía)')
      from (select r.*, row_number() over () o from public.%I($1, $2, $3) r) r$f$, p_fn)
    into v using pg_temp.u(p_camp), p_limite, p_desde;
  return v;
end $$;

-- La fecha de la baja que trae una de las lecturas para un apellido («-» si no trae ninguna; «sin fila» si no figura).
create or replace function pg_temp.fecha(p_fn text, p_camp text, p_apellido text) returns text language plpgsql as $$
declare v text;
begin
  execute format($f$
    select coalesce((select coalesce(r.cuenta_dada_de_baja_en::text, '-') from public.%I($1) r where r.apellido = $2), 'sin fila')$f$, p_fn)
    into v using pg_temp.u(p_camp), p_apellido;
  return v;
end $$;

-- --- fixtures ------------------------------------------------------------------
-- Staff: a1 Marta (coordinadora de la campaña), ad administración. Inscriptos (apellido):
--   b1 Alvarez (Lucía: la baja la pide ella, PROPIA)       b2 Benitez (Mauro: baja de la administración, ADMIN)
--   b3 Cabrera (Nora: de baja sin evento, ADMIN)           b4 Duarte (Pedro: cuenta viva)
--   b5 Espino (Olga: pidió la baja y la cuenta volvió: null)   b6 Fagundez (Rosa: pidió la baja y después la dio la administración)
-- Campaña e1 en curso (m1); ciudad c1 con la zona Centro; todos inscriptos con esa zona.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'eub-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','ad','b1','b2','b3','b4','b5','b6']) s;

update public.usuario u set nombre = x.n, apellido = x.a
  from (values ('a1','Marta','Zubia'), ('ad','Admin','Zeta'), ('b1','Lucía','Alvarez'), ('b2','Mauro','Benitez'),
               ('b3','Nora','Cabrera'), ('b4','Pedro','Duarte'), ('b5','Olga','Espino'), ('b6','Rosa','Fagundez')) x(s, n, a)
 where u.id = pg_temp.u(x.s);

insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COORDINADOR'), ('ad','ADMIN'), ('b1','COLPORTOR'), ('b2','COLPORTOR'), ('b3','COLPORTOR'),
               ('b4','COLPORTOR'), ('b5','COLPORTOR'), ('b6','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;

insert into public.pais (id, nombre, iso_code) values (pg_temp.u('c0'), 'Pais eub', 'ZW');
insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro, zoom_inicial)
values (pg_temp.u('c1'), 'Ciudad eub', 'Departamento de prueba', pg_temp.u('c0'), -34.90, -56.16, 13);

insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'En curso eub', 'VERANO', public.hoy_montevideo() - 30, null, pg_temp.u('a1'));
insert into public.campania_ciudad (id, campania_id, ciudad_id) values (pg_temp.u('71'), pg_temp.u('e1'), pg_temp.u('c1'));
insert into public.zona (id, nombre, campania_ciudad_id, tipo_forma, centro_lat, centro_lon, radio_m)
values (pg_temp.u('d1'), 'Centro eub', pg_temp.u('71'), 'RADIAL', -34.90, -56.16, 300);

insert into public.campania_colportor (id, campania_id, usuario_id, zona_id, created_at)
select pg_temp.u('f' || right(s, 1)), pg_temp.u('e1'), pg_temp.u(s), pg_temp.u('d1'), now() - interval '20 days'
  from unnest(array['b1','b2','b3','b4','b5','b6']) s;

-- --- 1. La premisa: nadie está de baja -----------------------------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.lista('colportores_de_campania', 'e1'), 'Alvarez=-,Benitez=-,Cabrera=-,Duarte=-,Espino=-,Fagundez=-',
          '1 · colportores_de_campania(): con las cuentas vivas, las seis y el origen en null');
select is(pg_temp.lista('zonas_por_colportor', 'e1'), 'Alvarez=-,Benitez=-,Cabrera=-,Duarte=-,Espino=-,Fagundez=-',
          '1 · zonas_por_colportor(): lo mismo');
select pg_temp.como_servidor();

-- --- 2. La baja de Lucía no toca la inscripción --------------------------------
create temp table antes as
select to_jsonb(cc) as fila from public.campania_colportor cc where cc.id = pg_temp.u('f1');

select pg_temp.actuar_como(pg_temp.u('b1'));
select is((select count(*)::int from public.dar_de_baja_mi_cuenta(0) b where not b.ya_estaba), 1,
          '2 · Lucía pide la baja de su cuenta (0214) y se la dan');
select pg_temp.como_servidor();

select is((select to_jsonb(cc) from public.campania_colportor cc where cc.id = pg_temp.u('f1')), (select fila from antes),
          '2 · la baja no toca su inscripción: la fila de campania_colportor queda idéntica (viva, con su zona)');
select ok((select u.deleted_at is not null from public.usuario u where u.id = pg_temp.u('b1')), '2 · y su cuenta quedó de baja');

-- Las otras: Mauro (la administración, con el evento), Nora (a mano, sin evento), Olga (pidió y la cuenta volvió), Rosa (pidió y
-- después la dio la administración: manda el último evento).
select auditoria.registrar('cuenta_dada_de_baja', 'usuario', pg_temp.u('b2'), pg_temp.u('b2'), jsonb_build_object('origen', 'ADMIN'));
update public.usuario set deleted_at = now() where id = pg_temp.u('b2');
update public.usuario set deleted_at = now() where id = pg_temp.u('b3');
insert into auditoria.audit_log (created_at, event_type, target_user_id, tabla, fila_id, metadata)
values (now() - interval '2 days', 'cuenta_dada_de_baja', pg_temp.u('b5'), 'usuario', pg_temp.u('b5'), '{"origen": "PROPIA"}'),
       (now() - interval '3 days', 'cuenta_dada_de_baja', pg_temp.u('b6'), 'usuario', pg_temp.u('b6'), '{"origen": "PROPIA"}'),
       (now() - interval '1 day',  'cuenta_dada_de_baja', pg_temp.u('b6'), 'usuario', pg_temp.u('b6'), '{"origen": "ADMIN"}');
update public.usuario set deleted_at = now() - interval '1 day' where id = pg_temp.u('b6');
-- l5: su cuenta se dio de baja y volvió (deleted_at null): no hay nada que avisar.

create temp table antes_de_leer as
select (select count(*) from auditoria.audit_log) as eventos, (select count(*) from public.usuario where deleted_at is not null) as bajas;

-- Las fechas de baja, para comparar (la coordinadora no lee `usuario`).
select set_config('t.baja_b1', (select deleted_at::text from public.usuario where id = pg_temp.u('b1')), false),
       set_config('t.baja_b6', (select deleted_at::text from public.usuario where id = pg_temp.u('b6')), false);

-- --- 3. Las tres lecturas la muestran, con quién dio la baja -------------------
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.lista('colportores_de_campania', 'e1'), 'Alvarez=PROPIA,Benitez=ADMIN,Cabrera=ADMIN,Duarte=-,Espino=-,Fagundez=ADMIN',
          '3 · colportores_de_campania(): sigue la lista entera, en el mismo orden, con el origen de cada baja');
select is(pg_temp.lista('zonas_por_colportor', 'e1'), 'Alvarez=PROPIA,Benitez=ADMIN,Cabrera=ADMIN,Duarte=-,Espino=-,Fagundez=ADMIN',
          '3 · zonas_por_colportor() (Equipo y la lista de Reportes): lo mismo');

select is(pg_temp.fecha('colportores_de_campania', 'e1', 'Alvarez'),
          current_setting('t.baja_b1'),
          '3 · la fecha de la baja de Lucía es usuario.deleted_at (colportores_de_campania)');
select is(pg_temp.fecha('zonas_por_colportor', 'e1', 'Alvarez'),
          current_setting('t.baja_b1'), '3 · y en zonas_por_colportor');
select is(pg_temp.fecha('zonas_por_colportor', 'e1', 'Fagundez'),
          current_setting('t.baja_b6'),
          '3 · la fecha es la de la cuenta, no la de ningún evento');
select is(pg_temp.fecha('zonas_por_colportor', 'e1', 'Duarte') || '|' || pg_temp.fecha('zonas_por_colportor', 'e1', 'Espino'), '-|-',
          '3 · con la cuenta viva (Pedro, y Olga que volvió) la fecha es null');

-- Sigue con su zona, su estado y lo demás: la baja de la cuenta no cambia lo que se ve de la inscripción.
select is((select r.zona_nombre from public.colportores_de_campania(pg_temp.u('e1')) r where r.apellido = 'Alvarez'), 'Centro eub',
          '3 · Lucía sigue con su zona en colportores_de_campania()');
select is((select r.zona_nombre from public.zonas_por_colportor(pg_temp.u('e1')) r where r.apellido = 'Alvarez'), 'Centro eub',
          '3 · y en zonas_por_colportor()');
select is((select r.suspendido from public.colportores_de_campania(pg_temp.u('e1')) r where r.apellido = 'Alvarez'), false,
          '3 · no está suspendida: la baja y la suspensión son cosas distintas');

-- becas_de_campania() NO cambia: sigue sin listar la cuenta dada de baja (la beca no se le asigna, 0117/0132).
select is((select string_agg(r.apellido, ',' order by r.apellido) from public.becas_de_campania(pg_temp.u('e1')) r),
          'Duarte,Espino', '3 · becas_de_campania() sigue sin listar las cuentas dadas de baja (Rosa, la baja de la administración, tampoco)');

-- --- 4. Paginación y permisos ---------------------------------------------------
select is(pg_temp.lista('colportores_de_campania', 'e1', 2, 0) || '/' || pg_temp.lista('colportores_de_campania', 'e1', 2, 2)
          || '/' || pg_temp.lista('colportores_de_campania', 'e1', 2, 4),
          'Alvarez=PROPIA,Benitez=ADMIN/Cabrera=ADMIN,Duarte=-/Espino=-,Fagundez=ADMIN',
          '4 · paginada de a dos: ni repite ni saltea a nadie, con la persona de baja en la primera página');
select is(pg_temp.lista('zonas_por_colportor', 'e1', 4, 2), 'Cabrera=ADMIN,Duarte=-,Espino=-,Fagundez=ADMIN',
          '4 · zonas_por_colportor() paginada: el desplazamiento corta donde dice');
select pg_temp.como_servidor();

select pg_temp.actuar_como(pg_temp.u('b4'));
select is(pg_temp.error_de('select * from public.colportores_de_campania(pg_temp.u(''e1''))'), '42501',
          '4 · un colportor sigue sin poder leer el equipo (colportores_de_campania)');
select is(pg_temp.error_de('select * from public.zonas_por_colportor(pg_temp.u(''e1''))'), '42501',
          '4 · ni zonas_por_colportor');
select pg_temp.como_servidor();

select is((select array_agg(format('%s:%s', r, has_function_privilege(r, 'public.origen_de_la_baja_de_la_cuenta(uuid)', 'execute')) order by r)
             from unnest(array['anon','authenticated','service_role']) r),
          array['anon:f','authenticated:f','service_role:f'],
          '4 · el helper del origen no lo ejecuta ningún rol de la API');
select is((select array_agg(format('%s:%s', r, has_function_privilege(r, 'public.zonas_por_colportor(uuid, integer, integer)', 'execute')) order by r)
             from unnest(array['anon','authenticated','service_role']) r),
          array['anon:f','authenticated:t','service_role:f'],
          '4 · zonas_por_colportor() sigue solo para authenticated');
select is((select array_agg(format('%s:%s', r, has_function_privilege(r, 'public.colportores_de_campania(uuid, integer, integer)', 'execute')) order by r)
             from unnest(array['anon','authenticated','service_role']) r),
          array['anon:f','authenticated:t','service_role:t'], '4 · colportores_de_campania() sigue abierta a service_role (como desde la 0015)');
select is((select count(*)::int
             from pg_proc p
            where p.oid in ('public.colportores_de_campania(uuid, integer, integer)'::regprocedure,
                            'public.zonas_por_colportor(uuid, integer, integer)'::regprocedure,
                            'public.origen_de_la_baja_de_la_cuenta(uuid)'::regprocedure)
              and p.prosecdef and p.proconfig = array['search_path=""']),
          3, '4 · las tres son SECURITY DEFINER con search_path vacío');

-- La forma: las dos columnas nuevas van AL FINAL, sin tocar las anteriores.
select is((select pg_get_function_result('public.colportores_de_campania(uuid,integer,integer)'::regprocedure)),
          'TABLE(usuario_id uuid, nombre text, apellido text, zona_id uuid, zona_nombre text, suspendido boolean, email text, estado text, cuenta_dada_de_baja_en timestamp with time zone, cuenta_dada_de_baja_origen text)',
          '4 · colportores_de_campania(): las columnas de antes y, al final, las dos nuevas');
select is((select substr(r, position('casas_registradas' in r)) from (select pg_get_function_result('public.zonas_por_colportor(uuid,integer,integer)'::regprocedure) r) x),
          'casas_registradas integer, cuenta_dada_de_baja_en timestamp with time zone, cuenta_dada_de_baja_origen text)',
          '4 · zonas_por_colportor(): las dos nuevas al final');

-- El helper, directo.
select is(public.origen_de_la_baja_de_la_cuenta(pg_temp.u('b1')), 'PROPIA', '4 · helper: la baja que pidió ella es PROPIA');
select is(public.origen_de_la_baja_de_la_cuenta(pg_temp.u('b6')), 'ADMIN', '4 · helper: el último evento manda (ADMIN)');
select is(public.origen_de_la_baja_de_la_cuenta(pg_temp.u('b3')), 'ADMIN', '4 · helper: sin evento, ADMIN (no se afirma que la pidió ella)');
select is(public.origen_de_la_baja_de_la_cuenta(pg_temp.u('b5')), null, '4 · helper: la cuenta que volvió no tiene origen');
select is(public.origen_de_la_baja_de_la_cuenta(pg_temp.u('b4')), null, '4 · helper: la cuenta viva tampoco');
select is(public.origen_de_la_baja_de_la_cuenta('01920000-0000-7000-8000-0000000219ff'::uuid), null, '4 · helper: una persona que no existe, null');

-- --- 5. «Quitar de la campaña» funciona sobre una cuenta dada de baja ----------
select pg_temp.actuar_como(pg_temp.u('a1'));
select is((select q.estado from public.quitar_de_campania(pg_temp.u('e1'), pg_temp.u('b1')) q) is not null, true,
          '5 · Marta quita a Lucía (su cuenta está de baja): la función contesta');
select is(pg_temp.error_de(format('select * from public.quitar_de_campania(%L, %L)', pg_temp.u('e1'), pg_temp.u('b1'))), 'QC003',
          '5 · y quitarla otra vez es QC003, como siempre');
select is((select count(*)::int from public.quitar_de_campania(pg_temp.u('e1'), pg_temp.u('b2'))), 1,
          '5 · también la de la baja de la administración (Mauro)');
select is((select count(*)::int from public.quitar_de_campania(pg_temp.u('e1'), pg_temp.u('b3'))), 1,
          '5 · y la de la baja sin evento (Nora)');
select pg_temp.como_servidor();

select is((select array_agg(cc.usuario_id::text order by cc.usuario_id)
             from public.campania_colportor cc where cc.campania_id = pg_temp.u('e1') and cc.deleted_at is not null),
          array[pg_temp.u('b1')::text, pg_temp.u('b2')::text, pg_temp.u('b3')::text],
          '5 · sus tres inscripciones quedaron de baja (y solo esas)');
select is((select cc.zona_id from public.campania_colportor cc where cc.id = pg_temp.u('f1')), null,
          '5 · como con cualquier quitada: sin zona');

select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.lista('zonas_por_colportor', 'e1'), 'Duarte=-,Espino=-,Fagundez=ADMIN',
          '5 · ya quitadas, salen de la lista; Rosa (cuenta dada de baja, todavía inscripta) sigue marcada');
select is(pg_temp.lista('colportores_de_campania', 'e1'), 'Duarte=-,Espino=-,Fagundez=ADMIN', '5 · en colportores_de_campania() también');
select pg_temp.como_servidor();

-- --- 6. Leer no escribe --------------------------------------------------------
select is((select count(*) from auditoria.audit_log) - (select eventos from antes_de_leer), 3::bigint,
          '6 · lo único que se escribió desde que empezaron las lecturas son los tres eventos de «quitar» (las lecturas no escriben)');
select is((select count(*) from public.usuario where deleted_at is not null), (select bajas from antes_de_leer),
          '6 · y las cuentas dadas de baja siguen siendo las mismas');

select * from finish();
rollback;
