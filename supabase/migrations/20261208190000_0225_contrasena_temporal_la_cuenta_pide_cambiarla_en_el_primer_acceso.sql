-- ============================================================================
-- 0225 · Contraseña temporal: la cuenta pide cambiarla en el primer acceso
--        (backend-supabase#359; pedido de Cristian del 08/12 vía colportores-produccion y orquestador-general, PEDIDO p261208-01)
--
-- ## El caso
--
-- Las cuentas de los colportores y de dos coordinadoras en producción se crean con una contraseña temporal común. Lucía, colportora,
-- entra por primera vez con esa contraseña: la app tiene que mostrarle «Cambiá tu contraseña» antes de dejarla seguir. Cuando Lucía
-- la cambia, la marca se apaga sola y no vuelve a molestarla. Ni Lucía ni nadie con su sesión puede apagarla (ni encenderla) a mano:
-- si pudiera, bastaría con un PATCH para saltearse el cambio obligatorio.
--
-- ## Qué hace
--
--   1. `public.usuario.debe_cambiar_contrasena boolean not null default false`: true = en el próximo acceso hay que cambiar la
--      contraseña. Toda fila que ya existe queda en false (no se cambia ningún dato; nadie pasa a deber el cambio por esta migración).
--   2. Quién la escribe: el servidor (service_role / SQL de quien crea las cuentas), el ADMIN y el trigger del punto 3. Un cliente con
--      JWT que no es ADMIN, incluida la propia persona, recibe 42501 si intenta cambiarla con un UPDATE directo (mismo patrón que
--      `usuario.carrera_id`, 0117). INVOKER a propósito: `current_user` tiene que ser el de quien ejecuta el UPDATE.
--   3. Se apaga sola cuando la persona cambia su contraseña: trigger SECURITY DEFINER sobre `auth.users` (después de cambiar
--      `encrypted_password`) que solo sabe poner false y solo en la fila `usuario` de ESA cuenta.
--   4. La lee el móvil tras el login: es una columna más de `usuario`, y la política `usuario_select_propio_o_admin` (0015) ya deja que
--      cada persona lea su fila. No hace falta una RPC ni cambia el sync (`usuario` no es entidad del motor).
--
-- ## Cómo se usa al crear las cuentas (para quien las crea)
--
--   · Crear la cuenta con la contraseña temporal y DESPUÉS marcar `update public.usuario set debe_cambiar_contrasena = true where …`.
--   · Si más tarde se vuelve a poner una contraseña temporal a una cuenta existente: poner la contraseña primero y la marca después,
--     porque cambiar la contraseña apaga la marca (es justo lo que se quiere cuando la cambia la propia persona).
--
-- ## Para otros repos
--
--   · front-colportores-mobile: tras el login lee `usuario.debe_cambiar_contrasena`; en true muestra la pantalla obligatoria y no deja
--     seguir hasta que `updateUser(password)` salga bien (la marca se apaga en el servidor, el cliente no la escribe).
--   · docs-organizacion: `esquema-datos.md` (columna nueva) y la HU de cambio de contraseña.
--
-- Forward-only: esta migración no se edita una vez aplicada; preserva todos los datos. La prueba es supabase/tests/0225_… .
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. La columna
-- ----------------------------------------------------------------------------

alter table public.usuario
  add column debe_cambiar_contrasena boolean not null default false;

comment on column public.usuario.debe_cambiar_contrasena is
  'true = la persona entró con una contraseña temporal y tiene que cambiarla antes de seguir (0225, #359). La enciende el servidor '
  'al crear la cuenta (o el ADMIN); se apaga sola cuando cambia la contraseña de auth.users (trigger on_auth_user_password_changed). '
  'Un cliente con JWT que no es ADMIN no la cambia con un UPDATE directo (42501). La lee el móvil tras el login.';

-- ----------------------------------------------------------------------------
-- 2. Quién la escribe
-- ----------------------------------------------------------------------------

create function public.tg_usuario_contrasena_temporal_servidor()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.debe_cambiar_contrasena is not distinct from old.debe_cambiar_contrasena then
    return new;
  end if;

  if current_user in ('authenticated', 'anon') and not public.tiene_rol('ADMIN') then
    raise exception 'La marca de contraseña temporal no se cambia desde la app: se apaga sola cuando cambiás tu contraseña.'
      using errcode = '42501';
  end if;

  return new;
end;
$$;

comment on function public.tg_usuario_contrasena_temporal_servidor() is
  'BEFORE UPDATE OF debe_cambiar_contrasena en usuario (0225, #359): un cliente con JWT que no es ADMIN no la cambia (42501); sí el '
  'servidor, el ADMIN y el trigger que la apaga al cambiar la contraseña.';

revoke all on function public.tg_usuario_contrasena_temporal_servidor() from public, anon, authenticated, service_role;

create trigger usuario_contrasena_temporal_servidor
  before update of debe_cambiar_contrasena on public.usuario
  for each row execute function public.tg_usuario_contrasena_temporal_servidor();

-- ----------------------------------------------------------------------------
-- 3. Se apaga sola al cambiar la contraseña
-- ----------------------------------------------------------------------------

-- DEFINER: corre como su dueño (current_user no es authenticated), así que pasa el trigger del punto 2. Solo escribe false y solo en
-- la fila de la cuenta que cambió la contraseña (`new.id` de auth.users = `usuario.id`).
create function public.tg_auth_contrasena_cambiada()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.usuario u
     set debe_cambiar_contrasena = false
   where u.id = new.id
     and u.debe_cambiar_contrasena;
  return null;
end;
$$;

comment on function public.tg_auth_contrasena_cambiada() is
  'AFTER UPDATE OF encrypted_password en auth.users (0225, #359): apaga usuario.debe_cambiar_contrasena de esa cuenta. Solo escribe false.';

revoke all on function public.tg_auth_contrasena_cambiada() from public, anon, authenticated, service_role;

create trigger on_auth_user_password_changed
  after update of encrypted_password on auth.users
  for each row
  when (old.encrypted_password is distinct from new.encrypted_password)
  execute function public.tg_auth_contrasena_cambiada();
