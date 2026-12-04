-- ============================================================================
-- 0214 · La persona da de baja su propia cuenta (backend-supabase#330, HU-AUTH-013, ADR-005)
--        Decisiones de Cristian del 30/11: «Eliminar cta.»
--        (https://github.com/Colportores/front-colportores-mobile/pull/782#issuecomment-7291588096), «Baja susp.» y «Baja coord.»
--        (https://github.com/Colportores/docs-organizacion/pull/226#issuecomment-7294387691)
--
-- ## El caso
--
-- Lucía (colportora) quiere dejar de usar el sistema. Abre Configuración → «Eliminar mi cuenta» (Apple exige poder iniciar la
-- eliminación desde la app, regla 5.1.1(v)). La app sube lo que tenga pendiente y, con conexión, llama a esta función. El
-- servidor da de baja la cuenta (soft delete, ADR-005) y cierra sus sesiones; recién entonces la app borra el teléfono y cierra
-- la sesión. Si el servidor la rechaza, el teléfono queda como estaba.
--
-- ## Qué hace `dar_de_baja_mi_cuenta(p_operaciones_sin_subir integer)`
--
--   · Solo sobre la cuenta de quien llama (sale de `auth.uid()`): no hay forma de pedirla para otra persona.
--   · `p_operaciones_sin_subir` es lo que el teléfono AVISA que tiene sin subir (operaciones de la `sync_queue` pendientes,
--     en vuelo, en espera o rechazadas, y fotos de tickets sin subir). Es obligatorio (sin valor por defecto) para que la app
--     no pueda olvidarse de decirlo: `null` o un número negativo es `22023`; más de 0 es `BA001`. Nunca se pierde una venta.
--   · La baja es la de ADR-005: `usuario.deleted_at = now()`. Nada se borra: nombre, apellido, correo e historial quedan como
--     estaban. Se limpia `fcm_token` (deja de recibir avisos), igual que la baja administrativa (HU-ADM-004).
--   · Se cierran sus sesiones (`auth.sessions` y `auth.refresh_tokens`) y la cuenta de acceso queda bloqueada
--     (`auth.users.banned_until`), para que no pueda volver a entrar mientras la baja no se revierta. La sesión que ya tenga un
--     access token sigue valiendo hasta que venza (1 h por config), pero `tiene_rol()` ya la deja sin ningún rol (0143).
--   · Deja el evento `cuenta_dada_de_baja` (`origen: PROPIA`) en `audit_log`, con el detalle sin datos personales.
--   · Una cuenta SUSPENDIDA también puede darse de baja: la baja pisa la suspensión (decisión «Baja susp.»). La función es
--     SECURITY DEFINER y no pide ningún rol, así que la cuenta suspendida no gana ningún otro permiso; `suspendido_en` queda
--     como estaba, para que la reactivación (HU-ADM-004) la devuelva a su estado de antes.
--   · Un COORDINADOR solo puede si no coordina ninguna campaña que no terminó (decisión «Baja coord.»): `BA002`, «pedíselo a
--     la administración». «No terminó» es lo de `motivo_mapa_de_campania`: campaña sin dar de baja con `fecha_fin` nula o
--     de hoy en adelante (en Montevideo); las que ya terminaron no cuentan, y una por empezar sí.
--   · Repetirla es idempotente: sobre una cuenta que ya está dada de baja devuelve `ya_estaba = true` sin tocar nada ni dejar
--     otro evento. Sirve para el caso borde de la HU (el servidor dio la baja y el teléfono no llegó a borrarse): la app
--     reintenta, se entera de que la baja está confirmada y termina de borrar. El aviso del teléfono se mira igual: con
--     operaciones sin subir (un segundo teléfono) es `BA001` también sobre una cuenta ya de baja, y nunca `ok`.
--
-- ## Códigos
--
--   · `42501` sin sesión o sin perfil.
--   · `22023` el aviso de operaciones sin subir es nulo o negativo.
--   · `BA001` el teléfono tiene operaciones sin subir.
--   · `BA002` coordina una campaña que no terminó: se la pide a la administración.
--   · `BA003` es administrador (pendiente de Cristian, P2 del archivo de pendientes): se la pide a otro administrador, como dice
--     HU-ADM-004 («No podés darte de baja a vos mismo. Requiere acción de otro Admin.»).
--
-- ## Lo que NO cambia
--
--   · La baja administrativa (HU-ADM-004) no existe todavía en el servidor: esta es su primera pieza, y la reactivación tendrá
--     que devolver también `auth.users.banned_until` a null.
--   · Las inscripciones vivas, las jornadas y las ventas de la persona no se tocan (ADR-005: histórico intacto). Qué pasa con la
--     inscripción vigente de quien se da de baja es una pendiente (P3).
--   · `terminos_version_vigente` NO sube a 2 acá: la decisión «Términos v2» lo condiciona a que salga front-colportores-mobile#791
--     y esté publicada la v2 (Colportores/terminos#1), y ninguna de las dos está lista.
--
-- ## Los datos
--
-- No toca ninguna fila existente: solo agrega una función. Forward-only; lo prueba supabase/tests/0214_…
-- Los dos DELETE que el revisor de deploy marca están DENTRO de la función (se ejecutan solo cuando alguien pide su baja) y
-- borran únicamente las sesiones y los refresh tokens de esa persona en `auth`; ningún dato de negocio.
--
-- deploy: destructiva aprobada: la migración solo crea una función; sus DELETE (auth.sessions y auth.refresh_tokens de quien pide su baja) cierran sesiones y no borran datos de negocio
--
-- ## Para otros repos
--
--   · front-colportores-mobile#791: sube lo pendiente, cuenta lo que queda sin subir (`sync_queue` + fotos), llama
--     `rpc('dar_de_baja_mi_cuenta', {p_operaciones_sin_subir: n})` y, con `baja_en` devuelto (también si `ya_estaba`), borra el
--     teléfono y cierra la sesión. Mensajes de error en el campo `message` (ya dicen qué pasó y qué hacer); el código en `code`.
--   · docs-organizacion: contrato (superficie de RPC), esquema (eventos de audit_log) y HU-AUTH-013; el texto va en el PR.
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

create function public.dar_de_baja_mi_cuenta(p_operaciones_sin_subir integer)
returns table (baja_en timestamptz, ya_estaba boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_yo         uuid := auth.uid();
  v_usuario    public.usuario;
  v_sesiones   integer := 0;
  v_n          integer;
  v_baja_en    timestamptz;
begin
  if v_yo is null then
    raise exception 'Entrá con tu cuenta para eliminarla.'
      using errcode = 'insufficient_privilege';
  end if;

  -- El candado de la fila: el doble toque y dos dispositivos se serializan acá (el segundo ve la baja ya dada).
  select * into v_usuario from public.usuario u where u.id = v_yo for update;
  if not found then
    raise exception 'Tu cuenta no tiene perfil: no hay nada que eliminar.'
      using errcode = 'insufficient_privilege';
  end if;

  -- El aviso del teléfono se mira siempre, también si la cuenta ya está de baja (otro teléfono con ventas sin subir no borra nada).
  if p_operaciones_sin_subir is null or p_operaciones_sin_subir < 0 then
    raise exception 'Avisá cuántas operaciones tiene el teléfono sin subir (0 si no tiene ninguna) para eliminar la cuenta.'
      using errcode = 'invalid_parameter_value';
  end if;

  -- Ya dada de baja (por ella o por la administración): no se toca nada. Con el teléfono al día, la app puede terminar de borrar;
  -- con operaciones sin subir, BA001 como siempre: nunca se borra un teléfono con ventas que el servidor no tiene.
  if v_usuario.deleted_at is not null then
    if p_operaciones_sin_subir > 0 then
      raise exception 'Tenés % sin subir y tu cuenta ya está dada de baja: no se puede sincronizar con ella. Pedile ayuda a la administración antes de borrar el teléfono.',
        case when p_operaciones_sin_subir = 1 then '1 operación' else p_operaciones_sin_subir || ' operaciones' end
        using errcode = 'BA001';
    end if;
    return query select v_usuario.deleted_at, true;
    return;
  end if;

  -- Una cuenta de administración se da de baja por otro administrador (HU-ADM-004).
  if exists (select 1
               from public.usuario_rol ur
               join public.rol r on r.id = ur.rol_id
              where ur.usuario_id = v_yo
                and r.codigo = 'ADMIN'
                and ur.deleted_at is null
                and r.deleted_at is null
                and (ur.valido_desde is null or ur.valido_desde <= now())
                and (ur.valido_hasta is null or ur.valido_hasta > now())) then
    raise exception 'Una cuenta de administración no se elimina sola. Pedile a otro administrador que la dé de baja.'
      using errcode = 'BA003';
  end if;

  -- Un coordinador de una campaña que no terminó se la pide a la administración.
  if exists (select 1
               from public.campania_coordinador cc
               join public.campania c on c.id = cc.campania_id
              where cc.usuario_id = v_yo
                and cc.deleted_at is null
                and c.deleted_at is null
                and (c.fecha_fin is null or c.fecha_fin >= public.hoy_montevideo())) then
    raise exception 'Todavía coordinás una campaña que no terminó, así que no podés eliminar tu cuenta desde la app. Pedile a la administración que la dé de baja.'
      using errcode = 'BA002';
  end if;

  -- Nunca se pierde una venta: lo que el teléfono tenga sin subir se sube antes de la baja.
  if p_operaciones_sin_subir > 0 then
    raise exception 'Tenés % sin subir. Sincronizalas antes de eliminar tu cuenta; si alguna quedó rechazada, corregila desde el estado de sincronización.',
      case when p_operaciones_sin_subir = 1 then '1 operación' else p_operaciones_sin_subir || ' operaciones' end
      using errcode = 'BA001';
  end if;

  -- La baja de ADR-005: soft delete; nombre, apellido, correo e historial quedan como estaban.
  update public.usuario u
     set deleted_at = now(),
         fcm_token  = null
   where u.id = v_yo
  returning u.deleted_at into v_baja_en;

  -- Las sesiones: `auth.sessions` (borrarlas arrastra sus refresh tokens) y los refresh tokens sueltos de las bases de
  -- Supabase que todavía no tienen `sessions`. Dinámico porque el esquema `auth` cambia con la versión de GoTrue.
  if to_regclass('auth.sessions') is not null then
    execute 'delete from auth.sessions where user_id = $1' using v_yo;
    get diagnostics v_n = row_count;
    v_sesiones := v_sesiones + v_n;
  end if;
  if to_regclass('auth.refresh_tokens') is not null then
    execute 'delete from auth.refresh_tokens where user_id::text = $1' using v_yo::text;
  end if;

  -- Que no pueda volver a entrar con la cuenta mientras la baja no se revierta. La base local de desarrollo no trae la
  -- columna `banned_until`: ahí no hay nada que bloquear (mismo criterio que supabase/ops/retirar-demo-argentina.sql).
  if exists (select 1 from information_schema.columns
              where table_schema = 'auth' and table_name = 'users' and column_name = 'banned_until') then
    execute 'update auth.users set banned_until = $2 where id = $1' using v_yo, timestamptz '2999-12-31 00:00:00+00';
  end if;

  perform auditoria.registrar('cuenta_dada_de_baja', 'usuario', v_yo, v_yo,
                              jsonb_build_object('origen', 'PROPIA',
                                                 'tenia_suspension', v_usuario.suspendido_en is not null,
                                                 'sesiones_cerradas', v_sesiones));

  return query select v_baja_en, false;
end;
$$;

comment on function public.dar_de_baja_mi_cuenta(integer) is
  'HU-AUTH-013 (0214, backend-supabase#330): la persona autenticada da de baja su PROPIA cuenta (ADR-005): usuario.deleted_at = '
  'now() (soft delete: nombre, correo e historial quedan), fcm_token limpio, sesiones cerradas (auth.sessions y refresh tokens) y '
  'acceso bloqueado (auth.users.banned_until, si la base la trae); evento cuenta_dada_de_baja (origen PROPIA) en audit_log. '
  'p_operaciones_sin_subir es lo que el teléfono avisa que tiene sin subir (obligatorio: null o negativo = 22023; más de 0 = '
  'BA001). También la puede pedir una cuenta suspendida (la baja pisa la suspensión, sin darle otro permiso). Rechaza con BA002 al '
  'coordinador de una campaña que no terminó y con BA003 al administrador (que lo pide a otro). Idempotente: sobre una cuenta ya '
  'dada de baja devuelve ya_estaba = true sin tocar nada (si el teléfono avisa operaciones sin subir, BA001 igual). Devuelve baja_en (la hora del servidor) y ya_estaba. Errores: 42501 sin '
  'sesión o sin perfil; 22023; BA001; BA002; BA003.';

revoke all on function public.dar_de_baja_mi_cuenta(integer) from public, anon, authenticated, service_role;
grant execute on function public.dar_de_baja_mi_cuenta(integer) to authenticated;
