-- 0227 · Beca: los libros que faltan se calculan al consultar, con el combo Pamplona a precio de compra
--        (backend-supabase#369; pedido de Cristian del 08/12, vía colportores-produccion)
--
-- ## Por qué
--
-- En el PDF de bonificaciones 2026-27 la cantidad de «libros» de cada beca es el TOTAL ÷ $2.640, el combo Pamplona
-- a precio de COMPRA (Pamplona 2150 + Revista 190 + Deseado 300). Coincide en las 34 carreras (Teología:
-- 418.469,90 ÷ 2640 = 158,5 → 159). Hasta ahora la base guardaba esos libros (`meta_beca.meta_media/meta_completa`,
-- copiados a `campania_colportor.meta_libros`) y el avance en libros contaba cada componente del combo
-- (`libros_bonificables_de_la_campania`: 3 por combo), así que el avance en libros no coincidía con el del monto.
-- Pedido textual: «cada vez que se consulte que sea dinámico, que no sea algo guardado en la base de datos […] Lo
-- único que va a estar guardado como una variable general va a ser el valor del combo de Pamplona».
--
-- ## Qué hace
--
--   1. `parametro_global` suma la clave `valor_combo_beca`: el valor del combo de referencia en CENTAVOS, 264000
--      ($2.640) de arranque. Es el ÚNICO dato guardado (opción (a) del issue: un parámetro y no un puntero a la
--      colección «Combo Pamplona», que guarda el precio de VENTA $4.980, no el de compra). Baja al teléfono con el pull
--      de `parametro_global`, así que el móvil hace la misma cuenta sin red. Se cambia por el SQL Editor y cada cambio
--      queda en audit_log (0110), como `dias_antiguedad_precios`.
--   2. `libros_del_monto_de_beca(p_monto bigint)` (interna): ROUND(monto ÷ valor_combo_beca), al entero más
--      cercano con la mitad para arriba; 0 si el monto es 0 o negativo; null si no hay monto o no hay parámetro. Es
--      el redondeo del PDF de bonificaciones: da la meta de las 68 metas (34 carreras × media/completa) cargadas en
--      producción el 08/12 (Teología media: 20.923.495 ÷ 264.000 = 79,26 → 79; completa: 158,5 → 159). El techo daba 1
--      libro más en 37 de las 68.
--   3. `becas_de_campania(...)` (Becas del panel): `meta_libros` pasa a ser ROUND(meta_monto_ces ÷ combo) y suma al final
--      `libros_faltantes` = ROUND((meta_monto_ces − compra_ces) ÷ combo) con piso 1 mientras la compra no alcance la
--      meta (nunca «faltan 0» sin haberla alcanzado: sin compras, faltantes = meta), 0 si ya la alcanzó, null sin beca.
--      La beca la sigue decidiendo el MONTO (`compra_ces >= meta_monto_ces`, 0149).
--   4. `carreras_de_beca(...)`: `meta_media` y `meta_completa` salen de `meta_*_monto ÷ combo` (mismas columnas).
--   5. `meta_beca.meta_media` y `meta_completa` dejan de ser NOT NULL y dejan de usarse para mostrar y para los
--      faltantes: lo que ya está cargado se conserva, no se borra ni se cambia ningún dato (forward-only), y producción
--      puede seguir cargándolas con los números del PDF o dejarlas en null. `asignar_beca()` y `tg_usuario_carrera_recalcula_metas()` siguen copiando a la
--      inscripción `campania_colportor.meta_libros` (la que baja por el sync y lee el tablero), pero si `meta_beca`
--      no trae los libros, los derivan del monto: el número cargado es solo un respaldo de esa copia.
--
-- ## Qué no hace
--
--   · No toca datos: las inscripciones ya asignadas conservan su `meta_libros` copiada (la RPC de Becas ya no la lee: la
--     calcula). Los libros bonificables vendidos (`libros_bonificables`, por componente) siguen como estaban.
--   · No cambia el tablero de Inicio (0220/0224: `meta_libros` y `avance_libros` por ciudad) ni Reportes: siguen con la
--     meta copiada y los libros por componente. Pendiente de alcance en pendientes/.
--   · No hace nada con la colección «Combo Pamplona» (precio de venta).

-- ----------------------------------------------------------------------------
-- 1. El valor del combo de referencia
-- ----------------------------------------------------------------------------

alter table public.parametro_global drop constraint parametro_global_clave_valor_check;
alter table public.parametro_global
  add constraint parametro_global_clave_valor_check
  check ((clave = 'dias_antiguedad_precios' and valor >= 1)
      or (clave = 'terminos_version_vigente' and valor between 1 and 999999999)
      or (clave = 'valor_combo_beca' and valor >= 1));

comment on table public.parametro_global is
  'Parámetros de toda la aplicación que cambia Administración (0070, decisión de Cristian del 23/10, HU-CAT-006). Una fila por '
  'clave, valor entero. Hoy: dias_antiguedad_precios (15 por defecto), los días desde que el colportor bajó los precios a '
  'partir de los cuales el aviso se pone fuerte y le pide conectarse; terminos_version_vigente (0182), el número de la '
  'versión vigente de los Términos y la Política de Privacidad (1 = v1); y valor_combo_beca (0227, #369), el valor en '
  'centavos del combo Pamplona a precio de COMPRA (264000 = $2.640) con el que se calculan los libros de una beca. Baja por '
  'el pull; lo lee todo usuario autenticado; lo escribe solo el servidor y cada cambio queda en audit_log (0110, '
  'backend-supabase#152).';
comment on column public.parametro_global.clave is
  'Nombre del parámetro. Hoy dias_antiguedad_precios, terminos_version_vigente y valor_combo_beca.';
comment on column public.parametro_global.valor is
  'Valor entero. dias_antiguedad_precios: días, 1 o más (sin tope). terminos_version_vigente: el número de la versión (1 = '
  'v1), una de terminos_versiones_publicadas(). valor_combo_beca: centavos, 1 o más (264000 = $2.640).';

-- La siembra, como la de 0070/0182: el valor de referencia no es un cambio de nadie, así que no deja un registro en
-- audit_log (0110: cada cambio posterior sí).
alter table public.parametro_global disable trigger parametro_global_auditar_cambio;
insert into public.parametro_global (clave, valor) values ('valor_combo_beca', 264000);
alter table public.parametro_global enable trigger parametro_global_auditar_cambio;

-- ----------------------------------------------------------------------------
-- 2. Monto → libros
-- ----------------------------------------------------------------------------

create function public.libros_del_monto_de_beca(p_monto bigint)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case when p_monto is null or g.valor is null then null
              else round(greatest(p_monto, 0)::numeric / g.valor)::integer
         end
    from (select (select pg.valor
                    from public.parametro_global pg
                   where pg.clave = 'valor_combo_beca' and pg.deleted_at is null) as valor) g;
$$;

comment on function public.libros_del_monto_de_beca(bigint) is
  '(0227, backend-supabase#369) Los libros que equivalen a p_monto (centavos): ROUND(p_monto ÷ parametro_global.'
  'valor_combo_beca), el combo Pamplona a precio de compra, al entero más cercano con la mitad para arriba (el redondeo '
  'del PDF de bonificaciones). 0 si el monto es 0 o negativo; null si p_monto es null o '
  'el parámetro no está. Se calcula al consultar, nunca se guarda. Interna.';

revoke all on function public.libros_del_monto_de_beca(bigint) from public, anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 3. Las metas en libros de meta_beca ya no se leen ni se exigen
-- ----------------------------------------------------------------------------

alter table public.meta_beca alter column meta_media drop not null;
alter table public.meta_beca alter column meta_completa drop not null;

comment on column public.meta_beca.meta_media is
  'Obsoleta desde 0227 (#369): ya no se usa para mostrar ni para los libros que faltan; los de la media beca salen de '
  'meta_media_monto ÷ parametro_global.valor_combo_beca (libros_del_monto_de_beca). Puede ir null; lo ya cargado se '
  'conserva y solo sirve de respaldo de la copia en campania_colportor.meta_libros.';
comment on column public.meta_beca.meta_completa is
  'Obsoleta desde 0227 (#369): ya no se usa para mostrar ni para los libros que faltan; los de la beca completa salen '
  'de meta_completa_monto ÷ parametro_global.valor_combo_beca (libros_del_monto_de_beca). Puede ir null; lo ya cargado '
  'se conserva y solo sirve de respaldo de la copia en campania_colportor.meta_libros.';

-- ----------------------------------------------------------------------------
-- 4. asignar_beca y la corrección de carrera: sin libros cargados en meta_beca, los derivan del monto
-- ----------------------------------------------------------------------------

create or replace function public.asignar_beca(p_campania_id uuid, p_usuarios uuid[], p_tipo text)
returns table (usuario_id uuid, tipo_beca text, meta_libros integer, meta_monto_ces bigint, cambio boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_ids            uuid[];
  v_cambiaron      uuid[];
  v_tipo_campania  text;
  v_inscriptos     integer;
  v_sin_carrera    integer;
  v_sin_meta       integer;
begin
  perform public.exigir_coordinador_de_campania_para_beca(p_campania_id);

  if p_tipo is not null and p_tipo not in ('MEDIA', 'COMPLETA') then
    raise exception 'El tipo de beca puede ser media, completa o sin beca.' using errcode = 'invalid_parameter_value';
  end if;

  -- «Beca perman.» (27/10): en una campaña permanente no hay becas. Antes de mirar la carrera o la meta de
  -- cada colportor: ahí no hay meta posible y el aviso tiene que ser este.
  select c.tipo into v_tipo_campania from public.campania c where c.id = p_campania_id;
  if p_tipo is not null and v_tipo_campania = 'PERMANENTE' then
    raise exception 'En una campaña permanente no hay becas.' using errcode = 'BC006';
  end if;

  select coalesce(array_agg(distinct x order by x), array[]::uuid[]) into v_ids
    from unnest(p_usuarios) as x
   where x is not null;
  if cardinality(v_ids) = 0 then
    raise exception 'Elegí al menos un colportor para asignarle la beca.' using errcode = 'invalid_parameter_value';
  end if;

  -- Las inscripciones vivas, con candado y en orden de usuario: dos asignaciones a la vez se serializan.
  perform 1 from public.campania_colportor cc
   where cc.campania_id = p_campania_id and cc.usuario_id = any (v_ids) and cc.deleted_at is null
   order by cc.usuario_id
     for update;
  select count(*) into v_inscriptos
    from public.campania_colportor cc
    join public.usuario u on u.id = cc.usuario_id and u.deleted_at is null
   where cc.campania_id = p_campania_id and cc.usuario_id = any (v_ids) and cc.deleted_at is null;
  if v_inscriptos <> cardinality(v_ids) then
    raise exception 'Alguno de los colportores no está en esta campaña. Recargá Equipo y volvé a intentar.'
      using errcode = 'CZ003';
  end if;

  if p_tipo is not null then
    select count(*) filter (where u.carrera_id is null),
           count(*) filter (where u.carrera_id is not null and mb.id is null)
      into v_sin_carrera, v_sin_meta
      from public.usuario u
      left join public.meta_beca mb
             on mb.carrera_id = u.carrera_id and mb.tipo_campania = v_tipo_campania and mb.deleted_at is null
     where u.id = any (v_ids);

    if v_sin_carrera > 0 then
      raise exception 'Falta elegir la carrera de % colportor(es). Elegila en Becas y volvé a asignar la beca.', v_sin_carrera
        using errcode = 'BC003';
    end if;
    if v_sin_meta > 0 then
      raise exception 'Falta configurar la meta de esta carrera. Avisale al administrador para que la cargue y volvé a asignar la beca.'
        using errcode = 'BC004';
    end if;
  end if;

  -- Solo se toca lo que cambia: sin escritura de más, sin sync_version que sube por nada.
  with cambiadas as (
  update public.campania_colportor cc
     set tipo_beca      = p_tipo,
         meta_libros    = case p_tipo when 'MEDIA' then coalesce(mb.meta_media, public.libros_del_monto_de_beca(mb.meta_media_monto))
                                      when 'COMPLETA' then coalesce(mb.meta_completa, public.libros_del_monto_de_beca(mb.meta_completa_monto)) end,
         meta_monto_ces = case p_tipo when 'MEDIA' then mb.meta_media_monto
                                      when 'COMPLETA' then mb.meta_completa_monto end
    from public.usuario u
    left join public.meta_beca mb
           on mb.carrera_id = u.carrera_id and mb.tipo_campania = v_tipo_campania and mb.deleted_at is null
   where cc.campania_id = p_campania_id and cc.usuario_id = any (v_ids) and cc.deleted_at is null
     and u.id = cc.usuario_id
     and (cc.tipo_beca is distinct from p_tipo
          or cc.meta_libros is distinct from case p_tipo when 'MEDIA' then coalesce(mb.meta_media, public.libros_del_monto_de_beca(mb.meta_media_monto))
                                                         when 'COMPLETA' then coalesce(mb.meta_completa, public.libros_del_monto_de_beca(mb.meta_completa_monto)) end
          or cc.meta_monto_ces is distinct from case p_tipo when 'MEDIA' then mb.meta_media_monto
                                                            when 'COMPLETA' then mb.meta_completa_monto end)
  returning cc.usuario_id
  )
  select coalesce(array_agg(x.usuario_id), array[]::uuid[]) into v_cambiaron from cambiadas x;

  -- Lo que quedó, con una marca por los que cambiaron en esta llamada.
  return query
    select cc.usuario_id, cc.tipo_beca, cc.meta_libros, cc.meta_monto_ces,
           (cc.usuario_id = any (v_cambiaron))
      from public.campania_colportor cc
     where cc.campania_id = p_campania_id and cc.usuario_id = any (v_ids) and cc.deleted_at is null
     order by cc.usuario_id;
end;
$$;

comment on function public.asignar_beca(uuid, uuid[], text) is
  'Vista 33, HU-BEC-006 (0117, backend-supabase#112; 0132, #202; 0227, #369): el coordinador de la campaña (o un ADMIN) '
  'asigna MEDIA, COMPLETA o sin beca (null) a uno o varios colportores inscriptos, todo o nada. Copia en la inscripción '
  'las metas de la carrera del colportor y del tipo de la campaña: meta_monto_ces (centavos, de meta_beca) y '
  'meta_libros (el cargado en meta_beca o, desde 0227, si no está, el monto ÷ el combo de referencia); sin beca las '
  'deja en null. En una campaña PERMANENTE solo se puede «sin beca» (BC006). Idempotente: lo que no cambia no se toca '
  '(cambio = false). Queda en audit_log. Errores: 42501 sin permiso; CZ001 campaña inexistente; BC001 campaña '
  'terminada; 22023 tipo o lista inválidos; BC006 campaña permanente; CZ003 alguno no está en la campaña; BC003 a '
  'alguno le falta la carrera; BC004 la carrera no tiene meta cargada.';

create or replace function public.tg_usuario_carrera_recalcula_metas()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_sin_meta integer;
  v_antes    text;
  r          record;
begin
  -- Las inscripciones vivas con beca, en campañas que no terminaron, con candado y en orden de id: una
  -- asignación del coordinador al mismo tiempo se serializa con la corrección.
  perform 1
    from public.campania_colportor cc
    join public.campania c on c.id = cc.campania_id
   where cc.usuario_id = new.id and cc.deleted_at is null and cc.tipo_beca is not null
     and c.deleted_at is null and c.tipo in ('VERANO', 'INVIERNO')
     and (c.fecha_fin is null or c.fecha_fin >= public.hoy_montevideo())
   order by cc.id
     for update of cc;

  -- Sin la meta de la carrera nueva para alguna de ellas, no se corrige: ante la duda se bloquea.
  select count(*) into v_sin_meta
    from public.campania_colportor cc
    join public.campania c on c.id = cc.campania_id
    left join public.meta_beca mb
           on mb.carrera_id = new.carrera_id and mb.tipo_campania = c.tipo and mb.deleted_at is null
   where cc.usuario_id = new.id and cc.deleted_at is null and cc.tipo_beca is not null
     and c.deleted_at is null and c.tipo in ('VERANO', 'INVIERNO')
     and (c.fecha_fin is null or c.fecha_fin >= public.hoy_montevideo())
     and mb.id is null;
  if v_sin_meta > 0 then
    -- El coordinador que elige la carrera no la carga: el aviso es el de asignar_beca() y lo manda al ADMIN.
    if auth.uid() is not null and not public.tiene_rol('ADMIN') then
      raise exception 'Falta configurar la meta de esta carrera. Avisale al administrador para que la cargue y volvé a asignar la beca.'
        using errcode = 'BC004';
    end if;
    raise exception 'La carrera nueva no tiene la meta cargada para la campaña de este colportor. Cargala primero y volvé a corregir la carrera.'
      using errcode = 'BC004';
  end if;

  -- El guard de la beca (0117/0120) deja pasar este cambio aunque lo dispare un coordinador de otra campaña.
  v_antes := current_setting('colportores.recalculo_de_metas', true);
  perform set_config('colportores.recalculo_de_metas', 'on', true);

  -- Solo se toca lo que cambia; por cada inscripción cambiada queda el evento que dice por qué.
  for r in
    with objetivo as (
      select cc.id, cc.campania_id, cc.tipo_beca,
             cc.meta_libros as libros_antes, cc.meta_monto_ces as monto_antes,
             case cc.tipo_beca when 'MEDIA' then coalesce(mb.meta_media, public.libros_del_monto_de_beca(mb.meta_media_monto)) else coalesce(mb.meta_completa, public.libros_del_monto_de_beca(mb.meta_completa_monto)) end as libros,
             case cc.tipo_beca when 'MEDIA' then mb.meta_media_monto else mb.meta_completa_monto end as monto
        from public.campania_colportor cc
        join public.campania c on c.id = cc.campania_id
        join public.meta_beca mb
          on mb.carrera_id = new.carrera_id and mb.tipo_campania = c.tipo and mb.deleted_at is null
       where cc.usuario_id = new.id and cc.deleted_at is null and cc.tipo_beca is not null
         and c.deleted_at is null and c.tipo in ('VERANO', 'INVIERNO')
         and (c.fecha_fin is null or c.fecha_fin >= public.hoy_montevideo())
    ), cambiadas as (
      update public.campania_colportor cc
         set meta_libros = o.libros, meta_monto_ces = o.monto
        from objetivo o
       where cc.id = o.id
         and (cc.meta_libros is distinct from o.libros or cc.meta_monto_ces is distinct from o.monto)
      returning cc.id
    )
    select o.id, o.campania_id, o.tipo_beca, o.libros_antes, o.monto_antes, o.libros, o.monto
      from objetivo o
      join cambiadas x on x.id = o.id
     order by o.id
  loop
    perform auditoria.registrar(
      'meta_de_beca_recalculada', 'campania_colportor', r.id, new.id,
      jsonb_build_object('campania_id', r.campania_id,
                         'carrera_anterior', old.carrera_id, 'carrera_nueva', new.carrera_id,
                         'tipo_beca', r.tipo_beca,
                         'meta_libros_anterior', r.libros_antes, 'meta_libros', r.libros,
                         'meta_monto_ces_anterior', r.monto_antes, 'meta_monto_ces', r.monto));
  end loop;

  perform set_config('colportores.recalculo_de_metas', coalesce(v_antes, 'off'), true);
  return null;
end;
$$;

-- ----------------------------------------------------------------------------
-- 5. carreras_de_beca: los libros de cada meta, derivados del monto
-- ----------------------------------------------------------------------------

create or replace function public.carreras_de_beca(p_campania_id uuid)
returns table (carrera_id uuid, nombre text,
               meta_media integer, meta_media_monto bigint,
               meta_completa integer, meta_completa_monto bigint)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_tipo_campania text;
begin
  perform public.exigir_coordinador_de_campania_para_beca(p_campania_id);

  select c.tipo into v_tipo_campania from public.campania c where c.id = p_campania_id;

  return query
    select ca.id, ca.nombre,
           public.libros_del_monto_de_beca(mb.meta_media_monto), mb.meta_media_monto,
           public.libros_del_monto_de_beca(mb.meta_completa_monto), mb.meta_completa_monto
      from public.carrera ca
      left join public.meta_beca mb
             on mb.carrera_id = ca.id and mb.tipo_campania = v_tipo_campania and mb.deleted_at is null
     where ca.deleted_at is null
     order by lower(ca.nombre), ca.id;
end;
$$;

comment on function public.carreras_de_beca(uuid) is
  'Vista 33, HU-BEC-001/006 (0186, front-coordinadores-web#181; 0227, #369): el catálogo de carreras vivas para «Elegir '
  'carrera», cada una con la meta de meta_beca del tipo de p_campania_id: meta_media_monto y meta_completa_monto '
  '(compra a la casa editora, en centavos) y, desde 0227, meta_media y meta_completa (libros) calculados al consultar '
  'como ROUND(monto ÷ parametro_global.valor_combo_beca). Sin meta cargada para ese tipo (o en una campaña PERMANENTE) '
  'los cuatro van en null. Orden: lower(nombre), id. Errores: 42501 sin permiso (coordinador de la campaña o ADMIN); '
  'CZ001 inexistente; BC001 terminada.';

-- ----------------------------------------------------------------------------
-- 6. becas_de_campania: meta_libros derivada y libros_faltantes
-- ----------------------------------------------------------------------------

-- Sumar una columna de salida pide drop + create + los permisos de nuevo (como en 0132, 0149 y 0196).
drop function public.becas_de_campania(uuid, integer, integer);

create function public.becas_de_campania(p_campania_id uuid, p_limite integer default null, p_desplazamiento integer default 0)
returns table (usuario_id uuid, nombre text, apellido text, carrera_id uuid, carrera_nombre text,
               carrera_elegida_en timestamptz, tipo_beca text, meta_libros integer, meta_monto_ces bigint,
               meta_configurada boolean, meta_recalculada_en timestamptz,
               libros_bonificables integer, compra_ces bigint, estado_beca text, beca_alcanzada_tipo text, libros_faltantes integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_tipo_campania text;
begin
  perform public.exigir_coordinador_de_campania_para_beca(p_campania_id);

  select c.tipo into v_tipo_campania from public.campania c where c.id = p_campania_id;

  perform public.validar_pagina_de_lista(p_limite, p_desplazamiento);

  return query
    select u.id, u.nombre, u.apellido, ca.id, ca.nombre, u.carrera_elegida_en,
           cc.tipo_beca, public.libros_del_monto_de_beca(cc.meta_monto_ces), cc.meta_monto_ces,
           exists (select 1 from public.meta_beca mb
                    where mb.carrera_id = u.carrera_id and mb.tipo_campania = v_tipo_campania
                      and mb.deleted_at is null),
           -- La última vez que una corrección de carrera dejó a esta inscripción con la meta que tiene ahora.
           (select max(a.created_at)
              from auditoria.audit_log a
             where a.event_type = 'meta_de_beca_recalculada'
               and a.target_user_id = u.id and a.fila_id = cc.id
               and a.metadata ->> 'tipo_beca' = cc.tipo_beca
               and (a.metadata ->> 'meta_libros')::integer is not distinct from cc.meta_libros
               and (a.metadata ->> 'meta_monto_ces')::bigint is not distinct from cc.meta_monto_ces),
           av.libros, av.compra,
           -- Se alcanza con la compra a la CES; los libros son la otra forma de ver el avance (S67).
           case when av.alcanzada_ahora or av.tipo_previo is not null then 'ALCANZADA'
                when cc.tipo_beca is not null then 'EN_PROGRESO'
           end,
           -- Lo alcanzado no se pierde («Logro beca»): el mayor entre lo que alcanzó ahora y lo que ya había alcanzado
           -- (COMPLETA > MEDIA), aunque después le hayan bajado la beca.
           case when av.alcanzada_ahora and av.tipo_previo is not null
                  then case when 'COMPLETA' in (cc.tipo_beca, av.tipo_previo) then 'COMPLETA' else 'MEDIA' end
                when av.alcanzada_ahora then cc.tipo_beca
                else av.tipo_previo
           end,
           -- Los libros que le faltan para la meta de ahora (0227, #369): el monto que le falta a la compra a la CES
           -- dividido por el valor del combo de referencia, siempre al vuelo. Alcanzada: 0. Sin beca: null.
           case when cc.tipo_beca is not null and cc.meta_monto_ces is not null
                then case when av.compra >= cc.meta_monto_ces then 0
                          else case public.libros_del_monto_de_beca(cc.meta_monto_ces - av.compra)
                                 when 0 then 1
                                 else public.libros_del_monto_de_beca(cc.meta_monto_ces - av.compra)
                               end
                     end
           end
      from public.campania_colportor cc
      join public.usuario u on u.id = cc.usuario_id
      left join public.carrera ca on ca.id = u.carrera_id
     cross join lateral (
             select public.libros_bonificables_de_la_campania(u.id, cc.campania_id) as libros,
                    public.compra_a_la_ces(u.id, cc.campania_id) as compra) c1
     cross join lateral (
             select c1.libros, c1.compra,
                    (cc.tipo_beca is not null and cc.meta_monto_ces is not null
                     and c1.compra >= cc.meta_monto_ces) as alcanzada_ahora,
                    -- «Logro beca»: lo mejor que alcanzó antes de que le cambiaran el tipo o la meta (COMPLETA > MEDIA).
                    (select a.metadata ->> 'tipo_beca'
                       from auditoria.audit_log a
                      where a.event_type = 'beca_alcanzada' and a.fila_id = cc.id
                      order by (a.metadata ->> 'tipo_beca' = 'COMPLETA') desc, a.created_at desc, a.id desc
                      limit 1) as tipo_previo) av
     where cc.campania_id = p_campania_id
       and cc.deleted_at is null and u.deleted_at is null
     order by u.apellido, u.nombre, u.id
     limit p_limite offset p_desplazamiento;
end;
$$;

comment on function public.becas_de_campania(uuid, integer, integer) is
  'Vista 33, HU-BEC-002/004/006 (0117, 0132, 0149, 0196, 0227; backend-supabase#112, #202, #221, #290 y #369): los '
  'inscriptos vivos de p_campania_id con su carrera y cuándo se eligió (carrera_elegida_en), el tipo de beca asignado, '
  'las dos metas (meta_monto_ces copiada, en centavos; meta_libros calculada al consultar como ROUND(meta_monto_ces ÷ '
  'parametro_global.valor_combo_beca), ya no la copiada), si la carrera tiene meta cargada para el tipo de la campaña '
  '(meta_configurada), meta_recalculada_en (el aviso «Carrera corregida: meta de <carrera>») y el avance: '
  'libros_bonificables (vendidos menos devueltos, por componente), compra_ces (lo comprado a la casa editora en '
  'bonificables, centavos), estado_beca (null | EN_PROGRESO | ALCANZADA: se alcanza con la compra a la CES), '
  'beca_alcanzada_tipo (MEDIA | COMPLETA, aunque después le cambien el tipo: lo alcanzado no se pierde) y, desde 0227, '
  'libros_faltantes: ROUND((meta_monto_ces − compra_ces) ÷ valor del combo) con piso 1 mientras no alcance la meta, 0 si ya la alcanzó, null sin beca. '
  'Errores: 42501 sin permiso; CZ001 inexistente; BC001 terminada.'
  ' Paginación opcional (0196, #290): p_limite (de 1 a 1000; null = todas, como antes) y p_desplazamiento (desde 0, por defecto); el orden es fijo y único, así que páginas seguidas no repiten ni saltean filas. Sin parámetros devuelve lo mismo que antes, pero PostgREST corta en 1000 filas (max_rows): una lista que pueda pasar de ahí se pide por páginas, hasta que una venga con menos filas que p_limite. Un p_limite o un p_desplazamiento fuera de rango es 22023.';

revoke all on function public.becas_de_campania(uuid, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.becas_de_campania(uuid, integer, integer) to authenticated;
