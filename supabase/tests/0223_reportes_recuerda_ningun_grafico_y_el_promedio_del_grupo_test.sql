-- pgTAP · Reportes recuerda «ningún gráfico» y «Mostrar promedio del grupo», por coordinador
-- (migración 0223, backend-supabase#356, seguimiento de #325; HU-REP-002, vista 32 · K)
--
-- Marta (c1) saca todos los gráficos y enciende «Mostrar promedio del grupo»; al volver, desde otra computadora, lo encuentra
-- igual. Jorge (c2), que nunca eligió nada, ve los gráficos de todos y el promedio apagado. Casos:
--   1. forma: `graficos` admite null y nace null; el interruptor es booleano, obligatorio y nace apagado;
--   2. sin elegir (null) contra ninguno ([]): se guardan, se leen y se distinguen; el null de JSON es el mismo null;
--   3. el interruptor se guarda aparte de lo demás y lo de Marta no es de Jorge; quien llama con los dos argumentos de antes anda;
--   4. «Restablecer» = ('[]', null, false): la fila queda vacía sin borrarse; una fila dada de baja vuelve con lo nuevo;
--   5. errores: el interruptor null es PR004 y no cambia lo guardado; lo demás sigue como en 0212; RLS y rol igual que antes;
--   6. un PATCH directo con gráficos null o [] pasa; con un null de JSON o una forma inválida, 23514.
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
  select ('01920000-0000-7000-8000-0000000223' || p)::uuid;
$$;
-- SQLSTATE o 'ok' de lo que hace una sentencia.
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;
create or replace function pg_temp.mensaje_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return null;
exception when others then
  return sqlerrm;
end $$;
create or replace function pg_temp.g(p_cifra text, p_tipo text, p_periodo text) returns jsonb language sql as $$
  select jsonb_build_object('cifra', p_cifra, 'tipo', p_tipo, 'periodo', p_periodo);
$$;
create or replace function pg_temp.filas_de(p text) returns integer language sql as $$
  select count(*)::int from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u(p);
$$;
-- Lo guardado por el servidor, sin pasar por la RLS ni por las RPC.
create or replace function pg_temp.graficos_de(p text) returns jsonb language sql as $$
  select graficos from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u(p);
$$;

-- --- fixtures (como postgres) --------------------------------------------------
-- c1 Marta y c2 Jorge (COORDINADOR) · a1 ADMIN solo · e1 COLPORTOR · f1 coordinador suspendido.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'reportes223-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['c1', 'c2', 'a1', 'e1', 'f1']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.p), r.id
  from (values ('c1', 'COORDINADOR'), ('c2', 'COORDINADOR'), ('a1', 'ADMIN'), ('e1', 'COLPORTOR'), ('f1', 'COORDINADOR')) x(p, codigo)
  join public.rol r on r.codigo = x.codigo;
update public.usuario set suspendido_en = now() where id = pg_temp.u('f1');

-- ---------------------------------------------------------------------------
-- 1. Forma
-- ---------------------------------------------------------------------------
select col_is_null('public', 'preferencia_reportes_coordinador', 'graficos', 'graficos admite null (sin elegir)');
select col_hasnt_default('public', 'preferencia_reportes_coordinador', 'graficos', 'y nace null: sin elegir');
select col_not_null('public', 'preferencia_reportes_coordinador', 'mostrar_promedio_del_grupo', 'el interruptor es obligatorio');
select col_type_is('public', 'preferencia_reportes_coordinador', 'mostrar_promedio_del_grupo', 'boolean', 'y es booleano');
select col_default_is('public', 'preferencia_reportes_coordinador', 'mostrar_promedio_del_grupo', 'false', 'nace apagado');
select is((select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace and proname = 'guardar_preferencias_reporte'), 1,
          'una sola firma de guardar (la vieja de dos argumentos no queda al lado: la llamada por nombre sería ambigua)');
select is(has_function_privilege('anon', 'public.guardar_preferencias_reporte(jsonb, jsonb, boolean)', 'execute'), false, 'anon no guarda');
select is(has_function_privilege('authenticated', 'public.guardar_preferencias_reporte(jsonb, jsonb, boolean)', 'execute'), true, 'authenticated sí');
select is(has_function_privilege('anon', 'public.preferencias_de_reporte()', 'execute'), false, 'anon no lee');
select is(has_function_privilege('authenticated', 'public.preferencias_de_reporte()', 'execute'), true, 'authenticated sí lee');

-- La validación pura.
select is(public.error_de_preferencia_de_reporte('[]', null), null, 'graficos null (sin elegir) es válido');
select is(public.error_de_preferencia_de_reporte('[]', '[]'), null, 'graficos [] (ninguno) es válido');
select is(public.error_de_preferencia_de_reporte('[]', 'null'::jsonb), 'PR002', 'el null de JSON no se guarda: las RPC lo pasan a null de SQL antes');
select is(public.error_de_preferencia_de_reporte(null, null), 'PR001', 'columnas null sigue siendo PR001 aunque graficos sea null');
select is(public.error_de_preferencia_de_reporte('[]', '{"cifra":"horas"}'), 'PR002', 'graficos que no es una lista sigue siendo PR002');

-- ---------------------------------------------------------------------------
-- 2. Sin elegir, ninguno y los de Marta
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c1'));
select results_eq($$select columnas, graficos, actualizado_en, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, null::timestamptz, false)$$,
                  'Marta, que nunca guardó nada, lee [] y null (los gráficos de todos), sin fecha y con el promedio apagado');
