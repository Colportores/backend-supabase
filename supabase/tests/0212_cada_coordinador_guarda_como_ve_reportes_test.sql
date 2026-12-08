-- pgTAP · cada coordinador guarda cómo ve Reportes: sus columnas y sus gráficos
-- (migración 0212, backend-supabase#325, HU-REP-002; decisión de Cristian del 30/11, vista 32 · K)
--
-- Marta (c1) saca columnas, ordena y cambia un gráfico; lo ve igual al volver. Jorge (c2), que coordina lo mismo y nunca cambió
-- nada, ve lo de todos. Casos:
--   1. forma: una fila por coordinador, baja lógica, sin DELETE, RLS prendida, solo nube (no está en sync.entidad);
--   2. la validación (la misma que el panel): lista conocida de columnas y de cifras, tipos, períodos, sin claves de más ni de
--      menos, sin repetidos, tope de gráficos; nada se recorta en silencio;
--   3. leer sin haber guardado nada devuelve [] y null (lo de todos; desde 0223 el null de gráficos es «sin elegir» y [] es «ninguno»); guardar y volver a leer devuelve lo mismo, en el mismo orden;
--   4. «Restablecer» (guardar [] y null) deja la fila vacía, sin borrarla; una fila dada de baja vuelve al guardar;
--   5. RLS: Jorge no ve ni pisa lo de Marta (RPC y tabla directa); un ADMIN sin rol de coordinador, un colportor, una cuenta
--      suspendida y quien no tiene sesión no leen ni escriben;
--   6. un error de validación no cambia lo ya guardado; un PATCH directo con forma inválida también se rechaza.
-- Va en una transacción.
begin;
select * from no_plan();

create or replace function pg_temp.actuar_como(p_uid uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('role', 'authenticated', true);
end $$;
create or replace function pg_temp.sin_sesion() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', '', true);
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
  select ('01920000-0000-7000-8000-0000000212' || p)::uuid;
$$;
-- SQLSTATE o 'ok' de lo que hace una sentencia.
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;
-- Mensaje de lo que hace una sentencia (o null si anduvo).
create or replace function pg_temp.mensaje_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then
  return sqlerrm;
end $$;
-- Un gráfico válido.
create or replace function pg_temp.g(p_cifra text, p_tipo text, p_periodo text) returns jsonb language sql as $$
  select jsonb_build_object('cifra', p_cifra, 'tipo', p_tipo, 'periodo', p_periodo);
$$;
-- Las columnas que ve Marta (K · 06): sin HORAS ni BONIFICABLES, % por cobrar primero.
create or replace function pg_temp.mias() returns jsonb language sql as $$
  select '["porCobrar","visitas","casas","porcentajeRechazo","porcentajeNoContesta","presentaciones","ventas","monto"]'::jsonb;
$$;
create or replace function pg_temp.filas_de(p text) returns integer language sql as $$
  select count(*)::int from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u(p);
$$;

-- --- fixtures (como postgres) --------------------------------------------------
-- c1 Marta y c2 Jorge (COORDINADOR) · a1 ADMIN solo · a2 ADMIN y COORDINADOR · e1 COLPORTOR · f1 coordinador suspendido.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'reportes212-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['c1', 'c2', 'a1', 'a2', 'e1', 'f1']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.p), r.id
  from (values ('c1', 'COORDINADOR'), ('c2', 'COORDINADOR'), ('a1', 'ADMIN'), ('a2', 'ADMIN'), ('a2', 'COORDINADOR'),
               ('e1', 'COLPORTOR'), ('f1', 'COORDINADOR')) x(p, codigo)
  join public.rol r on r.codigo = x.codigo;
update public.usuario set suspendido_en = now() where id = pg_temp.u('f1');

-- ---------------------------------------------------------------------------
-- 1. Forma
-- ---------------------------------------------------------------------------
select has_table('public', 'preferencia_reportes_coordinador', 'la tabla existe');
select col_not_null('public', 'preferencia_reportes_coordinador', 'usuario_id', 'el dueño es obligatorio');
select col_has_default('public', 'preferencia_reportes_coordinador', 'columnas', 'columnas nace vacía');
select col_is_null('public', 'preferencia_reportes_coordinador', 'graficos', 'graficos admite null: sin elegir (0223; en 0212 nacía [])');
select is((select count(*)::int from pg_constraint
            where conrelid = 'public.preferencia_reportes_coordinador'::regclass and contype = 'u'
              and conname = 'preferencia_reportes_coordinador_usuario_key'), 1, 'una fila por coordinador (usuario_id único)');
select is((select relrowsecurity from pg_class where oid = 'public.preferencia_reportes_coordinador'::regclass), true, 'la RLS está prendida');
select is((select count(*)::int from sync.entidad where tabla = 'public.preferencia_reportes_coordinador'::regclass), 0,
          'solo nube: no está en sync.entidad (el panel no es offline)');
select is(has_table_privilege('authenticated', 'public.preferencia_reportes_coordinador', 'delete'), false, 'nadie borra la fila (baja lógica)');
select is(has_table_privilege('anon', 'public.preferencia_reportes_coordinador', 'select'), false, 'anon no lee');
select is(has_function_privilege('anon', 'public.preferencias_de_reporte()', 'execute'), false, 'anon no lee por la RPC');
select is(has_function_privilege('anon', 'public.guardar_preferencias_reporte(jsonb, jsonb, boolean)', 'execute'), false, 'anon no guarda por la RPC');
select is(has_function_privilege('authenticated', 'public.guardar_preferencias_reporte(jsonb, jsonb, boolean)', 'execute'), true, 'authenticated sí');
select is(has_function_privilege('anon', 'public.error_de_preferencia_de_reporte(jsonb, jsonb)', 'execute'), false, 'la validación pura tampoco es de anon');

-- ---------------------------------------------------------------------------
-- 2. La validación: la lista conocida
-- ---------------------------------------------------------------------------
select is(public.error_de_preferencia_de_reporte('[]', '[]'), null, 'vacío es válido: las de todos');
select is(public.error_de_preferencia_de_reporte(pg_temp.mias(), jsonb_build_array(pg_temp.g('porcentajeRechazo', 'linea', 'ultimas_8'),
                                                                                  pg_temp.g('ventas', 'barras', 'toda_la_campania'),
                                                                                  pg_temp.g('porCobrar', 'cifra', 'ultimas_12'))),
          null, 'lo que armó Marta es válido');
select is(public.error_de_preferencia_de_reporte(
            '["horas","visitas","casas","presentaciones","porcentajeRechazo","porcentajeNoContesta","ventas","bonificables","monto","porCobrar","diasTrabajados","promedio","acompaniadas"]', '[]'),
          null, 'las 13 columnas conocidas, en ese orden, son válidas');
select is(public.error_de_preferencia_de_reporte('["horas"]', jsonb_build_array(pg_temp.g('acompaniadas', 'barras', 'ultimas_8'))), null,
          'una de las del rango libre también es cifra conocida');

-- columnas
select is(public.error_de_preferencia_de_reporte(null, '[]'), 'PR001', 'columnas null');
select is(public.error_de_preferencia_de_reporte('"horas"', '[]'), 'PR001', 'columnas que no es una lista (texto)');
select is(public.error_de_preferencia_de_reporte('{"horas": true}', '[]'), 'PR001', 'columnas que no es una lista (objeto)');
select is(public.error_de_preferencia_de_reporte('null'::jsonb, '[]'), 'PR001', 'columnas null de json');
select is(public.error_de_preferencia_de_reporte('["horas","marte"]', '[]'), 'PR001', 'una columna que no existe');
select is(public.error_de_preferencia_de_reporte('["Horas"]', '[]'), 'PR001', 'mayúsculas distintas: no es la misma');
select is(public.error_de_preferencia_de_reporte('["COLPORTOR"]', '[]'), 'PR001', 'COLPORTOR va siempre primera y no figura');
select is(public.error_de_preferencia_de_reporte('["horas","horas"]', '[]'), 'PR001', 'una columna repetida');
select is(public.error_de_preferencia_de_reporte('["horas",7]', '[]'), 'PR001', 'un elemento que no es texto');
select is(public.error_de_preferencia_de_reporte('[null]', '[]'), 'PR001', 'un elemento null');
select is(public.error_de_preferencia_de_reporte('["horas","visitas","casas","presentaciones","porcentajeRechazo","porcentajeNoContesta","ventas","bonificables","monto","porCobrar","diasTrabajados","promedio","acompaniadas","horas"]', '[]'),
          'PR001', 'más columnas que las conocidas');

-- gráficos
select is(public.error_de_preferencia_de_reporte('[]', null), null, 'graficos null: sin elegir es válido (0223)');
select is(public.error_de_preferencia_de_reporte('[]', 'null'::jsonb), 'PR002', 'graficos null de json: la tabla no lo guarda');
select is(public.error_de_preferencia_de_reporte('[]', '{"cifra":"horas"}'), 'PR002', 'graficos que no es una lista');
select is(public.error_de_preferencia_de_reporte('[]', '["horas"]'), 'PR002', 'un gráfico que no es un objeto');
select is(public.error_de_preferencia_de_reporte('[]', jsonb_build_array(pg_temp.g('marte', 'barras', 'ultimas_8'))), 'PR002', 'una cifra que no existe');
select is(public.error_de_preferencia_de_reporte('[]', jsonb_build_array(pg_temp.g('horas', 'torta', 'ultimas_8'))), 'PR002', 'un tipo que no existe');
select is(public.error_de_preferencia_de_reporte('[]', jsonb_build_array(pg_temp.g('horas', 'barras', 'ultimas_9'))), 'PR002', 'un período que no existe');
select is(public.error_de_preferencia_de_reporte('[]', '[{"cifra":"horas","tipo":"barras"}]'), 'PR002', 'falta una clave');
select is(public.error_de_preferencia_de_reporte('[]', '[{"cifra":"horas","tipo":"barras","periodo":"ultimas_8","color":"rojo"}]'), 'PR002', 'sobra una clave');
select is(public.error_de_preferencia_de_reporte('[]', '[{"cifra":7,"tipo":"barras","periodo":"ultimas_8"}]'), 'PR002', 'una cifra que no es texto');
select is(public.error_de_preferencia_de_reporte('[]', '[{"cifra":null,"tipo":"barras","periodo":"ultimas_8"}]'), 'PR002', 'una cifra null');
select is(public.error_de_preferencia_de_reporte('[]', '[{"cifra":"horas","tipo":"barras","periodo":"ultimas_8"}, null]'), 'PR002', 'un gráfico null en la lista');
-- tope: 20 pasan, 21 no
select is(public.error_de_preferencia_de_reporte('[]', (select jsonb_agg(pg_temp.g('horas', 'barras', 'ultimas_8')) from generate_series(1, 20))), null,
          'justo en el tope (20 gráficos)');
select is(public.error_de_preferencia_de_reporte('[]', (select jsonb_agg(pg_temp.g('horas', 'barras', 'ultimas_8')) from generate_series(1, 21))), 'PR003',
          'uno más que el tope');

-- ---------------------------------------------------------------------------
-- 3. Marta guarda y vuelve a leer; Jorge ve lo de todos
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c1'));
select results_eq($$select columnas, graficos, actualizado_en from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, null::timestamptz)$$,
                  'Marta, que nunca guardó nada, lee [] y null (lo de todos) y sin fecha');
select is((select count(*)::int from public.preferencias_de_reporte()), 1, 'una sola fila de respuesta aunque no haya nada guardado');

select results_eq(
  $$select columnas, graficos from public.guardar_preferencias_reporte(pg_temp.mias(),
      jsonb_build_array(pg_temp.g('porCobrar', 'barras', 'ultimas_8'), pg_temp.g('porcentajeRechazo', 'linea', 'ultimas_8'), pg_temp.g('ventas', 'barras', 'ultimas_8')))$$,
  $$select pg_temp.mias(), jsonb_build_array(pg_temp.g('porCobrar', 'barras', 'ultimas_8'), pg_temp.g('porcentajeRechazo', 'linea', 'ultimas_8'), pg_temp.g('ventas', 'barras', 'ultimas_8'))$$,
  'guardar devuelve lo guardado');
select results_eq($$select columnas, graficos from public.preferencias_de_reporte()$$,
                  $$select pg_temp.mias(), jsonb_build_array(pg_temp.g('porCobrar', 'barras', 'ultimas_8'), pg_temp.g('porcentajeRechazo', 'linea', 'ultimas_8'), pg_temp.g('ventas', 'barras', 'ultimas_8'))$$,
                  'al volver a entrar (en otra computadora) lee lo mismo, en el mismo orden');
select isnt((select actualizado_en from public.preferencias_de_reporte()), null, 'y la fecha del guardado');
select is(pg_temp.filas_de('c1'), 1, 'una fila para Marta');

-- Cambia un gráfico y el orden: vale el último guardado entero, no una mezcla.
select is((select columnas from public.guardar_preferencias_reporte('["ventas","horas"]', jsonb_build_array(pg_temp.g('horas', 'cifra', 'toda_la_campania')))),
          '["ventas","horas"]'::jsonb, 'guardar de nuevo reemplaza las dos listas enteras');
select is((select graficos from public.preferencias_de_reporte()), jsonb_build_array(pg_temp.g('horas', 'cifra', 'toda_la_campania')),
          'y los gráficos también');
select is(pg_temp.filas_de('c1'), 1, 'sigue siendo una sola fila (no se duplica)');
select is((select sync_version from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), 1::bigint,
          'la versión sube con cada cambio, como en las demás tablas (la estampa el servidor)');

-- Jorge, que nunca cambió nada, no ve lo de Marta.
select pg_temp.actuar_como(pg_temp.u('c2'));
select results_eq($$select columnas, graficos, actualizado_en from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, null::timestamptz)$$, 'Jorge ve lo de todos');
select is((select count(*)::int from public.preferencia_reportes_coordinador), 0, 'la tabla directa no le muestra nada de Marta');

