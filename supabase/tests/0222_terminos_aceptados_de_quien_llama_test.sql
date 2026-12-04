-- pgTAP · migración 0222 (backend-supabase#352, pedido de front-coordinadores-web#146): terminos_aceptados() devuelve las
-- versiones de los Términos que aceptó quien llama.
--   1. Vacía mientras no aceptó nada (colportora, coordinador y administrador).
--   2. Devuelve solo lo propio: lo que acepta otra persona no aparece, y no hay forma de pedir lo de otra.
--   3. Refleja aceptar_terminos() al instante (misma transacción), sin repetir una versión ya aceptada.
--   4. Con la v2 publicada: {v1,v2} ordenadas por número (también con v10 > v2), aceptar una anterior no cambia el orden.
--   5. Una fila dada de baja no cuenta.
--   6. Sin sesión: 42501. Con la sesión de una persona que no existe en el perfil: vacía, sin error.
--   7. Privilegios: anon no la ejecuta, authenticated sí; es SECURITY DEFINER y STABLE; sin parámetros.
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
  select ('01920000-0000-7000-8000-0000000222' || p)::uuid;
$$;

create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || '|' || sqlerrm;
end $$;

-- «v1,v2» de lo que ve la persona p con terminos_aceptados() (‘-’ si vacía).
create or replace function pg_temp.veo(p text) returns text language plpgsql as $$
declare v text[];
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  v := public.terminos_aceptados();
  perform pg_temp.como_servidor();
  return coalesce(nullif(array_to_string(v, ','), ''), '-');
end $$;

create or replace function pg_temp.acepto(p text, p_version text default null) returns text language plpgsql as $$
declare r record;
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  select * into r from public.aceptar_terminos(p_version);
  perform pg_temp.como_servidor();
  return r.version || '|' || r.ya_estaba;
end $$;

-- Fixtures: a1 colportora, a2 coordinadora (Marta), a3 administrador, a4 coordinador (para ver que no se mezclan).
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'terminos222-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','a2','a3','a4']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COLPORTOR'), ('a2','COORDINADOR'), ('a3','ADMIN'), ('a4','COORDINADOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;

-- ---------------------------------------------------------------------------
-- 1. Vacía mientras no aceptó nada
-- ---------------------------------------------------------------------------
select is(pg_temp.veo('a1'), '-', 'la colportora que no aceptó nada ve la lista vacía');
select is(pg_temp.veo('a2'), '-', 'Marta (coordinadora) tampoco');
select is(pg_temp.veo('a3'), '-', 'ni el administrador');
select pg_temp.actuar_como(pg_temp.u('a2'));
select is(public.terminos_aceptados(), '{}'::text[], 'vacía es {}, no null');
select pg_temp.como_servidor();

-- ---------------------------------------------------------------------------
-- 2 y 3. Solo lo propio, y al instante
-- ---------------------------------------------------------------------------
select is(pg_temp.acepto('a2'), 'v1|false', 'Marta acepta la vigente (v1)');
select is(pg_temp.veo('a2'), 'v1', 'Marta ve v1 al instante');
select is(pg_temp.veo('a1'), '-', 'la colportora sigue sin ver nada: lo de Marta no es suyo');
select is(pg_temp.veo('a4'), '-', 'ni el otro coordinador');
select is(pg_temp.acepto('a1', 'v1'), 'v1|false', 'la colportora acepta v1');
select is(pg_temp.acepto('a3'), 'v1|false', 'el administrador acepta v1');
select is(pg_temp.veo('a1'), 'v1', 'la colportora ve la suya');
select is(pg_temp.veo('a3'), 'v1', 'el administrador ve la suya');
select is(pg_temp.acepto('a2'), 'v1|true', 'Marta repite: ya_estaba');
select is(pg_temp.veo('a2'), 'v1', 'repetir no duplica la versión');
select is(pg_temp.veo('a4'), '-', 'el otro coordinador sigue sin nada');
select is(pg_temp.error_de('select public.terminos_aceptados(''x'')') like '42883|%', true,
          'no hay forma de pedir lo de otra persona: la función no recibe parámetros');