select is((select count(*)::int from public.preferencias_de_reporte()), 1, 'una sola fila de respuesta aunque no haya nada guardado');

-- Marta saca todos los gráficos y enciende el promedio.
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.guardar_preferencias_reporte('["ventas","monto"]', '[]', true)$$,
                  $$values ('["ventas","monto"]'::jsonb, '[]'::jsonb, true)$$,
                  'guardar devuelve lo guardado: ningún gráfico ([], no null) y el promedio encendido');
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('["ventas","monto"]'::jsonb, '[]'::jsonb, true)$$,
                  'al volver a entrar (otra computadora) lee lo mismo: ningún gráfico y el promedio encendido');
select isnt((select graficos from public.preferencias_de_reporte()), null::jsonb, 'ningún gráfico NO es sin elegir: [] no es null');
select isnt((select actualizado_en from public.preferencias_de_reporte()), null, 'y la fecha del guardado');
select pg_temp.como_servidor();
select is(pg_temp.graficos_de('c1'), '[]'::jsonb, 'en la tabla queda [] (ninguno)');
select is(pg_temp.filas_de('c1'), 1, 'una fila para Marta');
select pg_temp.actuar_como(pg_temp.u('c1'));

-- Jorge, que nunca eligió nada, ve los gráficos de todos y el promedio apagado.
select pg_temp.actuar_como(pg_temp.u('c2'));
select results_eq($$select columnas, graficos, actualizado_en, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, null::timestamptz, false)$$,
                  'Jorge sigue viendo lo de todos: sin elegir y el promedio apagado');
select is((select count(*)::int from public.preferencia_reportes_coordinador), 0, 'la tabla directa no le muestra nada de Marta');
-- Jorge guarda lo suyo: gráficos sin elegir (null) y el promedio encendido; lo de Marta no se mueve.
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.guardar_preferencias_reporte('["horas"]', null, true)$$,
                  $$values ('["horas"]'::jsonb, null::jsonb, true)$$, 'Jorge guarda sin elegir (null) con el promedio encendido');
select pg_temp.actuar_como(pg_temp.u('c1'));
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('["ventas","monto"]'::jsonb, '[]'::jsonb, true)$$, 'Marta sigue viendo lo suyo: Jorge no la pisó');