-- Jorge guarda lo suyo: lo de Marta no se mueve y se parecen solo en que cada uno ve lo propio.
select is((select columnas from public.guardar_preferencias_reporte('["monto"]', '[]')), '["monto"]'::jsonb, 'Jorge guarda lo suyo');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is((select columnas from public.preferencias_de_reporte()), '["ventas","horas"]'::jsonb, 'Marta sigue viendo lo suyo: Jorge no la pisó');
select is((select count(*)::int from public.preferencia_reportes_coordinador), 1, 'y en la tabla solo ve su fila');

-- ---------------------------------------------------------------------------
-- 4. «Restablecer» y la baja lógica
-- ---------------------------------------------------------------------------
select results_eq($$select columnas, graficos from public.guardar_preferencias_reporte('[]', null)$$, $$values ('[]'::jsonb, null::jsonb)$$,
                  '«Restablecer»: [] y null (0223: [] de gráficos ya es «ninguno»)');
select is(pg_temp.filas_de('c1'), 1, 'la fila no se borra: queda vacía');
select results_eq($$select columnas, graficos from public.preferencias_de_reporte()$$, $$values ('[]'::jsonb, null::jsonb)$$,
                  'y vuelve a ver lo de todos');
select is((select deleted_at from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), null, 'sin baja');

