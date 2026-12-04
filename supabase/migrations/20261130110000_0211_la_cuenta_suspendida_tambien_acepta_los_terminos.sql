-- ============================================================================
-- 0211 · La cuenta suspendida (y la que espera asignación) también acepta los Términos
--        (backend-supabase#326, seguimiento de docs-organizacion#222; decisión de Cristian del 30/11 en
--        front-colportores-mobile#746, https://github.com/Colportores/front-colportores-mobile/issues/746#issuecomment-7291601350)
--
-- ## El caso
--
-- Lucía (colportora) está suspendida. Abre la app y salió la v2 de los Términos y la Política de Privacidad. Antes de ver su
-- pantalla (la de «cuenta suspendida») la app le pide aceptarlos, como a cualquier cuenta. Hasta hoy (0182)
-- `aceptar_terminos()` la rechazaba con `42501` por estar suspendida: no podía aceptar y quedaba trabada en el pedido.
-- Lo mismo vale para Mateo, que todavía no tiene campaña (cuenta pendiente de asignación): ya aceptaba, y sigue aceptando.
--
-- ## Qué cambia
--
--   · `aceptar_terminos(p_version)` ya no mira `usuario.suspendido_en`: una cuenta suspendida registra la aceptación igual que
--     una activa o una pendiente de asignación (misma fila, misma hora del servidor, mismo evento `terminos_aceptados`).
--   · Una cuenta **dada de baja** (`usuario.deleted_at`) o sin perfil, y la llamada sin sesión, siguen con `42501`: esa persona
--     no puede entrar.
--
-- ## Lo que NO cambia
--
--   · Aceptar solo guarda el consentimiento: no reactiva la cuenta (`suspendido_en` queda como estaba) ni le da ningún otro
--     permiso. Todo lo demás que una cuenta suspendida no puede hacer sigue igual.
--   · El trabajo `aceptar_terminos` del push (0191) tampoco se toca: el push de una cuenta suspendida sigue siendo `CS004`
--     entero (0143), antes de llegar al trabajo. Ver la pendiente del PR.
--   · Firma, permisos, errores (`TC001` para una versión no publicada) y el resto del cuerpo son los de la 0182.
--
-- ## Los datos
--
-- Solo cambia la función (`create or replace`, misma firma): no toca ninguna fila ni ninguna tabla. Forward-only; lo prueba
-- supabase/tests/0211_… (y se ajustó el 0182, que daba por hecho el rechazo).
--
-- ## Para otros repos
--
--   · front-colportores-mobile#746: la app pide aceptar los Términos también a la cuenta suspendida o pendiente, antes de su
--     pantalla; con conexión llama `aceptar_terminos()`.
--   · docs-organizacion: HU-AUTH-011 y `esquema-datos.md` (`consentimiento_terminos`), la línea de «quién acepta».
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

create or replace function public.aceptar_terminos(p_version text default null)
returns table (version text, aceptado_en timestamptz, ya_estaba boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_yo      uuid := auth.uid();
  v_version text := coalesce(p_version, public.terminos_version_vigente());
  v_fila    public.consentimiento_terminos;
  v_nueva   boolean := false;
begin
  -- Desde la 0211 la cuenta suspendida también acepta: solo se rechaza sin sesión, sin perfil o dada de baja.
  if v_yo is null
     or not exists (select 1 from public.usuario u
                     where u.id = v_yo and u.deleted_at is null) then
    raise exception 'Entrá con tu cuenta para aceptar los Términos y la Política de Privacidad.'
      using errcode = 'insufficient_privilege';
  end if;

  if v_version is null
     or v_version !~ '^v[1-9][0-9]{0,8}$'
     or not (v_version = any (public.terminos_versiones_publicadas())) then
    raise exception 'La versión de los Términos y la Política de Privacidad no es una versión publicada (publicadas: %; llegó "%").',
      array_to_string(public.terminos_versiones_publicadas(), ', '), left(coalesce(v_version, ''), 40)
      using errcode = 'TC001';
  end if;

  insert into public.consentimiento_terminos as c (usuario_id, version, created_by)
  values (v_yo, v_version, v_yo)
  on conflict on constraint consentimiento_terminos_usuario_version_key do nothing
  returning * into v_fila;
  v_nueva := found;

  if not v_nueva then
    select * into v_fila from public.consentimiento_terminos c
     where c.usuario_id = v_yo and c.version = v_version;
  else
    perform auditoria.registrar('terminos_aceptados', 'consentimiento_terminos', v_fila.id, v_yo,
                                jsonb_build_object('version', v_version));
  end if;

  return query select v_fila.version, v_fila.aceptado_en, not v_nueva;
end;
$$;

comment on function public.aceptar_terminos(text) is
  'La persona autenticada, con cualquier rol (colportor, coordinador o administrador) y en cualquier estado de cuenta salvo '
  'dada de baja (activa, pendiente de asignación o suspendida; la 0211 sumó la suspendida), acepta una versión publicada de '
  'los Términos y la Política de Privacidad (null = la vigente): guarda su fila en consentimiento_terminos con la hora del '
  'servidor y deja el evento terminos_aceptados en audit_log (0182, sobre 0065). Solo guarda el consentimiento: no reactiva '
  'la cuenta ni da otro permiso. Repetirla no hace nada (ya_estaba = true). Errores: 42501 sin sesión, sin perfil o cuenta '
  'dada de baja; TC001 la versión no es una de las publicadas.';

revoke all on function public.aceptar_terminos(text) from public, anon, authenticated, service_role;
grant execute on function public.aceptar_terminos(text) to authenticated;