-- Sin elegir y ninguno se distinguen al guardar de un lado a otro.
select is((select graficos from public.guardar_preferencias_reporte('["ventas","monto"]', jsonb_build_array(pg_temp.g('horas', 'cifra', 'toda_la_campania')), true)),
          jsonb_build_array(pg_temp.g('horas', 'cifra', 'toda_la_campania')), 'una lista con un gráfico');
select is((select graficos from public.guardar_preferencias_reporte('["ventas","monto"]', '[]', true)), '[]'::jsonb, 'de la lista a ninguno: []');
select is((select graficos from public.preferencias_de_reporte()), '[]'::jsonb, 'y lo lee como []');
select is((select graficos from public.guardar_preferencias_reporte('["ventas","monto"]', null, true)), null::jsonb, 'de ninguno a sin elegir: null');
select is((select graficos from public.preferencias_de_reporte()), null::jsonb, 'y lo lee como null');
select is((select graficos from public.guardar_preferencias_reporte('["ventas","monto"]', '[]', true)), '[]'::jsonb, 'y de sin elegir a ninguno: []');
select is((select graficos from public.guardar_preferencias_reporte('["ventas","monto"]', 'null'::jsonb, true)), null::jsonb,
          'el null de JSON (lo que manda un cliente HTTP) es sin elegir');
select pg_temp.como_servidor();
select is(pg_temp.graficos_de('c1') is null, true, 'y en la tabla es el null de SQL, no un null de JSON');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.filas_de('c1'), 1, 'siempre la misma fila (no se duplica)');

-- ---------------------------------------------------------------------------
-- 3. El interruptor va aparte
-- ---------------------------------------------------------------------------
select is((select mostrar_promedio_del_grupo from public.guardar_preferencias_reporte('["ventas","monto"]', '[]', false)), false, 'apagarlo se guarda');
select is((select mostrar_promedio_del_grupo from public.preferencias_de_reporte()), false, 'y se lee apagado');
select is((select graficos from public.preferencias_de_reporte()), '[]'::jsonb, 'sin tocar «ningún gráfico»');
select is((select mostrar_promedio_del_grupo from public.guardar_preferencias_reporte('["ventas","monto"]', '[]', true)), true, 'encenderlo se guarda');
select is((select columnas from public.preferencias_de_reporte()), '["ventas","monto"]'::jsonb, 'sin tocar las columnas');
-- Quien llama con los dos argumentos de antes (por posición o por nombre, como PostgREST) sigue andando; el interruptor queda apagado.
select is((select mostrar_promedio_del_grupo from public.guardar_preferencias_reporte('["casas"]', '[]')), false,
          'con los dos argumentos de antes anda y el promedio queda apagado');
select is((select mostrar_promedio_del_grupo from public.guardar_preferencias_reporte(p_columnas => '["casas"]', p_graficos => '[]')), false,
          'también por nombre');
select is((select mostrar_promedio_del_grupo from public.guardar_preferencias_reporte(p_columnas => '["casas"]', p_graficos => '[]', p_mostrar_promedio_del_grupo => true)), true,
          'y con el tercero por nombre');

-- ---------------------------------------------------------------------------
-- 4. «Restablecer» y la baja lógica
-- ---------------------------------------------------------------------------
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.guardar_preferencias_reporte('[]', null, false)$$,
                  $$values ('[]'::jsonb, null::jsonb, false)$$, '«Restablecer»: [], null y el promedio apagado');
select is(pg_temp.filas_de('c1'), 1, 'la fila no se borra: queda vacía');
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, false)$$, 'y vuelve a ver lo de todos');

-- Una fila dada de baja se lee como vacía y vuelve al guardar, con el promedio nuevo.
select pg_temp.como_servidor();
update public.preferencia_reportes_coordinador set columnas = '["horas"]', graficos = '[]', mostrar_promedio_del_grupo = true, deleted_at = now()
 where usuario_id = pg_temp.u('c1');