-- Una fila dada de baja (por el servidor) se lee como vacía y vuelve al guardar.
select pg_temp.como_servidor();
update public.preferencia_reportes_coordinador set columnas = '["horas"]', deleted_at = now() where usuario_id = pg_temp.u('c1');
select pg_temp.actuar_como(pg_temp.u('c1'));
select results_eq($$select columnas, graficos, actualizado_en from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, null::timestamptz)$$, 'una fila dada de baja se lee como vacía');
select is((select columnas from public.guardar_preferencias_reporte('["casas"]', '[]')), '["casas"]'::jsonb, 'al guardar, vuelve');
select is((select deleted_at from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), null, 'con la baja levantada');
select is(pg_temp.filas_de('c1'), 1, 'sigue siendo la misma fila');

-- ---------------------------------------------------------------------------
-- 5. RLS: nadie toca lo de otro
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c2'));
select is((select count(*)::int from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), 0, 'Jorge no lee la fila de Marta');
with u as (update public.preferencia_reportes_coordinador set columnas = '["horas"]' where usuario_id = pg_temp.u('c1') returning 1)
select is((select count(*)::int from u), 0, 'ni la pisa por PATCH directo (0 filas)');
-- Un UPDATE sin where (PATCH sin filtro) no llega a la fila de Marta: lo frena la política de UPDATE, no la de SELECT. Jorge
-- reescribe lo suyo con el mismo valor y la sentencia anda; si la política dejara pasar filas ajenas, fallaría (42501) o pisaría.
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set columnas = '["monto"]'$q$), 'ok',
          'un UPDATE sin where de Jorge anda: solo toca su fila');
