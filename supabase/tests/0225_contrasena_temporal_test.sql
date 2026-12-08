-- pgTAP · migración 0225 (backend-supabase#359): usuario.debe_cambiar_contrasena, la marca de «contraseña temporal».
--   1. La forma: booleano no nulo, nace en false, ninguna fila existente cambia.
--   2. Quién la escribe: un cliente con JWT que no es ADMIN no la cambia con un UPDATE directo (42501, en los dos sentidos); el
--      servidor y el ADMIN sí. Un UPDATE de otra columna de la propia fila (la app que reenvía su fila entera) no falla.
--   3. Se apaga sola cuando cambia la contraseña de auth.users: solo en la cuenta que la cambió, solo si cambió de verdad.
--   4. La lee el móvil tras el login: la persona lee la suya y no la de otra; el coordinador la ve como el resto de la fila.
-- Va en una transacción.
begin;
select * from no_plan();

-- --- helpers -------------------------------------------------------------------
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
create or replace function pg_temp.u(p text) returns uuid language sql as $$
  select ('01920000-0000-7000-8000-0000000225' || p)::uuid;
$$;
-- SQLSTATE o 'ok' de lo que hace una sentencia (en subtransacción: no deja nada si falla).
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;
-- Lo que guarda el servidor en la marca de un usuario.
create or replace function pg_temp.marca_de(p text) returns boolean language sql as $$
  select debe_cambiar_contrasena from public.usuario where id = pg_temp.u(p);
$$;

-- Lo que había antes de crear nada: ninguna fila existente debe el cambio.
create temp table filas_previas_225 as
select count(*)::int as total, count(*) filter (where debe_cambiar_contrasena)::int as con_marca from public.usuario;

-- --- fixtures (como postgres) --------------------------------------------------
-- a1 y a2 colportoras, c1 coordinadora (con su rol), ad ADMIN.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'cp225-' || s || '@example.com', 'hash-temporal', now(), now(), now()
  from unnest(array['a1','a2','a3','c1','ad']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u('c1'), r.id from public.rol r where r.codigo = 'COORDINADOR'
union all
select pg_temp.u('ad'), r.id from public.rol r where r.codigo = 'ADMIN';

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select col_type_is('public', 'usuario', 'debe_cambiar_contrasena', 'boolean', 'usuario.debe_cambiar_contrasena es booleano');
select col_not_null('public', 'usuario', 'debe_cambiar_contrasena', 'y no admite null');
select col_default_is('public', 'usuario', 'debe_cambiar_contrasena', 'false', 'y nace en false');
select is((select con_marca from filas_previas_225), 0, 'ninguna fila que ya existía pasa a deber el cambio: la migración solo suma');
select is((select count(*)::int from public.usuario where debe_cambiar_contrasena), 0,
          'las cuentas nuevas (fixtures) también nacen en false');
select ok(not exists (select 1 from sync.entidad where tabla = 'public.usuario'::regclass),
          'usuario no es entidad del motor de sync: la marca no sube ni baja por ahí');
select ok(not has_function_privilege('authenticated', 'public.tg_usuario_contrasena_temporal_servidor()', 'execute')
          and not has_function_privilege('anon', 'public.tg_usuario_contrasena_temporal_servidor()', 'execute')
          and not has_function_privilege('authenticated', 'public.tg_auth_contrasena_cambiada()', 'execute')
          and not has_function_privilege('anon', 'public.tg_auth_contrasena_cambiada()', 'execute'),
          'las funciones de los triggers no las ejecuta nadie desde afuera');

-- ---------------------------------------------------------------------------
-- 2. Quién la escribe
-- ---------------------------------------------------------------------------
-- El servidor crea las cuentas y las marca.
update public.usuario set debe_cambiar_contrasena = true where id in (pg_temp.u('a1'), pg_temp.u('a2'));
select is(pg_temp.marca_de('a1'), true, 'el servidor marca la cuenta con contraseña temporal');
select is(pg_temp.marca_de('a3'), false, 'y la cuenta que no se marcó sigue en false');

-- La colportora no se apaga la marca: ni con un UPDATE directo ni mandando la fila entera con el valor cambiado.
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.error_de($$update public.usuario set debe_cambiar_contrasena = false where id = pg_temp.u('a1')$$),
          '42501', 'la colportora no apaga su propia marca con un UPDATE');
select is(pg_temp.error_de($$update public.usuario set nombre = 'Ana', debe_cambiar_contrasena = false where id = pg_temp.u('a1')$$),
          '42501', 'ni junto con otra columna de su fila');
select pg_temp.actuar_como_servidor();
select is(pg_temp.marca_de('a1'), true, 'y la marca sigue prendida');
select is((select nombre from public.usuario where id = pg_temp.u('a1')), '', 'ni el resto del UPDATE rechazado se guardó');

-- Tampoco la enciende en una cuenta sin marca.
select pg_temp.actuar_como(pg_temp.u('a3'));
select is(pg_temp.error_de($$update public.usuario set debe_cambiar_contrasena = true where id = pg_temp.u('a3')$$),
          '42501', 'la colportora no se enciende la marca a mano');
select pg_temp.actuar_como_servidor();
select is(pg_temp.marca_de('a3'), false, 'y sigue en false');

-- Una app que reenvía su fila entera con la marca como estaba no falla ni la mueve.
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(pg_temp.error_de($$update public.usuario set nombre = 'Ana', debe_cambiar_contrasena = true where id = pg_temp.u('a1')$$),
          'ok', 'reenviar la fila con la misma marca no falla');
select lives_ok($$update public.usuario set apellido = 'Pérez' where id = pg_temp.u('a1')$$,
                'cambiar otra columna de la propia fila sigue andando');
select pg_temp.actuar_como_servidor();
select is(pg_temp.marca_de('a1'), true, 'y la marca no se movió');
select is((select nombre from public.usuario where id = pg_temp.u('a1')), 'Ana', 'el resto de lo que mandó sí se guardó');

-- La fila de otra persona no se ve ni se toca (política de usuario): 0 filas, sin cambio.
select pg_temp.actuar_como(pg_temp.u('a1'));
update public.usuario set debe_cambiar_contrasena = false where id = pg_temp.u('a2');
select pg_temp.actuar_como_servidor();
select is(pg_temp.marca_de('a2'), true, 'una colportora no apaga la marca de otra');

-- La coordinadora no es ADMIN: tampoco.
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(pg_temp.error_de($$update public.usuario set debe_cambiar_contrasena = true where id = pg_temp.u('c1')$$),
          '42501', 'la coordinadora no se marca a sí misma');
select pg_temp.actuar_como_servidor();

-- El ADMIN sí la escribe (como la carrera, 0117).
select pg_temp.actuar_como(pg_temp.u('ad'));
select is(pg_temp.error_de($$update public.usuario set debe_cambiar_contrasena = true where id = pg_temp.u('a3')$$),
          'ok', 'el ADMIN marca una cuenta');
select pg_temp.actuar_como_servidor();
select is(pg_temp.marca_de('a3'), true, 'y queda marcada');
select pg_temp.actuar_como(pg_temp.u('ad'));
update public.usuario set debe_cambiar_contrasena = false where id = pg_temp.u('a3');
select pg_temp.actuar_como_servidor();
select is(pg_temp.marca_de('a3'), false, 'el ADMIN también la apaga');

-- ---------------------------------------------------------------------------
-- 3. Se apaga sola cuando cambia la contraseña
-- ---------------------------------------------------------------------------
-- Estado: a1 y a2 marcadas.
-- Algo de auth.users que no es la contraseña no apaga nada (cada acceso toca last_sign_in_at).
update auth.users set last_sign_in_at = now(), updated_at = now() where id = pg_temp.u('a1');
select is(pg_temp.marca_de('a1'), true, 'entrar (last_sign_in_at) no apaga la marca: eso lo hace solo cambiar la contraseña');
-- Regrabar la misma contraseña tampoco (no cambió).
update auth.users set encrypted_password = 'hash-temporal' where id = pg_temp.u('a1');
select is(pg_temp.marca_de('a1'), true, 'regrabar el mismo hash no apaga la marca');

-- La colportora cambia su contraseña: la cuenta de a1 se apaga y la de a2 no se toca.
update auth.users set encrypted_password = 'hash-propio-de-ana' where id = pg_temp.u('a1');
select is(pg_temp.marca_de('a1'), false, 'al cambiar su contraseña, la marca de esa cuenta se apaga sola');
select is(pg_temp.marca_de('a2'), true, 'y la de otra cuenta no se mueve');

-- Quien nunca tuvo marca queda como estaba (y el trigger no escribe en vano).
create temp table antes_a3_225 as select updated_at, sync_version from public.usuario where id = pg_temp.u('a3');
update auth.users set encrypted_password = 'hash-propio-de-a3' where id = pg_temp.u('a3');
select is(pg_temp.marca_de('a3'), false, 'cambiar la contraseña sin marca la deja en false');
select ok((select (u.updated_at, u.sync_version) = (a.updated_at, a.sync_version)
             from public.usuario u, antes_a3_225 a where u.id = pg_temp.u('a3')),
          'y no toca la fila de usuario');

-- Camino real: la persona cambia su contraseña con su sesión (en Supabase, GoTrue actualiza auth.users como supabase_auth_admin;
-- acá se prueba con el dueño). Marcar de nuevo y volver a cambiar apaga otra vez.
update public.usuario set debe_cambiar_contrasena = true where id = pg_temp.u('a1');
update auth.users set encrypted_password = 'hash-otra-vez' where id = pg_temp.u('a1');
select is(pg_temp.marca_de('a1'), false, 'marcar de nuevo y cambiar la contraseña la apaga otra vez');

-- Nadie puede usar el trigger para ENCENDER: no hay camino de auth.users a true.
select is((select count(*)::int from public.usuario where debe_cambiar_contrasena and id not in (pg_temp.u('a2'))), 0,
          'el único marcado que queda es el que no cambió su contraseña');

-- ---------------------------------------------------------------------------
-- 4. La lee el móvil tras el login
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('a2'));
select is((select debe_cambiar_contrasena from public.usuario where id = pg_temp.u('a2')), true,
          'la colportora lee su marca tras el login');
select is((select count(*)::int from public.usuario where id = pg_temp.u('a1')), 0,
          'y no ve la fila (ni la marca) de otra colportora');
select pg_temp.actuar_como_servidor();

select * from finish();
rollback;