select pg_temp.actuar_como(pg_temp.u('c1'));
select results_eq($$select columnas, graficos, actualizado_en, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, null::timestamptz, false)$$, 'una fila dada de baja se lee como vacía (también el promedio)');
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.guardar_preferencias_reporte('["casas"]', '[]', true)$$,
                  $$values ('["casas"]'::jsonb, '[]'::jsonb, true)$$, 'al guardar, vuelve con lo nuevo');
select is((select deleted_at from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), null, 'con la baja levantada');
select is(pg_temp.filas_de('c1'), 1, 'sigue siendo la misma fila');

-- ---------------------------------------------------------------------------
-- 5. Errores y permisos
-- ---------------------------------------------------------------------------
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('["casas"]', '[]', null)$q$), 'PR004', 'el interruptor null: PR004');
select ok(pg_temp.mensaje_de($q$select * from public.guardar_preferencias_reporte('["casas"]', '[]', null)$q$) like '%Mostrar promedio del grupo%'
          and pg_temp.mensaje_de($q$select * from public.guardar_preferencias_reporte('["casas"]', '[]', null)$q$) like '%Elegí%',
          'el aviso dice cuál es y qué hacer');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('["marte"]', null, true)$q$), 'PR001', 'columnas inválidas: PR001');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '[{"cifra":"horas","tipo":"torta","periodo":"ultimas_8"}]', true)$q$), 'PR002', 'gráfico inválido: PR002');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', '"horas"', true)$q$), 'PR002', 'graficos que es un texto: PR002');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', (select jsonb_agg('{"cifra":"horas","tipo":"barras","periodo":"ultimas_8"}'::jsonb) from generate_series(1, 21)), true)$q$),
          'PR003', 'más gráficos que el tope: PR003');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte(null, null, true)$q$), 'PR001', 'columnas null: PR001');
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('["casas"]'::jsonb, '[]'::jsonb, true)$$, 'ningún error cambió lo guardado');

select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.error_de('select * from public.preferencias_de_reporte()'), '42501', 'ADMIN sin rol de coordinador: no lee');
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', null, true)$q$), '42501', 'ni guarda');
select pg_temp.actuar_como(pg_temp.u('e1'));
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', null, true)$q$), '42501', 'un colportor no guarda');
select pg_temp.actuar_como(pg_temp.u('f1'));
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', null, true)$q$), '42501', 'un coordinador suspendido no guarda');
select pg_temp.sin_sesion();
select is(pg_temp.error_de($q$select * from public.guardar_preferencias_reporte('[]', null, true)$q$), '42501', 'sin sesión no guarda');
select pg_temp.como_servidor();
select is((select mostrar_promedio_del_grupo from public.preferencia_reportes_coordinador where usuario_id = pg_temp.u('c1')), true, 'lo de Marta quedó como estaba');

-- ---------------------------------------------------------------------------
-- 6. PATCH directo: la tabla valida igual que las RPC
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set graficos = null$q$), 'ok', 'PATCH directo con graficos null: anda (sin elegir)');
select is((select graficos from public.preferencias_de_reporte()), null::jsonb, 'y la RPC lo lee como sin elegir');
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set graficos = '[]'$q$), 'ok', 'PATCH directo con graficos []: anda (ninguno)');
select is((select graficos from public.preferencias_de_reporte()), '[]'::jsonb, 'y la RPC lo lee como ninguno');
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set graficos = 'null'::jsonb$q$), '23514', 'PATCH directo con un null de JSON: 23514');
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set graficos = '[{"cifra":"horas"}]'$q$), '23514', 'PATCH directo con un gráfico a medias: 23514');
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set mostrar_promedio_del_grupo = null$q$), '23502', 'PATCH directo con el interruptor null: 23502');
select is(pg_temp.error_de($q$update public.preferencia_reportes_coordinador set mostrar_promedio_del_grupo = false$q$), 'ok', 'PATCH directo con el interruptor apagado: anda');
select is((select mostrar_promedio_del_grupo from public.preferencias_de_reporte()), false, 'y la RPC lo lee');

select * from finish();
rollback;
