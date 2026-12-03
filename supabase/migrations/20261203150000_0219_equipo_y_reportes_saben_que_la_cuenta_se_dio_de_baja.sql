-- ============================================================================
-- 0219 · Equipo y Reportes saben que la cuenta de una persona inscripta se dio de baja (backend-supabase#343, HU-AUTH-013)
--        Decisión de Cristian del 03/12, «Baja e insc.»
--        (https://github.com/Colportores/backend-supabase/issues/330#issuecomment-7296815234), con sus palabras:
--        «que quede explicito "Mariana eliminó su cuenta"».
--        Decisión del orquestador del 03/12, por el mapa de decisiones: el aviso dice la verdad sobre quién dio la baja
--        (https://github.com/Colportores/docs-organizacion/pull/243#issuecomment-7386543901): la lectura trae también el origen.
--
-- ## El caso
--
-- Lucía está inscripta en la campaña de verano y elimina su cuenta desde la app (`dar_de_baja_mi_cuenta`, 0214). Su inscripción
-- sigue viva: la baja no la toca (ni su zona, ni su deuda, ni sus horas). Marta (coordinadora) abre Equipo y Reportes y tiene que
-- ver, explícito, «Lucía eliminó su cuenta» con la fecha, y quitarla ella con «Quitar de la campaña» cuando le parezca. Si la baja
-- la dio la administración (HU-ADM-004), el aviso dice «La administración dio de baja la cuenta de Lucía».
--
-- ## Qué cambia
--
-- Hasta hoy dos lecturas del panel escondían a la persona con la cuenta dada de baja (`usuario.deleted_at is not null`):
-- `colportores_de_campania` y `zonas_por_colportor`. Ahora la muestran, sin cambiar nada más (mismas filas para quien tiene la
-- cuenta viva, mismo orden, misma paginación), y las dos suman AL FINAL dos columnas:
--
--   · `cuenta_dada_de_baja_en timestamptz`  — cuándo (`usuario.deleted_at`); null si la cuenta está viva.
--   · `cuenta_dada_de_baja_origen text`     — `PROPIA` (la pidió la persona desde la app) o `ADMIN` (la dio la administración);
--                                             null si la cuenta está viva.
--
-- Equipo lee `zonas_por_colportor` (lista y ficha) y `colportores_de_campania` (inscriptos y estado). Reportes ya completa su lista de inscriptos con `zonas_por_colportor`, así que ahí le llega la misma marca: quien figura
-- en `horas_por_ciudad_y_colportor` o `ventas_por_ciudad_y_colportor` (que nunca escondieron a nadie) se cruza por `colportor_id`.
-- `acompaniamientos_por_colportor` tampoco escondía a nadie y no cambia. `becas_de_campania` (pestaña Becas) NO cambia: sigue sin
-- listar la cuenta dada de baja, porque la beca no se le asigna ni cuenta (0117/0132: «no cuenta para nadie»), y cambiar eso sería
-- una decisión de producto que no está tomada.
--
-- ## De dónde sale el origen
--
-- Es el `origen` del evento `cuenta_dada_de_baja` de `audit_log` (el mismo que escribe `dar_de_baja_mi_cuenta`: `PROPIA`). La baja
-- que da la administración todavía no existe en el servidor: cuando se haga (HU-ADM-004) tiene que dejar el mismo evento con
-- `origen: ADMIN`. El helper `origen_de_la_baja_de_la_cuenta(usuario)` mira el ÚLTIMO evento de ese tipo sobre la persona y
-- devuelve `PROPIA` solo si ese evento dice `PROPIA`; sin evento (una cuenta dada de baja a mano, por ops o por un seed) o con otro
-- origen, `ADMIN`: lo único que prueba que la persona misma la pidió es el evento de la función que ella llama, y decir «eliminó su
-- cuenta» sin esa prueba sería decir algo que no se sabe. El helper no lo ejecuta ningún rol de la API: solo lo llaman las dos
-- lecturas (SECURITY DEFINER), que ya le exigen permiso de coordinadora de la campaña o administración. Nada del evento sale
-- hacia el panel salvo estas dos palabras.
--
-- ## Lo que NO cambia
--
--   · `dar_de_baja_mi_cuenta` (0214) sigue sin tocar `campania_colportor`.
--   · `quitar_de_campania` (0192) no mira la cuenta de la persona: funciona sobre la inscripción de quien se dio de baja (lo prueba
--     supabase/tests/0219_…).
--   · `estado` de `colportores_de_campania` sigue siendo el de 0102 (SUSPENDIDA / ACTIVA / PENDIENTE_ASIGNACION): no existe un estado
--     «BAJA» y no se inventa uno acá. El panel se guía por las dos columnas nuevas.
--   · Las exportaciones de Reportes (CSV e informe PDF, HU-REP-005): si llevan o no la marca es una pregunta abierta a Cristian
--     (docs-organizacion#243, P2). Lo que cambia es que la persona con la cuenta dada de baja ahora figura en la lista de
--     inscriptos del informe (antes se escondía); la marca no se exporta.
--
-- ## Los datos
--
-- No toca ninguna fila: solo agrega una función de lectura y reemplaza dos lecturas (drop + create por el tipo de retorno; los
-- mismos permisos que antes). Forward-only; lo prueba supabase/tests/0219_…
--
-- ## Para otros repos
--
--   · front-coordinadores-web#242: Equipo y Reportes leen `cuenta_dada_de_baja_en` / `cuenta_dada_de_baja_origen` y arman el aviso
--     (`PROPIA`: «<nombre> eliminó su cuenta»; `ADMIN`: «La administración dio de baja la cuenta de <nombre>»).
--   · docs-organizacion#244: los nombres de las RPC y de las columnas, en el esquema.
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Quién dio la baja de la cuenta
-- ----------------------------------------------------------------------------

create function public.origen_de_la_baja_de_la_cuenta(p_usuario_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select case
           when u.deleted_at is null then null
           when (select a.metadata ->> 'origen'
                   from auditoria.audit_log a
                  where a.event_type = 'cuenta_dada_de_baja'
                    and a.target_user_id = u.id
                  order by a.created_at desc, a.id desc
                  limit 1) = 'PROPIA' then 'PROPIA'
           else 'ADMIN'
         end
    from public.usuario u
   where u.id = p_usuario_id;
$$;

comment on function public.origen_de_la_baja_de_la_cuenta(uuid) is
  'Helper de las lecturas del panel (0219, backend-supabase#343): quién dio de baja la cuenta de p_usuario_id. null si la cuenta '
  'está viva (o no existe); PROPIA si el último evento cuenta_dada_de_baja de audit_log sobre la persona dice origen PROPIA (lo '
  'escribe dar_de_baja_mi_cuenta, 0214); ADMIN en cualquier otro caso (la baja de la administración, HU-ADM-004, o una cuenta dada '
  'de baja sin ese evento). No lo ejecuta ningún rol de la API: lo llaman colportores_de_campania y zonas_por_colportor, '
  'que ya exigen permiso sobre la campaña.';

revoke all on function public.origen_de_la_baja_de_la_cuenta(uuid) from public, anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- colportores_de_campania
-- ----------------------------------------------------------------------------

drop function public.colportores_de_campania(uuid, integer, integer);

create function public.colportores_de_campania(p_campania_id uuid, p_limite integer default null, p_desplazamiento integer default 0)
returns table (usuario_id uuid, nombre text, apellido text, zona_id uuid, zona_nombre text,
                suspendido boolean, email text, estado text, cuenta_dada_de_baja_en timestamptz, cuenta_dada_de_baja_origen text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  perform public.exigir_lectura_de_campania(p_campania_id);

  perform public.validar_pagina_de_lista(p_limite, p_desplazamiento);

  return query
    select u.id, u.nombre, u.apellido, z.id, z.nombre, (u.suspendido_en is not null), u.email,
           public.estado_de_cuenta(u.suspendido_en,
                                   exists (select 1 from public.inscripciones_no_terminadas_de(u.id))),
           u.deleted_at, public.origen_de_la_baja_de_la_cuenta(u.id)
      from public.campania_colportor cc
      join public.usuario u on u.id = cc.usuario_id
      left join public.zona z on z.id = cc.zona_id and z.deleted_at is null
     where cc.campania_id = p_campania_id
       and cc.deleted_at is null
     order by u.apellido, u.nombre, u.id
     limit p_limite offset p_desplazamiento;
end;
$$;

comment on function public.colportores_de_campania(uuid, integer, integer) is
  'HU-CAM-004/006: inscriptos vivos de p_campania_id con su zona actual, email y estado de la '
  'cuenta (0015; desde 0102, ACTIVA con una inscripción en una campaña que no terminó). Se lee con el '
  'criterio del mapa (0033): una campaña por empezar contesta con quienes se sumaron antes del inicio. '
  'Errores: 42501 sin permiso; CZ001 inexistente; CZ011 terminada.'
  ' Paginación opcional (0196, #290): p_limite (de 1 a 1000; null = todas, como antes) y p_desplazamiento (desde 0, por defecto); el orden es fijo y único, así que páginas seguidas no repiten ni saltean filas. Sin parámetros devuelve lo mismo que antes, pero PostgREST corta en 1000 filas (max_rows): una lista que pueda pasar de ahí se pide por páginas, hasta que una venga con menos filas que p_limite. Un p_limite o un p_desplazamiento fuera de rango es 22023.'
  ' Cuenta dada de baja (0219, #343): la persona inscripta cuya cuenta se dio de baja SIGUE en la lista (la inscripción no se toca); cuenta_dada_de_baja_en es cuándo (usuario.deleted_at, null si la cuenta está viva) y cuenta_dada_de_baja_origen quién la dio: PROPIA (la pidió la persona desde la app) o ADMIN (la administración, HU-ADM-004); null si la cuenta está viva.';

revoke all on function public.colportores_de_campania(uuid, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.colportores_de_campania(uuid, integer, integer) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- zonas_por_colportor
-- ----------------------------------------------------------------------------

drop function public.zonas_por_colportor(uuid, integer, integer);

create function public.zonas_por_colportor(p_campania_id uuid, p_limite integer default null, p_desplazamiento integer default 0)
returns table (colportor_id uuid, nombre text, apellido text, ciudad_id uuid, ciudad_nombre text,
               zona_id uuid, zona_nombre text, zona_desde date, zona_desde_inicial boolean,
               zonas_anteriores jsonb, casas_registradas integer, cuenta_dada_de_baja_en timestamptz, cuenta_dada_de_baja_origen text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_motivo text;
begin
  -- El permiso, antes de mirar nada más. Una campaña terminada se lee; una por empezar, también.
  v_motivo := public.motivo_mapa_de_campania(p_campania_id);
  if v_motivo = 'SIN_PERMISO' then
    raise exception 'Solo el coordinador de la campaña o un administrador puede ver las zonas de su equipo. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_motivo is distinct from 'CAMPANIA_TERMINADA' then
    perform public.lanzar_motivo_mapa(v_motivo);
  end if;

  perform public.validar_pagina_de_lista(p_limite, p_desplazamiento);

  return query
    select i.usuario_id,
           usr.nombre,
           usr.apellido,
           ci.ciudad_id,
           ciu.nombre,
           z.id,
           z.nombre,
           public.hoy_montevideo(actual.desde),
           actual.inicial,
           coalesce((select jsonb_agg(jsonb_build_object(
                               'zona_id', zz.id,
                               'nombre', zz.nombre,
                               'ciudad_id', cia.ciudad_id,
                               'ciudad_nombre', ciua.nombre,
                               'desde', public.hoy_montevideo(h.desde),
                               'hasta', public.hoy_montevideo(h.hasta),
                               'inicial', h.inicial,
                               'eliminada', zz.deleted_at is not null)
                             order by h.desde, h.id)
                       from public.campania_colportor_zona_historial h
                       join public.zona zz on zz.id = h.zona_id
                       left join public.campania_ciudad cia on cia.id = zz.campania_ciudad_id
                       left join public.ciudad ciua on ciua.id = cia.ciudad_id
                      where h.campania_colportor_id = i.id
                        and h.hasta is not null
                        and h.deleted_at is null),
                    '[]'::jsonb),
           (select count(*)::integer
              from public.ubicacion ub
             where ub.created_by = i.usuario_id
               and ub.deleted_at is null
               and ub.created_at >= i.created_at
               and public.hoy_montevideo(ub.created_at) <= coalesce(camp.fecha_fin, 'infinity'::date)
               and exists (select 1
                             from public.campania_ciudad cx
                            where cx.campania_id = p_campania_id
                              and cx.ciudad_id = ub.ciudad_id
                              and cx.deleted_at is null)),
           usr.deleted_at,
           public.origen_de_la_baja_de_la_cuenta(i.usuario_id)
      from public.campania_colportor i
      join public.campania camp on camp.id = i.campania_id
      join public.usuario usr on usr.id = i.usuario_id
      -- La zona de hoy, y su ciudad (decisión del 21/10, «Ciudad colp.»); sin zona, todo null.
      left join public.zona z on z.id = i.zona_id and z.deleted_at is null
      left join public.campania_ciudad ci on ci.id = z.campania_ciudad_id and ci.deleted_at is null
      left join public.ciudad ciu on ciu.id = ci.ciudad_id
      -- El tramo abierto de esa zona (a lo sumo uno por inscripción: índice único parcial de 0022).
      left join lateral (select h.desde, h.inicial
                           from public.campania_colportor_zona_historial h
                          where h.campania_colportor_id = i.id
                            and h.zona_id = z.id
                            and h.hasta is null
                            and h.deleted_at is null
                          limit 1) actual on true
     where i.campania_id = p_campania_id
       and i.deleted_at is null
     order by usr.apellido, usr.nombre, i.usuario_id
     limit p_limite offset p_desplazamiento;
end;
$$;

comment on function public.zonas_por_colportor(uuid, integer, integer) is
  'Vista 33 «Equipo», HU-CAM-006 (0047 y 0062, backend-supabase#98): por inscripto vivo de la campaña, su '
  'zona de hoy (con la ciudad y desde qué día; zona_desde_inicial = el día es una cota, no la '
  'asignación real) y sus zonas_anteriores con las fechas (jsonb [{zona_id, nombre, ciudad_id, '
  'ciudad_nombre, desde, hasta, inicial, eliminada}], del más viejo al más nuevo; día de Montevideo). '
  'Sale del historial de la 0022. casas_registradas: ubicaciones vivas que creó el colportor en las '
  'ciudades vivas de la campaña desde que se inscribió y hasta el último día de la campaña, sin mirar '
  'la zona (las de una zona anterior siguen contando). Una campaña por empezar o terminada se lee. Errores: 42501 sin permiso; CZ001 '
  'campaña inexistente. Sin email ni clientes.'
  ' Paginación opcional (0196, #290): p_limite (de 1 a 1000; null = todas, como antes) y p_desplazamiento (desde 0, por defecto); el orden es fijo y único, así que páginas seguidas no repiten ni saltean filas. Sin parámetros devuelve lo mismo que antes, pero PostgREST corta en 1000 filas (max_rows): una lista que pueda pasar de ahí se pide por páginas, hasta que una venga con menos filas que p_limite. Un p_limite o un p_desplazamiento fuera de rango es 22023.'
  ' Cuenta dada de baja (0219, #343): la persona inscripta cuya cuenta se dio de baja SIGUE en la lista (la inscripción no se toca); cuenta_dada_de_baja_en es cuándo (usuario.deleted_at, null si la cuenta está viva) y cuenta_dada_de_baja_origen quién la dio: PROPIA (la pidió la persona desde la app) o ADMIN (la administración, HU-ADM-004); null si la cuenta está viva.';

revoke all on function public.zonas_por_colportor(uuid, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.zonas_por_colportor(uuid, integer, integer) to authenticated;
