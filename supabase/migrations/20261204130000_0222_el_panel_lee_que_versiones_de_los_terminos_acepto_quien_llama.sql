-- ============================================================================
-- 0222 · RPC de lectura: qué versiones de los Términos aceptó quien llama
--        (backend-supabase#352, pedido de front-coordinadores-web#146; decisión del orquestador del 04/12 por el mapa de
--        decisiones: ADR-013, los clientes leen por RPC y nunca con `.from()`; HU-AUTH-012)
--
-- ## El caso
--
-- Marta (coordinadora) entra al panel. Si ya aceptó la versión vigente de los Términos y la Política de Privacidad, pasa
-- directo y no ve ninguna pantalla (HU-AUTH-012). Si no, ve «Antes de entrar, aceptá los Términos» (38T · 01), o «Hay una
-- versión nueva…» (38T · 03) si aceptó una anterior; y con la v2 publicada y el panel abierto, la próxima acción la frena
-- (38T · 08). Hoy el panel no tiene cómo saber qué aceptó (el teléfono lo sabe por el pull de `consentimiento_terminos`,
-- 0182; el panel no sincroniza y no puede leer la tabla con `.from()`), así que la guarda está apagada.
--
-- ## Qué hace
--
--   `terminos_aceptados()` devuelve las versiones que aceptó quien llama, como `text[]` con el mismo formato `vN` que
--   `terminos_version_vigente()` (por ejemplo `{v1,v2}`), de la más vieja a la más nueva; `{}` si no aceptó ninguna.
--   El panel compara con `terminos_version_vigente()`: si la vigente está en la lista, pasa.
--
--   · Sirve para cualquier rol (colportor, coordinador, administrador): no mira el rol, solo `auth.uid()`.
--   · No tiene parámetro de persona: cada una lee solo lo suyo, como ya lo permite la RLS de `consentimiento_terminos`
--     (0065). No cambia ningún permiso ni ninguna política.
--   · Sin sesión levanta `42501`, como `aceptar_terminos()` (0182).
--   · Es `stable`: lee la tabla en el momento de la llamada, así que refleja `aceptar_terminos()` al instante.
--   · No cuenta las filas dadas de baja (`deleted_at`).
--
-- ## Lo que NO hace
--
--   · No devuelve cuándo se publicó cada versión («VIGENTE DESDE» de 38T): la base no lo guarda (`terminos_versiones_publicadas()`
--     es una lista de versiones, sin fecha). No se inventa; la línea «Qué cambió» no existe en la base y el canvas dice que
--     sin ella no se muestra. Si Cristian decide guardar la fecha de publicación, es una migración aparte.
--   · No bloquea nada en el servidor: pedir la aceptación es del panel.
--
-- ## Los datos
--
-- Ninguno: una función nueva de solo lectura. Forward-only. Lo prueba supabase/tests/0222_… .
--
-- ## Para otros repos
--
--   · front-coordinadores-web#146: el panel llama `terminos_aceptados()` junto con `terminos_version_vigente()`.
--   · docs-organizacion: contrato y esquema con la RPC nueva (la lista de RPC de lectura del panel).
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

create function public.terminos_aceptados()
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_yo uuid := auth.uid();
begin
  if v_yo is null then
    raise exception 'Entrá con tu cuenta para ver qué Términos y Política de Privacidad aceptaste.'
      using errcode = 'insufficient_privilege';
  end if;

  return coalesce(
    (select array_agg(c.version order by substr(c.version, 2)::int)
       from public.consentimiento_terminos c
      where c.usuario_id = v_yo and c.deleted_at is null),
    '{}'::text[]);
end;
$$;

comment on function public.terminos_aceptados() is
  'Las versiones de los Términos y la Política de Privacidad que aceptó quien llama (v1, v2…, de la más vieja a la más '
  'nueva; {} si ninguna), con el mismo formato que terminos_version_vigente(). Cualquier rol, solo lo propio (auth.uid(), '
  'sin parámetro de persona). Refleja aceptar_terminos() al instante. 42501 sin sesión (0222, backend-supabase#352, '
  'HU-AUTH-012).';

revoke all on function public.terminos_aceptados() from public, anon, authenticated, service_role;
grant execute on function public.terminos_aceptados() to authenticated, service_role;