select pg_temp.como_servidor();
select is((select columnas from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), '["casas"]'::jsonb,
          'y la fila de Marta queda igual después del UPDATE sin where de Jorge');
select pg_temp.actuar_como(pg_temp.u('c2'));
select is(pg_temp.error_de(format($q$insert into public.preferencia_reportes_coordinador (usuario_id, columnas) values (%L, '["horas"]')$q$, pg_temp.u('c1'))),
          '42501', 'ni inserta una a nombre de Marta (RLS)');
select is(pg_temp.error_de(format($q$insert into public.preferencia_reportes_coordinador (usuario_id, columnas) values (%L, '["horas"]') on conflict (usuario_id) do update set columnas = excluded.columnas$q$, pg_temp.u('c1'))),
          '42501', 'ni con un upsert');
select is(pg_temp.error_de($q$delete from public.preferencia_reportes_coordinador$q$), '42501', 'nadie borra (sin privilegio de DELETE)');
select pg_temp.como_servidor();
select is((select columnas from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), '["casas"]'::jsonb, 'lo de Marta quedó como estaba');

-- Aunque el servidor tenga una fila a nombre de un ADMIN sin rol de coordinador, o de un coordinador que hoy está suspendido,
-- ellos no la leen: la RLS pide el rol vigente además de ser el dueño.
insert into public.preferencia_reportes_coordinador (usuario_id, columnas) values (pg_temp.u('a1'), '["horas"]'), (pg_temp.u('f1'), '["horas"]');

