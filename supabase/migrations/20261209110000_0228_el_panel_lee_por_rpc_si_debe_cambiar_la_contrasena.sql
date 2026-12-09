-- ============================================================================
-- 0228 · El panel lee por RPC si la cuenta debe cambiar la contraseña
--        (backend-supabase#370; seguimiento de front-coordinadores-web#259 / PR front-coordinadores-web#261; ADR-013)
--
-- ## El caso
--
-- Marta, coordinadora, entra al panel con la contraseña temporal. En cada pedido el panel tiene que saber si todavía debe cambiarla,
-- para mostrarle «Cambiá tu contraseña» antes de dejarla seguir. La 0225 dejó solo la columna `usuario.debe_cambiar_contrasena`, y
-- el panel no lee tablas con `.from()` (ADR-013: va por RPC, como `acompaniantes_del_panel` y la lectura de Términos aceptados).
--
-- ## Qué hace
--
--   · `public.debe_cambiar_contrasena()` -> boolean. Sin parámetros: lee la fila `usuario` de `auth.uid()`.
--       - true  = la cuenta entró con una contraseña temporal y todavía no la cambió (la marca de la 0225).
--       - false = no debe cambiarla, o no hay fila de `usuario` para esta sesión (igual que una base sin la columna: no frena a nadie).
--       - Sin sesión NO devuelve false: falla con 42501 («Hace falta iniciar sesión…»), para que el panel no confunda «no hay sesión»
--         con «no debe cambiarla».
--   · Es INVOKER y no toca permisos de tablas: cada persona lee solo lo suyo, por la política `usuario_select_propio_o_admin` (0015).
--     Esa misma política es la que decide qué filas ve: la función además filtra por `auth.uid()`, así que un ADMIN (que ve todas las
--     filas de `usuario`) tampoco lee la marca de otra cuenta con esta RPC.
--   · `grant execute` solo a `authenticated` (ni `anon` ni PUBLIC). STABLE: depende de la sesión y no escribe nada.
--
-- ## La cabecera de la 0225
--
-- La 0225 (ya aplicada, forward-only: no se edita) dice en su punto 4 que la marca se lee como una columna más de `usuario` y que
-- «no hace falta una RPC». Eso sigue valiendo para el móvil, que lee `usuario` directo y puede seguir así (no hace falta cambiarlo,
-- ni usar esta RPC). Para el PANEL es al revés: lee por esta RPC. El `comment on column` de abajo deja eso escrito donde se mira
-- (`\d+ usuario`, esquema de datos); la cabecera de la 0225 queda como historia.
--
-- ## Para otros repos
--
--   · front-coordinadores-web#259 (PR #261): llama a `supabase.rpc('debe_cambiar_contrasena')`; `true` = pantalla obligatoria; un
--     error 42501 = sesión vencida (volver al login), no «no debe».
--   · docs-organizacion: `esquema-datos.md` (la marca se lee por esta RPC en el panel) y «Lecturas del panel».
--
-- Forward-only: esta migración no se edita una vez aplicada; no cambia ningún dato. Lo prueba supabase/tests/0228_… .
-- ============================================================================

create function public.debe_cambiar_contrasena()
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Hace falta iniciar sesión. Entrá con tu cuenta y volvé a intentar.'
      using errcode = 'insufficient_privilege';
  end if;

  return coalesce(
    (select u.debe_cambiar_contrasena
       from public.usuario u
      where u.id = auth.uid()),
    false);
end;
$$;

comment on function public.debe_cambiar_contrasena() is
  'Panel (0228, backend-supabase#370, ADR-013): true si la cuenta de quien llama todavía debe cambiar su contraseña temporal '
  '(usuario.debe_cambiar_contrasena, 0225); false si no, o si no hay fila de usuario. Sin sesión: 42501. INVOKER: cada persona lee '
  'solo lo suyo (usuario_select_propio_o_admin, 0015).';

revoke all on function public.debe_cambiar_contrasena() from public, anon, authenticated, service_role;
grant execute on function public.debe_cambiar_contrasena() to authenticated;

comment on column public.usuario.debe_cambiar_contrasena is
  'true = la persona entró con una contraseña temporal y tiene que cambiarla antes de seguir (0225, #359). La enciende el servidor '
  'al crear la cuenta (o el ADMIN); se apaga sola cuando cambia la contraseña de auth.users (trigger on_auth_user_password_changed). '
  'Un cliente con JWT que no es ADMIN no la cambia con un UPDATE directo (42501). La lee el móvil tras el login como columna de '
  'usuario; el panel la lee por la RPC public.debe_cambiar_contrasena() (0228, ADR-013).';
