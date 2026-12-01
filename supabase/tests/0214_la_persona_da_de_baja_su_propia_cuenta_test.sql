-- pgTAP · migración 0214 (backend-supabase#330, HU-AUTH-013, ADR-005; decisiones de Cristian del 30/11: «Eliminar cta.»,
-- «Baja susp.» y «Baja coord.»): la persona da de baja su propia cuenta con dar_de_baja_mi_cuenta(p_operaciones_sin_subir).
--   1. La premisa: quién es quién (estado de cuenta) y que nadie está de baja.
--   2. El teléfono avisa lo que tiene sin subir: null o negativo es 22023; 1 y 2 son BA001 (singular y plural) y no cambian nada.
--   3. Sin sesión: 42501. Solo sobre la propia cuenta: la función no recibe a quién y la baja de Lucía no toca a nadie más.
--   4. Lucía sin nada pendiente: queda de baja (deleted_at con la hora del servidor), nombre, correo e historial intactos,
--      fcm_token limpio, sus sesiones cerradas, el acceso bloqueado, y el evento en audit_log sin datos personales.
--   5. La dada de baja no entra: sin roles (tiene_rol), no acepta los Términos y volver a pedirla es ya_estaba (también el doble
--      envío), sin segundo evento.
--   6. La cuenta suspendida se da de baja (la baja pisa la suspensión, suspendido_en intacto) y con algo pendiente no.
--   7. El coordinador: con una campaña que no terminó (en curso, por empezar, termina hoy) es BA002; sin ninguna activa (terminada,
--      dada de baja, ninguna) la pide como cualquiera. El administrador es BA003.
--   8. La baja no toca la inscripción, ni a la administración, ni a nadie más; los privilegios.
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
  select ('01920000-0000-7000-8000-0000000214' || p)::uuid;
$$;

create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || '|' || sqlerrm;
end $$;

-- «código|mensaje» de pedir la baja como la persona p con n operaciones sin subir, o «ok|baja_en|ya_estaba».
create or replace function pg_temp.pido(p text, n integer) returns text language plpgsql as $$
declare r record;
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  begin
    select * into r from public.dar_de_baja_mi_cuenta(n);
    perform pg_temp.como_servidor();
    return 'ok|' || r.baja_en || '|' || r.ya_estaba;
  exception when others then
    perform pg_temp.como_servidor();
    return sqlstate || '|' || sqlerrm;
  end;
end $$;

-- Solo el código de pedirla (ok si la dio).
create or replace function pg_temp.codigo(p text, n integer) returns text language sql as $$
  select split_part(pg_temp.pido(p, n), '|', 1);
$$;

create or replace function pg_temp.baja_de(p text) returns timestamptz language sql as $$
  select deleted_at from public.usuario where id = pg_temp.u(p);
$$;

create or replace function pg_temp.eventos(p text) returns int language sql as $$
  select count(*)::int from auditoria.audit_log a
   where a.event_type = 'cuenta_dada_de_baja' and a.target_user_id = pg_temp.u(p);
$$;

-- ¿Tiene el rol vigente para la base? (tiene_rol mira auth.uid()).
create or replace function pg_temp.tiene_rol_como(p text, p_rol text) returns boolean language plpgsql as $$
declare v boolean;
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  v := public.tiene_rol(p_rol);
  perform pg_temp.como_servidor();
  return v;
end $$;

create or replace function pg_temp.estado_de(p text) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.actuar_como(pg_temp.u(p));
  v := public.estado_cuenta();
  perform pg_temp.como_servidor();
  return v;
end $$;

-- Tokens de refresco de la persona (la base local no trae auth.sessions; si la trae, también se cuenta).
create or replace function pg_temp.sesiones_de(p text) returns int language plpgsql as $$
declare v int := 0; n int;
begin
  if to_regclass('auth.refresh_tokens') is not null then
    execute 'select count(*) from auth.refresh_tokens where user_id = $1' into n using pg_temp.u(p)::text;
    v := v + n;
  end if;
  if to_regclass('auth.sessions') is not null then
    execute 'select count(*) from auth.sessions where user_id = $1' into n using pg_temp.u(p);
    v := v + n;
  end if;
  return v;
end $$;

