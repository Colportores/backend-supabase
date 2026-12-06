-- ============================================================================
-- 0220 · Meta y avance por ciudad y por campaña en la lectura de Inicio, con las becas
--        (backend-supabase#145, HU-CAM-008, vista 31; V2)
--        Decisión de Cristian del 23/10, «Meta ciudad»
--        (https://github.com/Colportores/backend-supabase/pull/126#issuecomment-6371156407):
--        «Suma de las metas de becas» (la recomendada).
--
-- ## El caso
--
-- Marta abre Inicio y ve «62 % de la meta» en una ciudad cuyos colportores ya tienen la meta de su beca. La meta de una ciudad es
-- la suma de las metas de libros de sus colportores; el avance, los libros que vendieron desde que empezó la campaña; la de la
-- campaña, lo mismo sobre todas sus ciudades. Mientras ningún colportor de la ciudad tenga meta, no hay barra (como el canvas 31
-- con `hasMeta`): la lectura devuelve `null`.
--
-- ## Qué cambia
--
-- `tablero_de_inicio` (cuerpo de la 0205, nada más) suma DOS claves, al final de las cifras, en `total` (la campaña, sobre todas
-- sus ciudades) y en cada elemento de `ciudades`:
--
--   · `meta_libros`   — la suma de `campania_colportor.meta_libros` de los colportores de esa ciudad ese día (la que el
--                       coordinador fijó al asignar la beca, 0117/0132: una copia, no se lee en vivo de `meta_beca`).
--   · `avance_libros` — la suma, de esos mismos colportores, de los libros bonificables vendidos en la campaña, menos los
--                       devueltos (`libros_bonificables_de_la_campania`, 0149: los de un combo cuentan cada uno por su cantidad, S63),
--                       desde el comienzo de la campaña hasta el fin del día que se mira.
--
-- Las dos son `null` si en esa ciudad (o en la campaña) nadie tiene meta; el panel pinta la barra «N % de la meta» solo con meta
-- (`avance_libros` / `meta_libros`). **Cuenta solo a los colportores con meta** (`meta_libros` mayor que cero): quien no tiene beca
-- asignada, o la tiene sin meta cargada para su carrera, ni suma meta ni suma avance, para que el porcentaje compare lo mismo con lo
-- mismo. Los colportores de `sin_zona` no tienen ciudad y quedan fuera, igual que de las demás cifras. La campaña es la suma de
-- las ciudades (`total`), no hay más claves.
--
-- ## Día anterior (caso límite, mapa §2)
--
-- El tablero se puede mirar un día anterior. El avance cuenta lo vendido hasta el fin de ESE día (y las devoluciones registradas
-- hasta entonces), no hasta hoy: «62 % de la meta» el martes no puede incluir lo del jueves. La meta y los colportores son los de la
-- inscripción vigente ese día, como el resto del tablero (decisión del 22/10 de #94). Para eso `libros_bonificables_de_la_campania`
-- pasa a apoyarse en una versión con tope de instante (`libros_bonificables_de_la_campania_hasta`); sin tope devuelve lo mismo
-- que antes (`becas_de_campania`, 0149 y 0196, no cambia).
--
-- ## Lo que NO cambia
--
--   · La firma, los permisos y todo lo demás de `tablero_de_inicio` (permiso, fecha, ciudad por el historial de zonas, huecos y
--     salto de la 0197 y la 0205, estados, horas, presentaciones, ventas, `sin_zona`, `pendientes`). Solo se suman dos claves a
--     `total` y a cada ciudad; ninguna fila de colportor ni de `sin_zona` cambia.
--   · Ni dato nuevo ni tabla nueva ni pantalla nueva. `meta_libros` y las ventas ya estaban. Ninguna fila se toca.
--
-- ## Para otros repos
--
--   · front-coordinadores-web: la barra «N % de la meta» de Inicio, solo si `meta_libros` no es `null`; el porcentaje lo calcula el
--     panel (`avance_libros` / `meta_libros`) y puede pasar de 100.
--   · docs-organizacion: HU-CAM-008 suma la regla, marcada V2 (se pide en el cuerpo del PR).
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Los libros bonificables hasta un instante
-- ----------------------------------------------------------------------------
-- Los libros bonificables de `libros_bonificables_de_la_campania` (0149), vendidos antes de `p_hasta` y menos las devoluciones
-- registradas antes de `p_hasta` (de ventas de esa campaña). `infinity` = sin tope.
create function public.libros_bonificables_de_la_campania_hasta(p_usuario_id uuid, p_campania_id uuid, p_hasta timestamptz)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  with ventas as (
    select v.id
      from public.venta v
     where v.colportor_id = p_usuario_id
       and v.deleted_at is null
       and v.fecha < p_hasta
       and public.campania_del_ticket(v.colportor_id, v.fecha) = p_campania_id
  ),
  vendidos as (
    select vi.cantidad::bigint as cant
      from public.venta_item vi
      join ventas v on v.id = vi.venta_id
      join public.producto pr on pr.id = vi.producto_id and pr.es_bonificable
     where vi.deleted_at is null
    union all
    select vi.cantidad::bigint * (c ->> 'cantidad')::bigint
      from public.venta_item vi
      join ventas v on v.id = vi.venta_id
     cross join lateral jsonb_array_elements(coalesce(vi.componentes, '[]'::jsonb)) c
      join public.producto pr on pr.id = (c ->> 'producto_id')::uuid and pr.es_bonificable
     where vi.deleted_at is null and vi.producto_id is null
  ),
  devueltos as (
    select (e ->> 'cantidad')::bigint as cant
      from public.devolucion d
      join ventas v on v.id = d.venta_id
     cross join lateral jsonb_array_elements(d.productos_devueltos) e
      join public.producto pr on pr.id = (e ->> 'producto_id')::uuid and pr.es_bonificable
     where d.deleted_at is null
       and d.fecha_devolucion < p_hasta
  )
  select greatest(coalesce((select sum(cant) from vendidos), 0) - coalesce((select sum(cant) from devueltos), 0), 0)::integer;
$$;

comment on function public.libros_bonificables_de_la_campania_hasta(uuid, uuid, timestamptz) is
  'Los libros bonificables que p_usuario_id vendió en la campaña antes de p_hasta, menos los devueltos antes de p_hasta '
  '(0220, HU-CAM-008, «Meta ciudad»): como libros_bonificables_de_la_campania (0149) pero con tope de instante. '
  'Los de un combo cuentan cada uno por su cantidad (S63). Nunca baja de cero. Interna.';

revoke all on function public.libros_bonificables_de_la_campania_hasta(uuid, uuid, timestamptz)
  from public, anon, authenticated, service_role;

-- Sin tope es la misma cuenta de siempre (`becas_de_campania` la sigue usando): una sola definición.
create or replace function public.libros_bonificables_de_la_campania(p_usuario_id uuid, p_campania_id uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select public.libros_bonificables_de_la_campania_hasta(p_usuario_id, p_campania_id, 'infinity'::timestamptz);
$$;

comment on function public.libros_bonificables_de_la_campania(uuid, uuid) is
  'Los libros bonificables que p_usuario_id vendió en la campaña, menos los devueltos (0149, HU-BEC-002): los de '
  'un combo cuentan cada uno por su cantidad (S63). Nunca baja de cero. Desde 0220 es '
  'libros_bonificables_de_la_campania_hasta sin tope. Interna.';

-- ----------------------------------------------------------------------------
-- 2. El tablero de Inicio con la meta y el avance por ciudad y por campaña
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
                            'ultimo_push_at', c.ultimo_push_at)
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
                        'ultimo_push_at', c.ultimo_push_at)
                      order by c.apellido, c.nombre, c.usuario_id), '[]'::jsonb)
               from colportor c
              where c.ciudad_id is null),
           'pendientes', '[]'::jsonb)
    into v_res;

  return v_res;
end;
$$;

comment on function public.tablero_de_inicio(uuid, date) is
  'Vista 31 (Inicio), HU-CAM-008 (0054, 0055, 0106, 0197, 0205 y 0220, backend-supabase#94, #141, #162, #313 y #145): el día (p_fecha, hoy si es null; '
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
  'campaña inexistente; 22023 fecha futura. Una campaña terminada se lee.';
