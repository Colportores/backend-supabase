-- pgTAP · migración 0228 (backend-supabase#370): public.debe_cambiar_contrasena(), la lectura de la marca de «contraseña temporal» (0225)
-- para el panel (ADR-013: por RPC, nunca con `.from()`).
--   1. La forma: boolean, sin parámetros, INVOKER, STABLE; solo la ejecuta `authenticated` (ni anon ni PUBLIC).
--   2. Con la marca puesta devuelve true; sin marca, false.
--   3. Después de cambiar la contraseña (la apaga el trigger de la 0225) devuelve false.
--   4. Una cuenta no lee la marca de otra (tampoco el ADMIN, que sí ve todas las filas de usuario).
--   5. Sin sesión falla (42501), no devuelve false; sin fila de usuario devuelve false.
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
create or replace function pg_temp.actuar_como_anonimo() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claim.role', 'anon', true);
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
  select ('01920000-0000-7000-8000-0000000228' || p)::uuid;
$$;
-- SQLSTATE o 'ok' de lo que hace una sentencia (en subtransacción: no deja nada si falla).
create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate;
end $$;

-- --- fixtures (como postgres) --------------------------------------------------
-- c1 y c2 coordinadoras (c1 con contraseña temporal), a1 colportora marcada, a2 colportora sin marca, ad ADMIN, f1 sin fila de usuario.
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000',
       'authenticated', 'authenticated', 'cp228-' || s || '@example.com', 'hash-temporal', now(), now(), now()
  from unnest(array['c1','c2','a1','a2','ad','f1']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u('c1'), r.id from public.rol r where r.codigo = 'COORDINADOR'
union all
select pg_temp.u('c2'), r.id from public.rol r where r.codigo = 'COORDINADOR'
union all
select pg_temp.u('ad'), r.id from public.rol r where r.codigo = 'ADMIN';
-- La fila de usuario la crea el trigger de auth.users: «f1» es la cuenta sin fila.
delete from public.usuario where id = pg_temp.u('f1');
update public.usuario set debe_cambiar_contrasena = true where id in (pg_temp.u('c1'), pg_temp.u('a1'));

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select has_function('public', 'debe_cambiar_contrasena', array[]::text[], 'existe public.debe_cambiar_contrasena() sin parámetros');
select function_returns('public', 'debe_cambiar_contrasena', array[]::text[], 'boolean', 'devuelve boolean');
select is((select p.prosecdef from pg_proc p where p.oid = 'public.debe_cambiar_contrasena()'::regprocedure), false,
          'es INVOKER: manda la RLS de usuario, no se escala ningún permiso');
select is((select p.provolatile from pg_proc p where p.oid = 'public.debe_cambiar_contrasena()'::regprocedure), 's',
          'es STABLE: no escribe nada');
select ok(has_function_privilege('authenticated', 'public.debe_cambiar_contrasena()', 'execute'),
          'la ejecuta authenticated');
select ok(not has_function_privilege('anon', 'public.debe_cambiar_contrasena()', 'execute'),
          'anon no la ejecuta');
select ok(not has_function_privilege('public', 'public.debe_cambiar_contrasena()', 'execute'),
          'PUBLIC no la ejecuta');
select ok((select not exists (
             select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
              where p.oid = 'public.debe_cambiar_contrasena()'::regprocedure
                and a.grantee not in (p.proowner, 'authenticated'::regrole)
                and a.privilege_type = 'EXECUTE')),
          'ni service_role ni nadie más tiene EXECUTE: solo el dueño y authenticated');
select ok(not exists (select 1 from sync.entidad where tabla = 'public.usuario'::regclass),
          'usuario sigue sin ser entidad del motor de sync: la RPC no cambia lo que baja al teléfono');

-- ---------------------------------------------------------------------------
-- 2. Con la marca puesta, true; sin marca, false
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(public.debe_cambiar_contrasena(), true, 'la coordinadora con contraseña temporal debe cambiarla');
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(public.debe_cambiar_contrasena(), true, 'y la colportora marcada también (la RPC no mira el rol)');
select pg_temp.actuar_como(pg_temp.u('c2'));
select is(public.debe_cambiar_contrasena(), false, 'la coordinadora sin marca no debe cambiarla');
select pg_temp.actuar_como(pg_temp.u('a2'));
select is(public.debe_cambiar_contrasena(), false, 'la colportora sin marca tampoco');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 3. Después de cambiar la contraseña, false (la apaga el trigger de la 0225)
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(public.debe_cambiar_contrasena(), true, 'antes de cambiarla sigue en true');
select pg_temp.actuar_como_servidor();
-- En Supabase la cambia GoTrue sobre auth.users; acá, el dueño.
update auth.users set encrypted_password = 'hash-propio-de-marta' where id = pg_temp.u('c1');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(public.debe_cambiar_contrasena(), false, 'después de cambiar la contraseña, ya no la debe');
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(public.debe_cambiar_contrasena(), true, 'y la de otra cuenta que no la cambió sigue en true');
select pg_temp.actuar_como_servidor();

-- Si el servidor la vuelve a marcar (nueva contraseña temporal), la RPC lo ve en el próximo pedido.
update public.usuario set debe_cambiar_contrasena = true where id = pg_temp.u('c1');
select pg_temp.actuar_como(pg_temp.u('c1'));
select is(public.debe_cambiar_contrasena(), true, 'si la marcan de nuevo, vuelve a dar true en el pedido siguiente');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 4. Una cuenta no lee la marca de otra
-- ---------------------------------------------------------------------------
-- La RPC no recibe a quién mirar: no hay forma de pedir la marca de otra cuenta.
select is((select pronargs::int from pg_proc where oid = 'public.debe_cambiar_contrasena()'::regprocedure), 0,
          'no recibe parámetros: no se le puede pedir la marca de otra cuenta');
-- c2 (sin marca) mira mientras c1 y a1 están marcadas: ve false, la suya.
select pg_temp.actuar_como(pg_temp.u('c2'));
select is(public.debe_cambiar_contrasena(), false, 'la coordinadora sin marca ve la suya (false) aunque otras estén en true');
select is((select count(*)::int from public.usuario where id in (pg_temp.u('c1'), pg_temp.u('a1'))), 0,
          'y la fila de usuario de las otras cuentas no se le muestra por ninguna vía');
-- El ADMIN ve todas las filas de usuario, pero la RPC lee solo la suya.
select pg_temp.actuar_como(pg_temp.u('ad'));
select is(public.debe_cambiar_contrasena(), false, 'el ADMIN lee solo su marca (false), no la de las cuentas marcadas');
select pg_temp.actuar_como_servidor();
update public.usuario set debe_cambiar_contrasena = true where id = pg_temp.u('ad');
select pg_temp.actuar_como(pg_temp.u('ad'));
select is(public.debe_cambiar_contrasena(), true, 'y si ella misma está marcada, lee true');
select pg_temp.actuar_como_servidor();

-- ---------------------------------------------------------------------------
-- 5. Sin sesión falla; sin fila de usuario, false
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como_anonimo();
select is(pg_temp.error_de($$select public.debe_cambiar_contrasena()$$), '42501',
          'sin sesión la llamada falla con 42501: no devuelve false');
select pg_temp.actuar_como_servidor();
select is(pg_temp.error_de($$select public.debe_cambiar_contrasena()$$), '42501',
          'tampoco devuelve false llamada sin ningún usuario en el JWT');

select pg_temp.actuar_como(pg_temp.u('f1'));
select is(public.debe_cambiar_contrasena(), false, 'con sesión pero sin fila de usuario devuelve false (no frena a nadie)');
select pg_temp.actuar_como_servidor();

-- Se puede llamar por RPC como authenticated (permiso de ejecutar) y no como anon.
select pg_temp.actuar_como(pg_temp.u('c2'));
select lives_ok($$select public.debe_cambiar_contrasena()$$, 'authenticated la ejecuta sin error');
select pg_temp.actuar_como_servidor();
select set_config('role', 'anon', true);
select throws_ok($$select public.debe_cambiar_contrasena()$$, '42501', null, 'anon no puede ejecutarla (permiso denegado)');
select pg_temp.actuar_como_servidor();

select * from finish();
rollback;