-- ---------------------------------------------------------------------------
-- 4. Sale la v2 (y la v10, para el orden por número)
-- ---------------------------------------------------------------------------
create or replace function public.terminos_versiones_publicadas() returns text[] language sql immutable set search_path = ''
as $$ select array['v1', 'v2', 'v10']::text[] $$;
update public.parametro_global set valor = 2 where clave = 'terminos_version_vigente';
select is(public.terminos_version_vigente(), 'v2', 'se publicó la v2 y es la vigente');
select is(pg_temp.veo('a2'), 'v1', 'Marta todavía solo aceptó la v1: el panel le muestra «Hay una versión nueva»');
select is(pg_temp.veo('a4'), '-', 'el otro coordinador nunca aceptó: «Antes de entrar, aceptá los Términos»');
select is(pg_temp.acepto('a2'), 'v2|false', 'Marta acepta la vigente (null = v2)');
select is(pg_temp.veo('a2'), 'v1,v2', 'ahora ve las dos, de la más vieja a la más nueva');
select is(pg_temp.veo('a1'), 'v1', 'la colportora no cambió');
-- El orden es por número, no alfabético (v10 va después de v2), también si aceptó una anterior después.
select is(pg_temp.acepto('a4', 'v10'), 'v10|false', 'el otro coordinador acepta la v10 por nombre');
select is(pg_temp.acepto('a4', 'v1'), 'v1|false', 'y después la v1');
select is(pg_temp.acepto('a4', 'v2'), 'v2|false', 'y la v2');
select is(pg_temp.veo('a4'), 'v1,v2,v10', 'ordenadas por número: v1, v2, v10');
select pg_temp.actuar_como(pg_temp.u('a4'));
select is(public.terminos_aceptados(), array['v1','v2','v10']::text[], 'devuelve text[] con el formato vN');
select pg_temp.como_servidor();

-- ---------------------------------------------------------------------------
-- 5. Una fila dada de baja no cuenta
-- ---------------------------------------------------------------------------
update public.consentimiento_terminos set deleted_at = now() where usuario_id = pg_temp.u('a3') and version = 'v1';
select is(pg_temp.veo('a3'), '-', 'la aceptación dada de baja no cuenta');
update public.consentimiento_terminos set deleted_at = null where usuario_id = pg_temp.u('a3') and version = 'v1';
select is(pg_temp.veo('a3'), 'v1', 'y vuelve a contar si se restituye');

-- ---------------------------------------------------------------------------
-- 6. Sin sesión
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
select set_config('role', 'authenticated', true);
select is(left(pg_temp.error_de($$ select public.terminos_aceptados() $$), 5), '42501', 'sin sesión: 42501');
select ok(pg_temp.error_de($$ select public.terminos_aceptados() $$) like '42501|Entrá con tu cuenta%',
          'con un aviso que dice qué hacer');
select pg_temp.como_servidor();
-- Una sesión de alguien sin consentimientos ni perfil conocido: vacía, no error.
select pg_temp.actuar_como('01920000-0000-7000-8000-000000000999');
select is(public.terminos_aceptados(), '{}'::text[], 'una sesión sin ninguna aceptación recibe {}');
select pg_temp.como_servidor();

-- ---------------------------------------------------------------------------
-- 7. Los privilegios
-- ---------------------------------------------------------------------------
select is(has_function_privilege('anon', 'public.terminos_aceptados()', 'execute'), false, 'anon no la ejecuta');
select is(has_function_privilege('authenticated', 'public.terminos_aceptados()', 'execute'), true, 'authenticated sí');
select is(has_function_privilege('public', 'public.terminos_aceptados()', 'execute'), false, 'public no');
select is((select prosecdef from pg_proc where oid = 'public.terminos_aceptados()'::regprocedure), true, 'es SECURITY DEFINER');
select is((select provolatile from pg_proc where oid = 'public.terminos_aceptados()'::regprocedure), 's', 'es STABLE');
select is((select pronargs from pg_proc where oid = 'public.terminos_aceptados()'::regprocedure), 0::smallint, 'no recibe parámetros');
select is((select proconfig from pg_proc where oid = 'public.terminos_aceptados()'::regprocedure), array['search_path=""']::text[],
          'con el search_path vacío');

select * from finish();
rollback;
