-- pgTAP · migración 0211 (backend-supabase#326, seguimiento de docs-organizacion#222; decisión de Cristian del 30/11): toda
-- cuenta acepta los Términos, también la suspendida y la que espera asignación; la dada de baja sigue rechazada.
--   1. La premisa: la cuenta de Lucía es SUSPENDIDA y la de Mateo PENDIENTE_ASIGNACION (estado_cuenta()).
--   2. La suspendida (colportora y coordinador) acepta: v1|false, fila con la hora del servidor y quién, evento de auditoría;
--      repetir es ya_estaba y no deja nada de más.
--   3. Aceptar solo guarda el consentimiento: la cuenta sigue suspendida (`suspendido_en` igual, sin dar de baja, mismos
--      roles) y la pendiente sigue pendiente; el push de la suspendida sigue siendo CS004 entero (0143).
--   4. La dada de baja (también si además estaba suspendida) y la llamada sin sesión: 42501 sin dejar nada. Una versión no
--      publicada de la suspendida: TC001 sin dejar nada.
--   5. Sale la v2: la suspendida acepta la vigente (null) y queda el historial v1 + v2.
--   6. Los privilegios no cambian: anon no la ejecuta, authenticated sí.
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
  select ('01920000-0000-7000-8000-0000000211' || p)::uuid;
$$;

create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || '|' || sqlerrm;
end $$;

-- «version|ya_estaba» de lo que devuelve aceptar_terminos(), como la persona p.
create or replace function pg_temp.acepto(p text, p_version text default null) returns text language plpgsql as $$
declare r record;
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  select * into r from public.aceptar_terminos(p_version);
  perform pg_temp.como_servidor();
  return r.version || '|' || r.ya_estaba;
end $$;

-- «versión,…» de lo que aceptó la persona.
create or replace function pg_temp.versiones(p text) returns text language sql as $$
  select coalesce(string_agg(version, ',' order by version), '-') from public.consentimiento_terminos where usuario_id = pg_temp.u(p);
$$;

create or replace function pg_temp.eventos(p text) returns int language sql as $$
  select count(*)::int from auditoria.audit_log a
   where a.event_type = 'terminos_aceptados' and a.actor_user_id = pg_temp.u(p);
$$;

-- El estado de la cuenta como la ve la propia persona.
create or replace function pg_temp.estado_de(p text) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  v := public.estado_cuenta();
  perform pg_temp.como_servidor();
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- Fixtures: a1 Lucía (colportora suspendida), a2 coordinador suspendido, b1 Mateo (colportor sin campaña: pendiente de
-- asignación), d1 colportora dada de baja, d2 colportora suspendida y además dada de baja.
-- ---------------------------------------------------------------------------
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'terminos211-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','a2','b1','d1','d2']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COLPORTOR'), ('a2','COORDINADOR'), ('b1','COLPORTOR'), ('d1','COLPORTOR'), ('d2','COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
update public.usuario set suspendido_en = now() - interval '2 days' where id in (pg_temp.u('a1'), pg_temp.u('a2'), pg_temp.u('d2'));
update public.usuario set deleted_at = now() where id in (pg_temp.u('d1'), pg_temp.u('d2'));

create temp table antes as
select u.id, u.suspendido_en, u.deleted_at,
       (select string_agg(r.codigo, ',' order by r.codigo)
          from public.usuario_rol ur join public.rol r on r.id = ur.rol_id where ur.usuario_id = u.id) as roles
  from public.usuario u
 where u.id in (pg_temp.u('a1'), pg_temp.u('a2'), pg_temp.u('b1'));

-- ---------------------------------------------------------------------------
-- 1. La premisa
-- ---------------------------------------------------------------------------
select is(pg_temp.estado_de('a1'), 'SUSPENDIDA', 'Lucía está suspendida');
select is(pg_temp.estado_de('b1'), 'PENDIENTE_ASIGNACION', 'Mateo espera su asignación (sin campaña)');
select is((select count(*)::int from public.consentimiento_terminos where usuario_id in (pg_temp.u('a1'), pg_temp.u('a2'), pg_temp.u('b1'))), 0,
          'al empezar nadie aceptó');

-- ---------------------------------------------------------------------------
-- 2. La suspendida acepta
-- ---------------------------------------------------------------------------
select is(pg_temp.acepto('a1'), 'v1|false', 'Lucía (suspendida) acepta la vigente: v1, no estaba');
select is(pg_temp.versiones('a1'), 'v1', 'queda su fila de v1');
select ok((select aceptado_en >= now() - interval '1 minute' and aceptado_en <= now() + interval '1 minute'
                  and created_by = usuario_id and deleted_at is null and aceptado_en_telefono is null
             from public.consentimiento_terminos where usuario_id = pg_temp.u('a1') and version = 'v1'),
          'con la hora del servidor y quién lo aceptó');
select is((select count(*)::int from auditoria.audit_log a
             join public.consentimiento_terminos c on c.id = a.fila_id
            where a.event_type = 'terminos_aceptados' and a.actor_user_id = pg_temp.u('a1') and a.target_user_id = pg_temp.u('a1')
              and a.tabla = 'consentimiento_terminos' and a.metadata = jsonb_build_object('version', 'v1')), 1,
          'y el evento terminos_aceptados con la versión');