-- Un ADMIN que no es coordinador no la toca: ni leer ni escribir, ni por la RPC ni por la tabla.
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.error_de('select * from public.preferencias_de_reporte()'), '42501', 'ADMIN sin rol de coordinador: no lee por la RPC');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '[]')$q$), '42501', 'ni guarda');
select is((select count(*)::int from public.preferencia_reportes_coordinador), 0, 'ni ve ninguna fila en la tabla, ni la que el servidor tiene a su nombre');
select is(pg_temp.error_de(format($q$insert into public.preferencia_reportes_coordinador (usuario_id) values (%L)$q$, pg_temp.u('a1'))), '42501',
          'ni inserta una propia por la tabla');
select ok(pg_temp.mensaje_de($q$select * from public.preferencias_de_reporte()$q$) like '%cuenta de coordinador%',
          'el aviso dice qué hacer: entrar con la cuenta de coordinador');

-- Un ADMIN que además coordina usa lo suyo, como cualquier coordinador.
select pg_temp.actuar_como(pg_temp.u('a2'));
select is((select columnas from public.guardar_preferencias_reporte('["monto"]', '[]')), '["monto"]'::jsonb, 'ADMIN y COORDINADOR: guarda lo suyo');
select is((select count(*)::int from public.preferencia_reportes_coordinador), 1, 'y ve solo su fila (no la de Marta ni la de Jorge)');

