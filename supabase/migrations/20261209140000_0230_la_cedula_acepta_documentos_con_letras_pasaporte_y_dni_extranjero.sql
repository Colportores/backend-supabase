-- ============================================================================
-- 0230 · La cédula de la ficha acepta documentos con letras: pasaporte y DNI extranjeros
--        (backend-supabase#371; pedido de Cristian del 08/12 vía colportores-produccion: «mod en el back para que sea
--        más flexible y acepte letras»; seguimientos de front: front-colportores-mobile#871, front-coordinadores-web#262)
--
-- ## El caso
--
-- En la campaña de producción hay colportores extranjeros (argentinos, bolivianos). Dos tienen un documento con letras
-- (pasaporte o DNI con prefijo; formas «A9999999» y «AA99999») y se quedan sin ficha: la 0199 exige 7 u 8 dígitos, el
-- registro los rechaza con CD005 y el CHECK de `ficha_administrativa` también.
--
-- ## Qué cambia
--
--   · La forma de la ficha pasa a un documento ALFANUMÉRICO: letras A-Z y dígitos, de 5 a 20 caracteres, guardado sin
--     puntos, guiones ni espacios y en mayúsculas. Es lo que decide el implementador (el issue pedía «largo razonable,
--     por ejemplo 5 a 20»): se tomó ese rango, que es el mismo que piden el formulario de la app y el del panel
--     (#871, #262).
--   · `cedula_normalizada()` suma las MAYÚSCULAS: pasa solo las letras a-z de ASCII (no `upper()`, que convertiría una
--     «ß» en «SS» y un «ı» en «I» y dejaría pasar texto que no es un documento). Las letras con tilde, la «ñ» y todo lo
--     que no es A-Z, 0-9, punto, guion o espacio se rechazan.
--   · `tg_auth_usuario_nuevo()` acepta esa forma y, si no la cumple, frena el registro con el mismo CD005 y un aviso que
--     dice qué hacer. Sigue sin repetir lo que llegó (dato personal).
--   · El CHECK de la tabla pasa de «7 u 8 dígitos» a «5 a 20 letras o dígitos».
--
-- ## Los datos
--
-- Las fichas que ya existen no cambian: todas son 7 u 8 dígitos y cumplen la forma nueva (las mayúsculas no tocan un
-- dígito), así que ninguna fila se actualiza y ningún `sync_version` ni `xmin_w` se mueve. Un DNI extranjero de 7 u 8
-- dígitos sigue entrando como una cédula: el servidor no distingue el país del documento.
--
-- Forward-only: esta migración no se edita una vez aplicada. Llega a producción (tiybkoltyxqzjoxmkqtt): después de
-- desplegarla, colportores-produccion carga las fichas que faltan (filas 24 y 25).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. La forma, en un solo lugar
-- ----------------------------------------------------------------------------

-- El documento sin puntos, guiones ni espacios y con las letras en mayúscula. No valida: la forma la mira quien la usa
-- (5 a 20 letras A-Z o dígitos). Solo sube a-z de ASCII.
create or replace function public.cedula_normalizada(p_cedula text)
returns text
language sql
immutable
set search_path = ''
as $$
  select translate(regexp_replace(p_cedula, '[.[:space:]-]', '', 'g'),
                   'abcdefghijklmnopqrstuvwxyz', 'ABCDEFGHIJKLMNOPQRSTUVWXYZ')
$$;

comment on function public.cedula_normalizada(text) is
  'El documento sin puntos, guiones ni espacios y con las letras a-z de ASCII en mayúscula (0199, 0230). La '
  'ficha_administrativa lo guarda así y exige 5 a 20 letras A-Z o dígitos. Interna: nadie con JWT la llama.';

-- ----------------------------------------------------------------------------
-- 2. El CHECK de la ficha
-- ----------------------------------------------------------------------------

alter table public.ficha_administrativa drop constraint ficha_administrativa_cedula_7_u_8_digitos;
alter table public.ficha_administrativa
  add constraint ficha_administrativa_cedula_alfanumerica check (cedula ~ '^[0-9A-Z]{5,20}$');

comment on column public.ficha_administrativa.cedula is
  'El documento que la persona puso al registrarse (la cédula uruguaya, o el pasaporte o DNI de un colportor '
  'extranjero): 5 a 20 letras A-Z o dígitos, sin puntos, guiones ni espacios y en mayúsculas (0199, 0230), copiado '
  'por el servidor al crear la cuenta. Dato personal: no entra al audit_log ni baja al teléfono.';

-- ----------------------------------------------------------------------------
-- 3. El registro normaliza y rechaza
-- ----------------------------------------------------------------------------

-- Mismo cuerpo de la 0199 salvo la forma del documento y el aviso de CD005.
create or replace function public.tg_auth_usuario_nuevo()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_version text := new.raw_user_meta_data ->> 'terminos_version';
  -- «En blanco» es cualquier mezcla de espacios, tabuladores y saltos de línea: sigue sin ficha, como en la
  -- 0188. Solo los extremos: «..-» no es blanco y da CD005.
  v_cedula  text := nullif(btrim(new.raw_user_meta_data ->> 'cedula', E' \t\n\r\f\x0B'), '');
begin
  -- Antes de crear nada: una versión con forma inválida, o con la forma correcta pero que nunca se publicó,
  -- frena el registro entero.
  if v_version is not null
     and (v_version !~ '^v[1-9][0-9]{0,8}$'
          or not (v_version = any (public.terminos_versiones_publicadas()))) then
    raise exception 'La versión de los Términos y la Política de Privacidad no es una versión publicada (publicadas: %; llegó "%").',
      array_to_string(public.terminos_versiones_publicadas(), ', '), left(v_version, 40)
      using errcode = 'TC001';
  end if;

  -- El documento: 5 a 20 letras A-Z o dígitos, ya en mayúsculas y sin puntos, guiones ni espacios. El aviso no repite lo
  -- que llegó (dato personal).
  if v_cedula is not null then
    v_cedula := public.cedula_normalizada(v_cedula);
    if v_cedula !~ '^[0-9A-Z]{5,20}$' then
      raise exception 'El documento no es válido: usá solo letras y números, de 5 a 20, con o sin puntos, guiones y espacios (por ejemplo 4.812.309-2 o AB12345). Revisalo y volvé a registrarte.'
        using errcode = 'CD005';
    end if;
  end if;

  insert into public.usuario (id, email, nombre, apellido, created_by)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data ->> 'nombre', ''),
    coalesce(new.raw_user_meta_data ->> 'apellido', ''),
    new.id
  )
  on conflict (id) do nothing;

  if v_version is not null then
    insert into public.consentimiento_terminos (usuario_id, version, created_by)
    values (new.id, v_version, new.id)
    on conflict (usuario_id, version) do nothing;
  end if;

  if v_cedula is not null then
    insert into public.ficha_administrativa (usuario_id, cedula, created_by)
    values (new.id, v_cedula, new.id)
    on conflict (usuario_id) do nothing;
  end if;

  return new;
end;
$$;

comment on function public.tg_auth_usuario_nuevo() is
  'AFTER INSERT en auth.users: crea el perfil (public.usuario) con el mismo id; si el registro trae '
  'raw_user_meta_data.terminos_version (v1, v2…), la fila de consentimiento_terminos con la hora del servidor '
  '(una versión que no es una de terminos_versiones_publicadas() frena el registro con TC001, 0065); y si trae '
  'raw_user_meta_data.cedula, la ficha_administrativa con el documento en mayúsculas y sin puntos, guiones ni '
  'espacios (0188, 0199, 0230): si no quedan 5 a 20 letras o dígitos, el registro se frena con CD005. Corre solo al '
  'crear la cuenta: cambiar después los metadatos no toca la ficha.';

-- create or replace conserva los privilegios; se repite explícito, como las demás.
revoke all on function public.tg_auth_usuario_nuevo() from public, anon, authenticated;