-- Deja una sesión abierta (un refresh token y, si existe la tabla, una sesión) para la persona.
create or replace function pg_temp.abrir_sesion(p text) returns void language plpgsql as $$
begin
  if to_regclass('auth.sessions') is not null then
    execute 'insert into auth.sessions (id, user_id) values ($1, $2)' using pg_temp.u(p), pg_temp.u(p);
  end if;
  if to_regclass('auth.refresh_tokens') is not null then
    execute 'insert into auth.refresh_tokens (instance_id, token, user_id, revoked) values ($1, $2, $3, false)'
      using '00000000-0000-0000-0000-000000000000'::uuid, 'tok-214-' || p, pg_temp.u(p)::text;
  end if;
end $$;

-- «bloqueada» si el acceso quedó bloqueado (banned_until en el futuro), «libre» si no, «sin-columna» si la base local no la trae.
create or replace function pg_temp.acceso_de(p text) returns text language plpgsql as $$
declare v boolean;
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'auth' and table_name = 'users' and column_name = 'banned_until') then
    return 'sin-columna';
  end if;
  execute 'select banned_until is not null and banned_until > now() from auth.users where id = $1' into v using pg_temp.u(p);
  return case when v then 'bloqueada' else 'libre' end;
end $$;

-- ---------------------------------------------------------------------------
-- Fixtures
--   a1 Lucía, colportora con campaña vigente (e1)           a2 Mateo, colportor sin campaña (pendiente de asignación)
--   a3 colportora suspendida                                 a4 coordinador: solo de una campaña terminada (e4) y otra dada de baja (e5)
--   a5 coordinador de una campaña que termina hoy (e2)       a6 coordinador de una campaña por empezar (e3)
--   a7 administrador                                         a8 colportora dada de baja por la administración
--   a9 coordinador sin ninguna campaña                       b1 colportor que no pide nada (el «otro»)
--   c1 coordinador de e1 (en curso, sin fecha de fin)
-- ---------------------------------------------------------------------------
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select pg_temp.u(s), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'baja214-' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['a1','a2','a3','a4','a5','a6','a7','a8','a9','b1','c1']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select pg_temp.u(x.s), r.id
  from (values ('a1','COLPORTOR'), ('a2','COLPORTOR'), ('a3','COLPORTOR'), ('a4','COORDINADOR'), ('a5','COORDINADOR'),
               ('a6','COORDINADOR'), ('a7','ADMIN'), ('a8','COLPORTOR'), ('a9','COORDINADOR'), ('b1','COLPORTOR'),
               ('c1','COORDINADOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
update public.usuario set nombre = 'Lucía', apellido = 'Pérez', fcm_token = 'fcm-token-lucia' where id = pg_temp.u('a1');
update public.usuario set fcm_token = 'fcm-token-otro' where id = pg_temp.u('b1');
update public.usuario set suspendido_en = now() - interval '3 days' where id = pg_temp.u('a3');
update public.usuario set deleted_at = now() - interval '5 days' where id = pg_temp.u('a8');

insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  (pg_temp.u('e1'), 'En curso',   'VERANO', public.hoy_montevideo() - 30, null,                             pg_temp.u('c1')),
  (pg_temp.u('e2'), 'Termina hoy','VERANO', public.hoy_montevideo() - 30, public.hoy_montevideo(),          pg_temp.u('a5')),
  (pg_temp.u('e3'), 'Por empezar','VERANO', public.hoy_montevideo() + 10, public.hoy_montevideo() + 40,     pg_temp.u('a6')),
  (pg_temp.u('e4'), 'Terminada',  'VERANO', public.hoy_montevideo() - 60, public.hoy_montevideo() - 1,      pg_temp.u('a4')),
  (pg_temp.u('e5'), 'De baja',    'VERANO', public.hoy_montevideo() - 30, null,                             pg_temp.u('a4'));
update public.campania set deleted_at = now() where id = pg_temp.u('e5');
insert into public.campania_colportor (campania_id, usuario_id, created_at)
values (pg_temp.u('e1'), pg_temp.u('a1'), now() - interval '20 days');

select pg_temp.abrir_sesion(s) from unnest(array['a1','a2','a3','a4','a5','a7','b1']) s;

create temp table antes as
select u.id, u.email, u.nombre, u.apellido, u.created_at, u.suspendido_en, u.deleted_at, u.fcm_token
  from public.usuario u where u.id in (pg_temp.u('b1'), pg_temp.u('a7'), pg_temp.u('a5'), pg_temp.u('a6'), pg_temp.u('a3'));

-- ---------------------------------------------------------------------------
-- 1. La premisa
-- ---------------------------------------------------------------------------
select is(pg_temp.estado_de('a1'), 'ACTIVA', 'Lucía está activa (inscripta en una campaña vigente)');
select is(pg_temp.estado_de('a2'), 'PENDIENTE_ASIGNACION', 'Mateo espera su asignación');
select is(pg_temp.estado_de('a3'), 'SUSPENDIDA', 'a3 está suspendida');
select is((select count(*)::int from public.usuario where id in (select pg_temp.u(s) from unnest(array['a1','a2','a3','a4','a5','a6','a7','a9','b1','c1']) s)
            and deleted_at is not null), 0, 'ninguna de las cuentas del caso está de baja (salvo a8, la de la administración)');
select is((select count(*)::int from public.campania_coordinador where deleted_at is null and campania_id in (select pg_temp.u(s) from unnest(array['e1','e2','e3','e4','e5']) s)), 5,
          'el espejo de campania.coordinador_id deja una fila de coordinador por campaña');

-- ---------------------------------------------------------------------------
-- 2. El aviso del teléfono: lo que tiene sin subir
-- ---------------------------------------------------------------------------
select is(pg_temp.codigo('a1', null), '22023', 'sin avisar cuántas tiene sin subir (null): 22023');
select is(pg_temp.codigo('a1', -1), '22023', 'un número negativo: 22023');
select ok(pg_temp.pido('a1', null) like '22023|Avisá cuántas operaciones%', 'y el mensaje dice qué mandar');
select is(pg_temp.codigo('a1', 1), 'BA001', 'con 1 operación sin subir: BA001');
select ok(pg_temp.pido('a1', 1) like 'BA001|Tenés 1 operación sin subir. Sincronizalas antes de eliminar tu cuenta%', 'en singular y diciendo qué hacer');
select ok(pg_temp.pido('a1', 7) like 'BA001|Tenés 7 operaciones sin subir.%', 'con 7: en plural');
select is(pg_temp.baja_de('a1'), null, 'rechazada, la cuenta sigue activa (deleted_at null)');
select is(pg_temp.eventos('a1'), 0, 'y no deja ningún evento');
select is(pg_temp.sesiones_de('a1') >= 1, true, 'y sus sesiones siguen abiertas');
select is(pg_temp.acceso_de('a1'), case when pg_temp.acceso_de('a1') = 'sin-columna' then 'sin-columna' else 'libre' end, 'y su acceso sigue libre');

-- ---------------------------------------------------------------------------
-- 3. Sin sesión; solo sobre la propia cuenta
-- ---------------------------------------------------------------------------
select pg_temp.como_servidor();
select is(split_part(pg_temp.error_de('select * from public.dar_de_baja_mi_cuenta(0)'), '|', 1), '42501', 'sin sesión: 42501');
select is((select pg_get_function_arguments(p.oid) from pg_proc p
            where p.proname = 'dar_de_baja_mi_cuenta' and p.pronamespace = 'public'::regnamespace),
          'p_operaciones_sin_subir integer', 'la función no recibe a quién: solo el aviso del teléfono');

-- ---------------------------------------------------------------------------
-- 4. Lucía, sin nada pendiente
-- ---------------------------------------------------------------------------
select ok(pg_temp.pido('a1', 0) like 'ok|%|false', 'Lucía pide la baja con 0 pendientes: la da (ya_estaba = false)');
select ok(pg_temp.baja_de('a1') >= now() - interval '1 minute' and pg_temp.baja_de('a1') <= now() + interval '1 minute',
          'queda de baja con la hora del servidor (deleted_at)');
select results_eq(
  $$ select email, nombre, apellido, created_at, suspendido_en from public.usuario where id = pg_temp.u('a1') $$,
  $$ select 'baja214-a1@example.com'::text, 'Lucía'::text, 'Pérez'::text,
            (select created_at from public.usuario where id = pg_temp.u('a1')), null::timestamptz $$,
  'su correo, su nombre y su apellido se conservan (ADR-005)');
select is((select fcm_token from public.usuario where id = pg_temp.u('a1')), null, 'el token de las push se limpia');
select is(pg_temp.sesiones_de('a1'), 0, 'sus sesiones quedaron cerradas');
select is(pg_temp.acceso_de('a1'), case when pg_temp.acceso_de('a1') = 'sin-columna' then 'sin-columna' else 'bloqueada' end,
          'y su acceso quedó bloqueado (banned_until), si la base lo trae');
select is(pg_temp.eventos('a1'), 1, 'un evento cuenta_dada_de_baja sobre ella');
select ok((select a.actor_user_id = pg_temp.u('a1') and a.tabla = 'usuario' and a.fila_id = pg_temp.u('a1')
                  and a.metadata ->> 'origen' = 'PROPIA' and (a.metadata ->> 'tenia_suspension')::boolean = false
                  and (a.metadata ->> 'sesiones_cerradas')::int >= 0
             from auditoria.audit_log a where a.event_type = 'cuenta_dada_de_baja' and a.target_user_id = pg_temp.u('a1')),
          'con ella de actora, la fila, origen PROPIA, sin suspensión y las sesiones cerradas');
select is((select count(*)::int from public.campania_colportor where usuario_id = pg_temp.u('a1') and deleted_at is null), 1,
          'su inscripción no se toca (el historial queda como estaba)');

-- ---------------------------------------------------------------------------
-- 5. La dada de baja no entra; pedirla de nuevo es ya_estaba
-- ---------------------------------------------------------------------------
select is(pg_temp.tiene_rol_como('a1', 'COLPORTOR'), false, 'sin ningún rol para la base, aunque su sesión viva un rato más');
select is(pg_temp.codigo('a1', 0), 'ok', 'volver a pedirla (doble toque, o reintento tras un corte) no falla');
select ok(pg_temp.pido('a1', 0) like 'ok|%|true', 'y dice que ya estaba');
select is(pg_temp.codigo('a1', 3), 'BA001', 'ya de baja pero otro teléfono avisa 3 sin subir: BA001, no ok (la app no borra ventas)');
select ok(pg_temp.pido('a1', 1) like 'BA001|Tenés 1 operación sin subir y tu cuenta ya está dada de baja%', 'y el mensaje dice qué hacer');
select is(pg_temp.codigo('a1', null), '22023', 'ya de baja y sin avisar el aviso (null): 22023');
select is(pg_temp.codigo('a1', -1), '22023', 'ya de baja y negativo: 22023');
select is(pg_temp.codigo('a8', 2), 'BA001', 'la de la administración con 2 sin subir: BA001');
select is(pg_temp.eventos('a1'), 1, 'sin un segundo evento');
select is(pg_temp.baja_de('a1') = (select deleted_at from public.usuario where id = pg_temp.u('a1')), true, 'ni mover la hora de la baja');
select is(split_part(pg_temp.error_de(
            format('select set_config(%L, %L, true), set_config(%L, %L, true), set_config(%L, %L, true), set_config(%L, %L, true), public.aceptar_terminos(%L)',
                   'request.jwt.claims', json_build_object('sub', pg_temp.u('a1'), 'role', 'authenticated')::text,
                   'request.jwt.claim.sub', pg_temp.u('a1')::text, 'request.jwt.claim.role', 'authenticated', 'role', 'authenticated', 'v1')), '|', 1),
          '42501', 'no acepta los Términos: la cuenta de baja no entra');
select pg_temp.como_servidor();
select is(pg_temp.codigo('a8', 0), 'ok', 'la que dio de baja la administración también recibe ya_estaba (sin tocar nada)');
select is(pg_temp.eventos('a8'), 0, 'y no deja evento');

-- ---------------------------------------------------------------------------
-- 6. La cuenta suspendida
-- ---------------------------------------------------------------------------
select is(pg_temp.codigo('a3', 2), 'BA001', 'suspendida con operaciones sin subir: BA001 (no se pierde nada)');
select is(pg_temp.baja_de('a3'), null, 'y sigue sin baja');
select ok(pg_temp.pido('a3', 0) like 'ok|%|false', 'suspendida y sin nada pendiente: la baja pisa la suspensión');
select ok(pg_temp.baja_de('a3') is not null
          and (select u.suspendido_en = x.suspendido_en and u.deleted_at is not null
                 from public.usuario u join antes x on x.id = u.id where u.id = pg_temp.u('a3')),
          'queda de baja y su suspendido_en sigue igual (la reactivación la devuelve a su estado de antes)');
select ok((select (a.metadata ->> 'tenia_suspension')::boolean from auditoria.audit_log a
            where a.event_type = 'cuenta_dada_de_baja' and a.target_user_id = pg_temp.u('a3')), 'el evento dice que tenía suspensión');
select is(pg_temp.sesiones_de('a3'), 0, 'y también se le cerraron las sesiones');

-- Mateo, sin campaña
select ok(pg_temp.pido('a2', 0) like 'ok|%|false', 'Mateo (pendiente de asignación) la pide como cualquiera');

-- ---------------------------------------------------------------------------
-- 7. Coordinadores y administradores
-- ---------------------------------------------------------------------------
select is(pg_temp.codigo('a5', 0), 'BA002', 'coordina una campaña que termina hoy (no terminó): BA002');
select ok(pg_temp.pido('a5', 0) like 'BA002|Todavía coordinás una campaña que no terminó%Pedile a la administración%', 'con el aviso de pedírselo a la administración');
select is(pg_temp.codigo('c1', 0), 'BA002', 'coordina una campaña en curso sin fecha de fin: BA002');
select is(pg_temp.codigo('a6', 0), 'BA002', 'una campaña por empezar tampoco terminó: BA002');
select is(pg_temp.codigo('a5', 5), 'BA002', 'BA002 va antes que las pendientes (sincronizar no lo arregla)');
select results_eq(
  $$ select id, email, nombre, apellido, created_at, suspendido_en, deleted_at, fcm_token from public.usuario
      where id in (pg_temp.u('a5'), pg_temp.u('a6')) order by id $$,
  $$ select id, email, nombre, apellido, created_at, suspendido_en, deleted_at, fcm_token from antes
      where id in (pg_temp.u('a5'), pg_temp.u('a6')) order by id $$,
  'rechazados, siguen exactamente igual');
select is(pg_temp.sesiones_de('a5') >= 1, true, 'y con sus sesiones abiertas');
select ok(pg_temp.pido('a4', 0) like 'ok|%|false', 'solo de una campaña terminada y otra dada de baja: la pide como cualquier colportor');
select is(pg_temp.eventos('a4'), 1, 'con su evento');
select ok(pg_temp.pido('a9', 0) like 'ok|%|false', 'coordinador sin ninguna campaña: también');
select is(pg_temp.codigo('a7', 0), 'BA003', 'el administrador: BA003');
select ok(pg_temp.pido('a7', 0) like 'BA003|Una cuenta de administración no se elimina sola. Pedile a otro administrador%', 'con el aviso de pedírselo a otro administrador');
select is(pg_temp.baja_de('a7'), null, 'y sigue activo');
select is(pg_temp.eventos('a7'), 0, 'sin evento');

-- ---------------------------------------------------------------------------
-- 8. La baja no toca a nadie más; privilegios
-- ---------------------------------------------------------------------------
select results_eq(
  $$ select id, email, nombre, apellido, created_at, suspendido_en, deleted_at, fcm_token from public.usuario
      where id in (pg_temp.u('b1'), pg_temp.u('a7')) order by id $$,
  $$ select id, email, nombre, apellido, created_at, suspendido_en, deleted_at, fcm_token from antes
      where id in (pg_temp.u('b1'), pg_temp.u('a7')) order by id $$,
  'el otro colportor y el administrador no cambiaron en nada');
select is(pg_temp.sesiones_de('b1') >= 1, true, 'y el otro colportor conserva sus sesiones');
select is((select count(*)::int from auditoria.audit_log where event_type = 'cuenta_dada_de_baja'), 5,
          'cinco bajas con evento: Lucía, la suspendida, Mateo y los dos coordinadores sin campañas activas');
select is(has_function_privilege('anon', 'public.dar_de_baja_mi_cuenta(integer)', 'execute'), false, 'anon no la ejecuta');
select is(has_function_privilege('authenticated', 'public.dar_de_baja_mi_cuenta(integer)', 'execute'), true, 'authenticated sí');
select is(has_function_privilege('service_role', 'public.dar_de_baja_mi_cuenta(integer)', 'execute'), false, 'service_role no');

select * from finish();
rollback;