-- Colportor.
select pg_temp.actuar_como(pg_temp.u('e1'));
select is(pg_temp.error_de('select * from public.preferencias_de_reporte()'), '42501', 'un colportor no lee');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '[]')$q$), '42501', 'ni guarda');
select is((select count(*)::int from public.preferencia_reportes_coordinador), 0, 'ni ve filas');

-- Cuenta suspendida (tiene el rol, pero tiene_rol() no se lo da mientras dure).
select pg_temp.actuar_como(pg_temp.u('f1'));
select is((select count(*)::int from public.preferencia_reportes_coordinador), 0, 'un coordinador suspendido no ve ni la fila que tiene a su nombre');
select is(pg_temp.error_de('select * from public.preferencias_de_reporte()'), '42501', 'un coordinador suspendido no lee');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '[]')$q$), '42501', 'ni guarda');

-- Sin sesión.
select pg_temp.sin_sesion();
select is(pg_temp.error_de('select * from public.preferencias_de_reporte()'), '42501', 'sin sesión: no lee');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '[]')$q$), '42501', 'ni guarda');
select ok(pg_temp.mensaje_de($q$select * from public.preferencias_de_reporte()$q$) like '%iniciar sesión%', 'el aviso dice que hay que iniciar sesión');

-- ---------------------------------------------------------------------------
-- 6. Un error de validación no toca lo guardado; el PATCH directo también valida
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('["marte"]', '[]')$q$), 'PR001', 'columnas inválidas: PR001');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '[{"cifra":"horas","tipo":"torta","periodo":"ultimas_8"}]')$q$), 'PR002', 'gráfico inválido: PR002');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', (select jsonb_agg('{"cifra":"horas","tipo":"barras","periodo":"ultimas_8"}'::jsonb) from generate_series(1, 21)))$q$),
          'PR003', 'más gráficos que el tope: PR003');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte(null, '[]')$q$), 'PR001', 'columnas null: PR001');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '"horas"')$q$), 'PR002', 'graficos que es un texto: PR002');
select ok(pg_temp.mensaje_de($q$select * from public.guardar_preferencias_reporte('["marte"]', '[]')$q$) like '%Restablecer%',
          'el aviso dice qué hacer: volver a elegir o «Restablecer»');
select ok(pg_temp.mensaje_de($q$select * from public.guardar_preferencias_reporte('[]', (select jsonb_agg('{"cifra":"horas","tipo":"barras","periodo":"ultimas_8"}'::jsonb) from generate_series(1, 21)))$q$) like '%Quitá alguno%',
          'el aviso del tope dice qué hacer: quitar alguno');
select is((select columnas from public.preferencias_de_reporte()), '["casas"]'::jsonb, 'nada de eso cambió lo guardado');

-- Un PATCH directo con forma inválida tampoco pasa (la tabla valida igual que las RPC).
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set columnas = '["marte"]'$q$), '23514', 'PATCH directo con una columna que no existe: 23514');
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set graficos = '[{"cifra":"horas"}]'$q$), '23514', 'PATCH directo con un gráfico a medias: 23514');
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set columnas = '["monto","horas"]'$q$), 'ok', 'PATCH directo válido: anda (RLS de dueño)');
select is((select columnas from public.preferencias_de_reporte()), '["monto","horas"]'::jsonb, 'y la RPC lo lee');
select is(pg_temp.error_de(format($q$update public.preferencia_reportes_coordinador set usuario_id = %L$q$, pg_temp.u('c2'))), '42501',
          'Marta no pasa su fila a nombre de Jorge (WITH CHECK de la política de UPDATE: 42501)');
select is((select created_by from public.preferencia_reportes_coordinador), pg_temp.u('c1'), 'created_by sale de la sesión por el default (un INSERT directo con otro created_by pasa, como en todo el esquema; solo el dueño ve la fila)');

select * from finish();
rollback;
