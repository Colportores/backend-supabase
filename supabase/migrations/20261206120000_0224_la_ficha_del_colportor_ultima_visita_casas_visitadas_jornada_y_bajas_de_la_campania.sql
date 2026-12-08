-- ============================================================================
-- 0224 · Lo que la ficha del colportor necesita de la base: última visita de cada casa, casas que visitó cada colportor,
--        hora de inicio de la jornada abierta e inscripciones dadas de baja de la campaña
--        (backend-supabase#355, HU-CAM-008, vista 33 · F; pedido de front-coordinadores-web#82 / PR 252, P1 a P3 de la
--        implementación y front-coordinadores-web#254)
--        Decisión del orquestador (06/12), por la regla R7: sale del canvas 33 · F aprobado (docs-organizacion#212) y de la
--        decisión de Cristian del 30/11 (33F·07, la ficha de quien se dio de baja):
--        https://github.com/Colportores/front-coordinadores-web/pull/252#issuecomment-7451742608
--
-- ## El caso
--
-- Marta abre la ficha de un colportor desde Inicio o Equipo. Toca una casa en el mapa y ve «Última visita: lun 19/10». En
-- «Campaña» ve cuántas casas visitó él («CASAS VISITADAS · 188 de 212 casas en su zona»). Ve «En jornada · desde 08:40». Y abre la
-- ficha de alguien que quitó de la campaña («del 01/09 al 13/10»). Todo esto la base ya lo guarda; hasta hoy no había cómo leerlo.
-- Sin columnas ni tablas nuevas: solo lecturas.
--
-- ## Qué cambia
--
-- 1. `casas_de_la_ciudad` suma AL FINAL `ultima_visita` (timestamptz): el instante de la última visita a la casa, de cualquier
--    colportor y de cualquier campaña, sin contar las visitas de cobro (`COBRANZA` es una visita de cobro, no una visita a la casa:
--    mismo criterio que las cifras de Reportes, 0215, HU-VIS-005) ni las dadas de baja. `null` si la casa nunca fue visitada. No es
--    `ultimo_cambio` (cuándo cambió el color de la casa): una visita que no cambia el estado también es una visita. El resto de la
--    función (permisos, página, columnas) es el cuerpo de la 0180. El tipo de retorno cambia: `drop function` + `create` y los
--    permisos de nuevo.
--
-- 2. `casas_visitadas_por_colportor(p_campania_id, p_desde, p_hasta, p_colportor_ids)` -> (colportor_id, casas): las casas
--    DISTINTAS que visitó cada colportor de la campaña en el rango (una casa con varias visitas cuenta una vez; el edificio,
--    con sus departamentos, es una casa). Una fila por inscripción de la campaña (también de quien fue quitado: su ficha se abre),
--    con 0 si no visitó ninguna. Sin `p_desde`/`p_hasta` es la campaña entera: del inicio al fin (o a hoy, si no terminó). El rango
--    nunca sale de las fechas de la campaña. Cuenta lo que Reportes: visitas de la inscripción (`inscripcion_cubre_el_instante`:
--    desde el alta, antes de la baja, fuera de los huecos), menos las de cobro y las dadas de baja, por día de Montevideo.
--    Las casas distintas de toda la campaña no se arman sumando las de cada semana: por eso es una lectura aparte.
--
-- 3. `tablero_de_inicio` suma `jornada_desde` a cada colportor (en cada ciudad y en `sin_zona`): el instante en que empezó su
--    jornada abierta (el más antiguo si hubiera más de una; `null` si no tiene ninguna abierta). Es la hora del «En jornada · desde
--    08:40»; el panel la muestra en hora de Montevideo. Es el cuerpo de la 0220 con tres reemplazos exactos; nada más cambia.
--
-- 4. `inscripciones_dadas_de_baja_de_la_campania(p_campania_id, p_limite, p_desplazamiento)`: las inscripciones de la campaña que
--    tienen baja (las de quien se quitó con `quitar_de_campania`, 0192), para el filtro «Dados de baja» de Equipo y su ficha de
--    solo lectura. Una fila por persona: nombre y apellido, `alta_en` (desde cuándo está en esa última etapa: el alta, o la última
--    vuelta si se la había quitado y se la volvió a añadir), `baja_en`, su ÚLTIMA zona y la ciudad de esa zona (la del último tramo
--    del historial de zonas; `null` si nunca tuvo), `zona_eliminada` (la zona se dio de baja después) y las dos columnas de la
--    0219 de la cuenta (`cuenta_dada_de_baja_en` y `cuenta_dada_de_baja_origen`: quien se quitó y además eliminó su cuenta).
--    Quien tiene la inscripción viva NO sale acá (aunque su cuenta esté dada de baja: eso lo cubre `colportores_de_campania`).
--    Orden por apellido, nombre e id; paginación opcional como en las demás listas del panel (0196).
--
-- ## Permisos y avisos
--
-- Los de las demás lecturas por campaña (`ventas_por_ciudad_y_colportor`, `zonas_por_colportor`): un coordinador de la campaña o
-- ADMIN; 42501 si no (también sin sesión y con la campaña inexistente: no se revela cuáles existen); CZ001 campaña inexistente;
-- 22023 parámetros fuera de rango. Una campaña terminada se lee. Ninguna devuelve clientes, personas ni importes: solo cuentas,
-- fechas y la zona. Todas son SECURITY DEFINER con `search_path` vacío y EXECUTE solo para `authenticated`.
--
-- ## Lo que NO cambia
--
-- Ni una fila se toca. `casas_de_zona()` (0039, 0173) sigue igual: la ficha usa `casas_de_la_ciudad()` filtrada a la zona.
--
-- ## Para otros repos
--
--   · front-coordinadores-web#254: la ficha lee `ultima_visita`, `casas_visitadas_por_colportor`, `jornada_desde` y
--     `inscripciones_dadas_de_baja_de_la_campania`.
--   · docs-organizacion: la fila de cada RPC y la columna nueva en el contrato y en `esquema-datos.md` (se pide en el cuerpo del PR).
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. casas_de_la_ciudad: la última visita de cada casa
-- ----------------------------------------------------------------------------

drop function public.casas_de_la_ciudad(uuid, uuid, uuid, integer);

create function public.casas_de_la_ciudad(p_campania_id uuid, p_campania_ciudad_id uuid,
                                          p_despues_de uuid default null,
                                          p_limite integer default 1000)
returns table (ubicacion_id uuid, lat double precision, lon double precision, tipo text,
               estado text, ultimo_cambio timestamptz, zona_id uuid, zona_nombre text,
               calle text, numero text, registrada_por uuid, registrada_por_nombre text,
               registrada_por_apellido text, ultima_visita timestamptz)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_limite integer := coalesce(p_limite, 1000);
  v_ciudad uuid;
begin
  perform public.exigir_lectura_de_campania(p_campania_id);

  -- La ciudad tiene que ser una ciudad viva de ESTA campaña.
  select cc.ciudad_id into v_ciudad
    from public.campania_ciudad cc
   where cc.id = p_campania_ciudad_id
     and cc.campania_id = p_campania_id
     and cc.deleted_at is null;
  if not found then
    perform public.lanzar_motivo_mapa('CIUDAD_FUERA_DE_CAMPANIA');
  end if;

  if v_limite < 1 or v_limite > 5000 then
    raise exception 'El tamaño de la página tiene que estar entre 1 y 5000 casas. Pedí una página más chica y seguí con la siguiente.'
      using errcode = 'invalid_parameter_value';
  end if;

  return query
    select u.id, u.lat, u.lon, u.tipo, h.color, h.updated_at,
           z.id, z.nombre,
           u.calle, u.numero,
           reg.id, reg.nombre, reg.apellido, uv.fecha
      from public.ubicacion u
      left join public.house_status h
             on h.ubicacion_id = u.id and h.deleted_at is null
      left join public.usuario reg
             on reg.id = u.created_by and reg.deleted_at is null
      left join lateral (
        -- La última visita a la casa (de cualquier colportor): sin las de cobro ni las dadas de baja.
        select max(vi.fecha) as fecha
          from public.espacio es
          join public.visita vi on vi.espacio_id = es.id
         where es.ubicacion_id = u.id
           and vi.deleted_at is null
           and vi.tipo_resultado <> 'COBRANZA') uv on true
      left join lateral (
        select zz.id, zz.nombre
          from public.zona zz
         where zz.campania_ciudad_id = p_campania_ciudad_id
           and zz.deleted_at is null
           and extensions.st_covers(public.zona_geometria(zz.poligono_geojson),
                                    public.ubicacion_geometria(u.lat, u.lon))
         order by zz.nombre, zz.id
         limit 1) z on true
     where u.ciudad_id = v_ciudad
       and u.deleted_at is null
       and (p_despues_de is null or u.id > p_despues_de)
     order by u.id
     limit v_limite;
end;
$$;

comment on function public.casas_de_la_ciudad(uuid, uuid, uuid, integer) is
  'Vista 24, todas las casas de la ciudad (0180, backend-supabase#254): las ubicaciones vivas de una ciudad de p_campania_id '
  '(p_campania_ciudad_id, la misma de zonas_de_ciudad), estén o no en una zona, con lat, lon, tipo, estado (el color de '
  'house_status; null si no tiene), ultimo_cambio, zona_id y zona_nombre (la zona viva que cubre el punto; null si no cae en '
  'ninguna; con dos zonas, la primera por nombre), calle y numero (la dirección, que puede faltar) y quién la registró (id, '
  'nombre y apellido del colportor; null si no se sabe). Sin personas, cobros, importes ni notas (ADR-004). De a p_limite (1 a '
  '5000, 1000 por defecto) por ubicacion_id; la siguiente página, con p_despues_de = el último ubicacion_id. Errores: 42501 '
  'sin permiso; CZ001 campaña inexistente; CZ011 terminada; CZ012 la ciudad no es de esta campaña; 22023 p_limite fuera de '
  'rango.'
  ' Desde 0224 (#355), ultima_visita (al final): la fecha de la última visita a la casa, de cualquier colportor y campaña, sin las visitas de cobro ni las dadas de baja; null si nunca la visitaron (no es ultimo_cambio, que es el último cambio del color).';

revoke all on function public.casas_de_la_ciudad(uuid, uuid, uuid, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.casas_de_la_ciudad(uuid, uuid, uuid, integer) to authenticated;

-- ----------------------------------------------------------------------------
-- 3. tablero_de_inicio: la hora de inicio de la jornada abierta
-- ----------------------------------------------------------------------------

create or replace function public.tablero_de_inicio(p_campania_id uuid, p_fecha date default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  -- Resultados de una visita que cuentan como presentación (HU-VIS-005, S62: RECHAZO, a confirmar).
  c_presentacion constant text[] := array['VENTA', 'ENTREVISTA'];
  v_motivo       text;
  v_campania     public.campania;
  v_hoy          date := public.hoy_montevideo();
  v_ahora        timestamptz := now();
  v_dia          date;
  v_desde        timestamptz;
  v_hasta        timestamptz;
  v_en_campania  boolean;
  v_res          jsonb;
begin
  -- El permiso, antes de mirar nada más. Una campaña terminada se lee; lo demás es lo de
  -- siempre de la vista 24.
  v_motivo := public.motivo_mapa_de_campania(p_campania_id);
  if v_motivo = 'SIN_PERMISO' then
    raise exception 'Solo el coordinador de la campaña o un administrador puede ver su tablero. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_motivo is distinct from 'CAMPANIA_TERMINADA' then
    perform public.lanzar_motivo_mapa(v_motivo);
  end if;

  v_dia := coalesce(p_fecha, v_hoy);
  if v_dia > v_hoy then
    raise exception 'Ese día todavía no llegó. Elegí hoy o un día anterior.'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_campania from public.campania c where c.id = p_campania_id;
  v_en_campania := v_dia >= v_campania.fecha_inicio
               and v_dia <= coalesce(v_campania.fecha_fin, 'infinity'::date);

  -- El día de Montevideo, como rango de instantes.
  v_desde := v_dia::timestamp at time zone 'America/Montevideo';
  v_hasta := (v_dia + 1)::timestamp at time zone 'America/Montevideo';

  with inscripcion as materialized (
    -- Una por colportor de la campaña con la inscripción vigente ese día (unique campania_id,
    -- usuario_id): creada antes de que termine el día y sin baja, o con la baja posterior al
    -- comienzo del día. La ciudad es la de la zona que tenía ese día según el historial de zonas
    -- (0022). Hoy es la zona de ahora (el tablero en vivo); un día anterior, el tramo que cubre el
    -- día y, si hubo más de uno (lo cambiaron de zona ese mismo día), el último: quien se quedó sin
    -- zona o se dio de baja a las 12:00 sigue donde trabajó esa mañana. Sin tramo ese día (nunca
    -- tuvo zona, o ya se la habían quitado) o con la ciudad de campaña dada de baja: ciudad_id null
    -- = sin zona asignada. La actividad que cuenta (jornadas, ventas y presentaciones) es la que
    -- `inscripcion_cubre_el_instante()` (0100) deja dentro: desde el alta (o desde la salida de otra campaña del mismo día, 0205), antes de la baja y fuera
    -- de los huecos (`afuera`). Un día entero dentro de un hueco no es de esa inscripción: no figura.
    select i.usuario_id, i.deleted_at as baja, i.created_at as inscripto_at,
           case when i.meta_libros > 0 then i.meta_libros end as meta_libros,
           e.alta as cuenta_desde,
           e.afuera as afuera,
           (select ci.ciudad_id
              from public.campania_colportor_zona_historial h
              join public.zona z on z.id = h.zona_id
              join public.campania_ciudad ci on ci.id = z.campania_ciudad_id and ci.deleted_at is null
             where h.campania_colportor_id = i.id
               and h.deleted_at is null
               and h.desde < v_hasta
               and (h.hasta is null or h.hasta > v_desde)
               -- Hoy es la zona de ahora (el tablero en vivo); un día anterior, la última del día.
               and (v_dia < v_hoy or h.hasta is null)
             order by h.desde desc
             limit 1) as ciudad_id
      from public.campania_colportor i
     cross join lateral public.ventana_de_la_inscripcion(i.id) e
     where i.campania_id = p_campania_id
       and i.created_at < v_hasta
       and (i.deleted_at is null or i.deleted_at > v_desde)
       and not exists (select 1 from unnest(i.tramos_afuera) t
                        where t @> tstzrange(v_desde, v_hasta, '[)'))
  ),
  jornadas as (
    select ins.usuario_id,
           count(*) as cantidad,
           bool_or(j.fin is null) as abierta,
           -- Desde cuándo está abierta (la más antigua, si hubiera más de una): la hora del «En jornada · desde 08:40».
           min(j.inicio) filter (where j.fin is null) as abierta_desde,
           sum(case
                 when j.fin is not null then extract(epoch from (j.fin - j.inicio))
                 -- La abierta de hoy suma hasta ahora; la de un día anterior no inventa un fin.
                 when v_dia = v_hoy then greatest(extract(epoch from (v_ahora - j.inicio)), 0)
                 else 0
               end) as segundos
      from inscripcion ins
      join public.jornada j on j.colportor_id = ins.usuario_id
     where v_en_campania
       and j.deleted_at is null
       and j.inicio >= v_desde
       and j.inicio <  v_hasta
       and public.inscripcion_cubre_el_instante(ins.cuenta_desde, ins.baja, ins.afuera, j.inicio)
     group by ins.usuario_id
  ),
  ventas as (
    select ins.usuario_id, count(*) as cantidad, sum(v.monto_total)::bigint as monto
      from inscripcion ins
      join public.venta v on v.colportor_id = ins.usuario_id
     where v_en_campania
       and v.deleted_at is null
       and v.fecha >= v_desde
       and v.fecha <  v_hasta
       and public.inscripcion_cubre_el_instante(ins.cuenta_desde, ins.baja, ins.afuera, v.fecha)
     group by ins.usuario_id
  ),
  presentaciones as (
    select ins.usuario_id, count(*) as cantidad
      from inscripcion ins
      join public.visita vi on vi.colportor_id = ins.usuario_id
     where v_en_campania
       and vi.deleted_at is null
       and vi.tipo_resultado = any (c_presentacion)
       and vi.fecha >= v_desde
       and vi.fecha <  v_hasta
       and public.inscripcion_cubre_el_instante(ins.cuenta_desde, ins.baja, ins.afuera, vi.fecha)
     group by ins.usuario_id
  ),
  colportor as (
    select ins.usuario_id,
           ins.ciudad_id,
           (ins.baja is not null) as de_baja,
           ins.inscripto_at,
           ins.meta_libros,
           -- Los libros bonificables que vendió desde que empezó la campaña, con la regla de la beca, hasta el fin
           -- del día que se mira. Solo de quien tiene meta y cuenta en una ciudad: el avance compara lo mismo que la meta.
           case when ins.meta_libros is not null and ins.ciudad_id is not null
                then public.libros_bonificables_de_la_campania_hasta(ins.usuario_id, p_campania_id, v_hasta)
           end as libros,
           usr.nombre,
           usr.apellido,
           usr.ultimo_push_at,
           j.abierta_desde as jornada_desde,
           case
             when coalesce(j.abierta, false) and v_dia = v_hoy then 'EN_JORNADA'
             -- Un día anterior con una jornada que quedó abierta: nada inventa su fin.
             when coalesce(j.abierta, false) then 'SIN_CERRAR'
             when coalesce(j.cantidad, 0) > 0 then 'FINALIZADA'
             else 'SIN_INICIAR'
           end as estado,
           round(coalesce(j.segundos, 0) / 3600, 2) as horas,
           coalesce(p.cantidad, 0)::integer as presentaciones,
           coalesce(v.cantidad, 0)::integer as ventas,
           coalesce(v.monto, 0)::bigint as monto_total
      from inscripcion ins
      join public.usuario usr on usr.id = ins.usuario_id
      left join jornadas j on j.usuario_id = ins.usuario_id
      left join ventas v on v.usuario_id = ins.usuario_id
      left join presentaciones p on p.usuario_id = ins.usuario_id
  )
  select jsonb_build_object(
           'fecha', to_jsonb(v_dia),
           'es_hoy', (v_dia = v_hoy),
           'calculado_a', to_jsonb(v_ahora),
           'total', (
             select jsonb_build_object(
                      'cantidad_colportores', count(*)::integer,
                      'en_jornada', (count(*) filter (where c.estado = 'EN_JORNADA'))::integer,
                      'horas', coalesce(sum(c.horas), 0),
                      'presentaciones', coalesce(sum(c.presentaciones), 0)::integer,
                      'ventas', coalesce(sum(c.ventas), 0)::integer,
                      'monto_total', coalesce(sum(c.monto_total), 0)::bigint,
                      'meta_libros', sum(c.meta_libros)::integer,
                      'avance_libros', sum(c.libros)::integer)
               from colportor c
              where c.ciudad_id is not null),
           'ciudades', (
             select coalesce(jsonb_agg(
                      jsonb_build_object(
                        'ciudad_id', ciu.id,
                        'nombre', ciu.nombre,
                        'cantidad_colportores', coalesce(a.cantidad, 0),
                        'en_jornada', coalesce(a.en_jornada, 0),
                        'horas', coalesce(a.horas, 0),
                        'presentaciones', coalesce(a.presentaciones, 0),
                        'ventas', coalesce(a.ventas, 0),
                        'monto_total', coalesce(a.monto_total, 0),
                        'meta_libros', a.meta_libros,
                        'avance_libros', a.avance_libros,
                        'colportores', coalesce(a.lista, '[]'::jsonb))
                      order by ciu.nombre, ciu.id), '[]'::jsonb)
               from public.campania_ciudad cc
               join public.ciudad ciu on ciu.id = cc.ciudad_id
               left join lateral (
                 select count(*)::integer as cantidad,
                        (count(*) filter (where c.estado = 'EN_JORNADA'))::integer as en_jornada,
                        sum(c.horas) as horas,
                        sum(c.presentaciones)::integer as presentaciones,
                        sum(c.ventas)::integer as ventas,
                        sum(c.monto_total)::bigint as monto_total,
                        sum(c.meta_libros)::integer as meta_libros,
                        sum(c.libros)::integer as avance_libros,
                        jsonb_agg(
                          jsonb_build_object(
                            'colportor_id', c.usuario_id,
                            'nombre', c.nombre,
                            'apellido', c.apellido,
                            'estado', c.estado,
                            'horas', c.horas,
                            'presentaciones', c.presentaciones,
                            'ventas', c.ventas,
                            'monto_total', c.monto_total,
                            'ultimo_push_at', c.ultimo_push_at,
                            'jornada_desde', c.jornada_desde)
                          order by c.apellido, c.nombre, c.usuario_id) as lista
                   from colportor c
                  where c.ciudad_id = cc.ciudad_id) a on true
              where cc.campania_id = p_campania_id
                and cc.deleted_at is null),
           'sin_zona', (
             select coalesce(jsonb_agg(
                      jsonb_build_object(
                        'colportor_id', c.usuario_id,
                        'nombre', c.nombre,
                        'apellido', c.apellido,
                        'estado', c.estado,
                        'inscripcion_de_baja', c.de_baja,
                        'inscripto_at', c.inscripto_at,
                        'ultimo_push_at', c.ultimo_push_at,
                            'jornada_desde', c.jornada_desde)
                      order by c.apellido, c.nombre, c.usuario_id), '[]'::jsonb)
               from colportor c
              where c.ciudad_id is null),
           'pendientes', '[]'::jsonb)
    into v_res;

  return v_res;
end;
$$;

comment on function public.tablero_de_inicio(uuid, date) is
  'Vista 31 (Inicio), HU-CAM-008 (0054, 0055, 0106, 0197, 0205, 0220 y 0224, backend-supabase#94, #141, #162, #313, #145 y #355): el día (p_fecha, hoy si es null; '
  'no puede ser futuro) de la campaña en un jsonb: total, ciudades (cada una con sus cifras y sus '
  'colportores: estado EN_JORNADA | SIN_CERRAR | FINALIZADA | SIN_INICIAR, horas, presentaciones = visitas '
  'VENTA o ENTREVISTA, ventas, monto en centavos y ultimo_push_at), sin_zona (fuera de las '
  'cifras, con inscripcion_de_baja e inscripto_at = cuándo se inscribió) y pendientes (vacío hasta V2). '
  'Desde 0220 (V2, «Meta ciudad»), total y cada ciudad suman meta_libros (la suma de las metas de libros de sus colportores con meta) y '
  'avance_libros (los libros bonificables que ellos vendieron desde que empezó la campaña, con la regla de la beca, hasta el fin del día que se mira); '
  'las dos son null si nadie tiene meta (el panel no pinta la barra). '
  'La ciudad es la de la zona que tenía el colportor ese día, según el historial de zonas (0106, #141: la última si lo cambiaron de zona ese día); los colportores son los de las inscripciones '
  'vigentes ese día (no figura quien estuvo afuera el día entero), y lo que cuenta de cada uno es lo que cae dentro de su inscripción: desde el alta (o desde la baja de otra campaña ese día: 0205, #313), antes de la baja y fuera de los huecos (0197, #162). Solo '
  'totales: ni clientes, ni ubicaciones, ni talonarios. Errores: 42501 sin permiso; CZ001 '
  'campaña inexistente; 22023 fecha futura. Una campaña terminada se lee. '
  'Desde 0224 (#355), cada colportor (de las ciudades y de sin_zona) suma jornada_desde: el instante en que empezó su jornada abierta '
  '(la más antigua, si hubiera más de una), null si no tiene ninguna abierta; el panel lo muestra en hora de Montevideo.';

-- ----------------------------------------------------------------------------
-- 2. casas_visitadas_por_colportor: las casas distintas que visitó cada colportor
-- ----------------------------------------------------------------------------

create function public.casas_visitadas_por_colportor(p_campania_id uuid,
                                                     p_desde date default null,
                                                     p_hasta date default null,
                                                     p_colportor_ids uuid[] default null)
returns table (colportor_id uuid, casas integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  -- La visita de cobro no es una visita a la casa (0215, HU-VIS-005).
  c_visita_de_cobro constant text := 'COBRANZA';
  v_motivo    text;
  v_campania  public.campania;
  v_desde     date;
  v_hasta     date;
begin
  -- El permiso, antes de mirar nada más. Una campaña terminada se lee.
  v_motivo := public.motivo_mapa_de_campania(p_campania_id);
  if v_motivo = 'SIN_PERMISO' then
    raise exception 'Solo el coordinador de la campaña o un administrador puede ver sus casas visitadas. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_motivo is distinct from 'CAMPANIA_TERMINADA' then
    perform public.lanzar_motivo_mapa(v_motivo);
  end if;

  if p_desde is not null and p_hasta is not null and p_desde > p_hasta then
    raise exception 'Elegí un rango de fechas: la fecha de inicio no puede ser posterior a la de fin.'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_campania from public.campania c where c.id = p_campania_id;

  -- El rango nunca sale de las fechas de la campaña; sin fin (campaña permanente) y sin tope, hasta hoy.
  v_desde := greatest(coalesce(p_desde, v_campania.fecha_inicio), v_campania.fecha_inicio);
  v_hasta := least(coalesce(p_hasta, v_campania.fecha_fin, public.hoy_montevideo()),
                   coalesce(v_campania.fecha_fin, 'infinity'::date));

  return query
    select i.usuario_id,
           (select count(distinct es.ubicacion_id)
              from public.visita vi
              join public.espacio es on es.id = vi.espacio_id
             where vi.colportor_id = i.usuario_id
               and vi.deleted_at is null
               and vi.tipo_resultado <> c_visita_de_cobro
               and public.hoy_montevideo(vi.fecha) between v_desde and v_hasta
               and public.inscripcion_cubre_el_instante(e.alta, i.deleted_at, e.afuera, vi.fecha))::integer
      from public.campania_colportor i
     cross join lateral public.ventana_de_la_inscripcion(i.id) e
     where i.campania_id = p_campania_id
       and (p_colportor_ids is null or i.usuario_id = any (p_colportor_ids))
     order by i.usuario_id;
end;
$$;

comment on function public.casas_visitadas_por_colportor(uuid, date, date, uuid[]) is
  'Ficha del colportor, vista 33 · F (0224, backend-supabase#355): las casas DISTINTAS (ubicaciones) que visitó cada colportor de '
  'p_campania_id entre p_desde y p_hasta (días de Montevideo; sin ellos, la campaña entera: del inicio al fin, o a hoy si no '
  'termina; nunca fuera de las fechas de la campaña). Una fila por inscripción, también de quien fue quitado, con 0 si no visitó '
  'ninguna; p_colportor_ids filtra. Cuenta como Reportes (0215): visitas de la inscripción (desde el alta, antes de la baja, '
  'fuera de los huecos), menos las de cobro y las dadas de baja; una casa con varias visitas cuenta una vez. Sin personas ni '
  'importes. Errores: 42501 sin permiso; CZ001 campaña inexistente; 22023 p_desde posterior a p_hasta. Una campaña terminada se lee.';

revoke all on function public.casas_visitadas_por_colportor(uuid, date, date, uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.casas_visitadas_por_colportor(uuid, date, date, uuid[]) to authenticated;

-- ----------------------------------------------------------------------------
-- 4. inscripciones_dadas_de_baja_de_la_campania: los quitados de la campaña
-- ----------------------------------------------------------------------------

create function public.inscripciones_dadas_de_baja_de_la_campania(p_campania_id uuid,
                                                                  p_limite integer default null,
                                                                  p_desplazamiento integer default 0)
returns table (usuario_id uuid, nombre text, apellido text, alta_en timestamptz, baja_en timestamptz,
               ciudad_id uuid, ciudad_nombre text, zona_id uuid, zona_nombre text, zona_eliminada boolean,
               cuenta_dada_de_baja_en timestamptz, cuenta_dada_de_baja_origen text)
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
    raise exception 'Solo el coordinador de la campaña o un administrador puede ver a quienes se quitaron de su equipo. Entrá con la cuenta del coordinador de esta campaña.'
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
           e.entrada,
           i.deleted_at,
           ciu.id,
           ciu.nombre,
           ult.zona_id,
           ult.zona_nombre,
           ult.zona_eliminada,
           usr.deleted_at,
           public.origen_de_la_baja_de_la_cuenta(i.usuario_id)
      from public.campania_colportor i
      join public.usuario usr on usr.id = i.usuario_id
     cross join lateral public.ventana_de_la_inscripcion(i.id) e
      left join lateral (
        -- Su última zona: el último tramo del historial (0022; el que se cerró al quitarlo).
        select z.id as zona_id, z.nombre as zona_nombre, (z.deleted_at is not null) as zona_eliminada,
               z.campania_ciudad_id
          from public.campania_colportor_zona_historial h
          join public.zona z on z.id = h.zona_id
         where h.campania_colportor_id = i.id
           and h.deleted_at is null
         order by h.desde desc, h.id desc
         limit 1) ult on true
      left join public.campania_ciudad cc on cc.id = ult.campania_ciudad_id
      left join public.ciudad ciu on ciu.id = cc.ciudad_id
     where i.campania_id = p_campania_id
       and i.deleted_at is not null
     order by usr.apellido, usr.nombre, i.usuario_id
     limit p_limite offset p_desplazamiento;
end;
$$;

comment on function public.inscripciones_dadas_de_baja_de_la_campania(uuid, integer, integer) is
  'Ficha del colportor, vista 33 · F (0224, backend-supabase#355): las inscripciones de p_campania_id con baja (quien se quitó con '
  'quitar_de_campania), una fila por persona: nombre y apellido; alta_en (desde cuándo, en esa última etapa: el alta o la última '
  'vuelta, ventana_de_la_inscripcion().entrada) y baja_en; su última zona (el último tramo del historial de zonas) con su '
  'ciudad, null si nunca tuvo, y zona_eliminada si la zona se dio de baja después; y cuenta_dada_de_baja_en / '
  'cuenta_dada_de_baja_origen (0219: PROPIA | ADMIN) si además se dio de baja su cuenta. La inscripción viva no sale acá (eso es '
  'colportores_de_campania). Orden por apellido, nombre e id; paginación opcional (0196): p_limite de 1 a 1000 (null = todas) y '
  'p_desplazamiento. Sin personas-cliente ni importes. Errores: 42501 sin permiso; CZ001 campaña inexistente; 22023 página fuera de '
  'rango. Una campaña terminada se lee.';

revoke all on function public.inscripciones_dadas_de_baja_de_la_campania(uuid, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.inscripciones_dadas_de_baja_de_la_campania(uuid, integer, integer) to authenticated;