select is(pg_temp.acepto('a2', 'v1'), 'v1|false', 'un coordinador suspendido acepta v1 por nombre');
select is(pg_temp.acepto('a1'), 'v1|true', 'repetirla no hace nada: ya_estaba');
select is(pg_temp.versiones('a1'), 'v1', 'una sola fila');
select is(pg_temp.eventos('a1'), 1, 'y un solo evento');

-- La pendiente de asignación acepta (ya podía; no se rompe).
select is(pg_temp.acepto('b1'), 'v1|false', 'Mateo (pendiente de asignación) acepta la vigente');
select is(pg_temp.versiones('b1'), 'v1', 'queda su fila');

-- ---------------------------------------------------------------------------
-- 3. Aceptar solo guarda el consentimiento
-- ---------------------------------------------------------------------------
select is(pg_temp.estado_de('a1'), 'SUSPENDIDA', 'Lucía sigue suspendida después de aceptar');
select is(pg_temp.estado_de('b1'), 'PENDIENTE_ASIGNACION', 'Mateo sigue pendiente de asignación');
select results_eq(
  $$ select u.id, u.suspendido_en, u.deleted_at,
            (select string_agg(r.codigo, ',' order by r.codigo)
               from public.usuario_rol ur join public.rol r on r.id = ur.rol_id where ur.usuario_id = u.id)
       from public.usuario u where u.id in (select id from antes) order by u.id $$,
  $$ select id, suspendido_en, deleted_at, roles from antes order by id $$,
  'suspendido_en, baja y roles de las tres cuentas quedan exactamente como estaban');

-- El push de la suspendida sigue siendo CS004 entero: aceptar no le abrió la sincronización.
select pg_temp.actuar_como(pg_temp.u('a1'));
select throws_ok(
  format('select public.sync_push(%L::jsonb)',
         jsonb_build_object(
           'device', jsonb_build_object('device_id', '01920000-0000-7000-8000-0000000211d0', 'app_version', '1.4.2', 'schema_version', 1),
           'jobs', jsonb_build_array(jsonb_build_object('client_op_id', gen_random_uuid(), 'entity', 'consentimiento_terminos',
                                                       'op', 'aceptar_terminos', 'payload', jsonb_build_object('version', 'v1'))))),
  'CS004', null, 'la cuenta suspendida sigue con sync_push entero en CS004');
select pg_temp.como_servidor();

-- ---------------------------------------------------------------------------
-- 4. Lo que sigue rechazado
-- ---------------------------------------------------------------------------
select pg_temp.actuar_como(pg_temp.u('d1'));
select is(left(pg_temp.error_de($$ select * from public.aceptar_terminos() $$), 5), '42501', 'la cuenta dada de baja no acepta: 42501');
select pg_temp.actuar_como(pg_temp.u('d2'));
select is(left(pg_temp.error_de($$ select * from public.aceptar_terminos('v1') $$), 5), '42501',
          'la suspendida que además está dada de baja tampoco: 42501');
select pg_temp.actuar_como(pg_temp.u('a1'));
select is(left(pg_temp.error_de($$ select * from public.aceptar_terminos('v7') $$), 5), 'TC001',
          'la suspendida con una versión no publicada (v7): TC001');
select ok(pg_temp.error_de($$ select * from public.aceptar_terminos('v7') $$) like 'TC001|La versión de los Términos%publicadas: v1%',
          'con un aviso que dice cuáles hay');
select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true);
select is(left(pg_temp.error_de($$ select * from public.aceptar_terminos() $$), 5), '42501', 'sin sesión: 42501');
select pg_temp.como_servidor();
select is(pg_temp.versiones('d1'), '-', 'la de baja no dejó nada');
select is(pg_temp.versiones('d2'), '-', 'la suspendida y de baja tampoco');
select is(pg_temp.versiones('a1'), 'v1', 'ni los errores dejaron filas de más en la suspendida');

-- ---------------------------------------------------------------------------
-- 5. Sale la v2: la suspendida la acepta
-- ---------------------------------------------------------------------------
create or replace function public.terminos_versiones_publicadas() returns text[] language sql immutable set search_path = ''
as $$ select array['v1', 'v2']::text[] $$;
update public.parametro_global set valor = 2 where clave = 'terminos_version_vigente';
select is(public.terminos_version_vigente(), 'v2', 'se publicó la v2 y es la vigente');
select is(pg_temp.acepto('a1'), 'v2|false', 'Lucía acepta la nueva con null (la vigente)');
select is(pg_temp.versiones('a1'), 'v1,v2', 'queda el historial: v1 y v2');
select is(pg_temp.estado_de('a1'), 'SUSPENDIDA', 'y sigue suspendida');

-- ---------------------------------------------------------------------------
-- 6. Los privilegios no cambian
-- ---------------------------------------------------------------------------
select is(has_function_privilege('anon', 'public.aceptar_terminos(text)', 'execute'), false, 'anon no ejecuta aceptar_terminos');
select is(has_function_privilege('authenticated', 'public.aceptar_terminos(text)', 'execute'), true, 'authenticated sí');
select is((select prosecdef from pg_proc where oid = 'public.aceptar_terminos(text)'::regprocedure), true, 'sigue siendo SECURITY DEFINER');

select * from finish();
rollback;
