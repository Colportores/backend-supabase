-- ============================================================================
-- 0215 · Las cifras nuevas de Reportes: visitas, casas, % de rechazo, % de «no contesta» y libros bonificables
--        (backend-supabase#331, seguimiento de #325, HU-REP-002; decisiones de Cristian del 30/11, vista 32 · K:
--        https://github.com/Colportores/front-coordinadores-web/issues/83#issuecomment-7291604979 ; el criterio de la casa, por la
--        regla R4: https://github.com/Colportores/docs-organizacion/pull/222#issuecomment-7291899600 ; los nombres, decisión del
--        orquestador del 30/11, P1: https://github.com/Colportores/backend-supabase/issues/325#issuecomment-7292758964)
--
-- ## El caso
--
-- Marta tiene en pantalla CASAS y % RECHAZO y baja el informe PDF. Hasta ahora las RPC de Reportes solo devolvían horas,
-- ventas, presentaciones y monto, así que la columna no tenía de dónde salir. El diseño (32 · K · 01) las pone entre las que ya
-- estaban, en el orden del embudo: visitas, casas, presentaciones, ventas.
--
-- ## Qué hace
--
-- `ventas_por_ciudad_y_colportor` (cuerpo de la 0205) suma cinco columnas AL FINAL, con los nombres de las columnas de Reportes de la
-- 0212 (los mismos que usa el panel; por eso en camelCase y entre comillas):
--
--   · `visitas`: las visitas del período, menos las de cobro (`COBRANZA` es una visita de cobro, no una visita a la casa: no
--     cuenta como presentación, HU-VIS-005, ni pinta la casa en el mapa).
--   · `casas`: las casas (ubicaciones) DISTINTAS visitadas en el período: una casa con varias visitas cuenta una vez.
--   · `"porcentajeRechazo"` y `"porcentajeNoContesta"`: de 0 a 100, con un decimal, sobre las casas visitadas (no sobre las
--     visitas, decisión de Cristian del 30/11). Cada casa cuenta según su ÚLTIMA visita del período (R4: un solo estado por casa,
--     como su color en el mapa): un rechazo el lunes y una entrevista el jueves es una casa, y por la entrevista. Sin casas
--     visitadas no hay a qué sacarle el porcentaje: va `null` (la pantalla pone «—»), nunca 0.
--   · `bonificables`: los libros bonificables vendidos en el período, brutos como las ventas y el monto (las devoluciones se
--     muestran aparte, ADR-002); los de un combo cuentan cada uno por su cantidad (S63, como `libros_bonificables_de_la_campania`).
--
-- Se calculan en el MISMO período que las ventas (`p_agrupar` = día, semana o mes): las casas y los porcentajes no se pueden
-- armar sumando días, por eso quien los muestre por semana o por mes pide la RPC por semana o por mes.
--
-- ## Cómo
--
--   1. El cuerpo de la 0205 con reemplazos exactos (`diario` pasa a ser `hechos` —una fila por venta o visita, con su ciudad— y
--      `diario` —la suma por día—; lo demás es lo que ya había). El tipo de retorno cambia, así que `drop function` + `create`
--      y los permisos de nuevo.
--   2. Un período con visitas y sin ventas ni presentaciones (solo rechazos, por ejemplo) ahora tiene su fila. Lo que se compara
--      con el período anterior sigue mirando solo ventas, presentaciones y monto: una visita sola no crea filas «anterior».
--   3. Quien llama con un `p_agrupar` o fechas inválidos, o sin permiso, recibe lo mismo de siempre; nada de esto lee ni devuelve datos
--      de clientes: solo cuentas (ni quién ni dónde).
-- ============================================================================


drop function public.ventas_por_ciudad_y_colportor(uuid, date, date, text, uuid, uuid[]);

create function public.ventas_por_ciudad_y_colportor(p_campania_id uuid, p_desde date, p_hasta date,
                                                     p_agrupar text,
                                                     p_ciudad_id uuid default null,
                                                     p_colportor_ids uuid[] default null)
returns table (periodo_inicio date, periodo_fin date, ciudad_id uuid, ciudad_nombre text,
               colportor_id uuid, nombre text, apellido text, ventas integer, monto_total bigint,
               presentaciones integer, en_curso boolean,
               ventas_anterior integer, monto_anterior bigint, presentaciones_anterior integer,
               cobrado bigint, cobrado_anterior bigint,
               visitas integer, casas integer, "porcentajeRechazo" numeric, "porcentajeNoContesta" numeric,
               bonificables integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  c_sin_ciudad  constant uuid := '00000000-0000-0000-0000-000000000000'::uuid;
  -- Resultados de una visita que cuentan como presentación (HU-VIS-005, S62: RECHAZO, a confirmar).
  c_presentacion constant text[] := array['VENTA', 'ENTREVISTA'];
  -- La visita de cobro (COBRANZA) no es una visita a la casa para estas cifras: no suma visitas ni casas y no decide el
  -- estado de la casa (como en el color del mapa, ADR-003 y HU-VIS-005).
  c_visita_de_cobro constant text := 'COBRANZA';
  v_motivo      text;
  v_campania    public.campania;
  v_hoy         date := public.hoy_montevideo();
  v_ini         date;
  v_fin         date;
  v_desde_leer  date;
begin
  -- El permiso, antes de mirar nada más. Una campaña terminada se lee (un reporte se pide al
  -- cierre); lo demás es lo de siempre de la vista 24.
  v_motivo := public.motivo_mapa_de_campania(p_campania_id);
  if v_motivo = 'SIN_PERMISO' then
    raise exception 'Solo el coordinador de la campaña o un administrador puede ver sus reportes. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_motivo is distinct from 'CAMPANIA_TERMINADA' then
    perform public.lanzar_motivo_mapa(v_motivo);
  end if;

  if p_agrupar is null or p_agrupar not in ('dia', 'semana', 'mes') then
    raise exception 'Elegí cómo agrupar las ventas: por día, por semana o por mes.'
      using errcode = 'invalid_parameter_value';
  end if;
  if p_desde is null or p_hasta is null or p_desde > p_hasta then
    raise exception 'Elegí un rango de fechas: la fecha de inicio no puede ser posterior a la de fin.'
      using errcode = 'invalid_parameter_value';
  end if;

  -- El rango, a períodos completos.
  if p_agrupar = 'dia' then
    v_ini := p_desde;
    v_fin := p_hasta;
  elsif p_agrupar = 'semana' then
    v_ini := date_trunc('week', p_desde::timestamp)::date;
    v_fin := date_trunc('week', p_hasta::timestamp)::date + 6;
  else
    v_ini := date_trunc('month', p_desde::timestamp)::date;
    v_fin := (date_trunc('month', p_hasta::timestamp) + interval '1 month' - interval '1 day')::date;
  end if;
  if v_fin - v_ini + 1 > 366 then
    raise exception 'El rango es demasiado largo: pedí hasta 366 días por vez.'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_campania from public.campania c where c.id = p_campania_id;

  -- Hasta dónde hay que mirar hacia atrás para el período anterior.
  v_desde_leer := v_ini - case p_agrupar when 'dia' then 2 when 'semana' then 7 else 31 end;

  return query
    with inscripcion as materialized (
      -- Una por colportor de la campaña (unique campania_id, usuario_id), con el instante de su alta,
      -- su baja y sus huecos (tramos_afuera): lo hecho antes del alta, desde la baja o dentro de un
      -- hueco no es de esta campaña (`inscripcion_cubre_el_instante()`, 0100). La ciudad no sale de
      -- aquí: sale del historial de zonas, venta por venta (más abajo).
      select i.id as inscripcion_id,
             i.usuario_id,
             e.alta as alta,
             e.salto_desde,
             e.entrada as alta_real,
             i.deleted_at as baja,
             e.afuera as afuera
        from public.campania_colportor i
       cross join lateral public.ventana_de_la_inscripcion(i.id) e
       where i.campania_id = p_campania_id
         and (p_colportor_ids is null or i.usuario_id = any (p_colportor_ids))
    ),
    hechos as materialized (
      -- Cada venta y cada visita (menos las de cobro) de la campaña, con el día de Montevideo y la ciudad de la zona de
      -- ese instante. Cada venta suma 1 venta, su monto y sus libros bonificables; cada visita suma 1 visita y, si la
      -- entrevista se hizo, 1 presentación; la casa (ubicación) y el resultado de la visita quedan para contar casas.
      select zd.ciudad_k,
             ins.usuario_id,
             x.dia,
             x.n_ventas,
             x.monto,
             x.n_pres,
             x.n_visitas,
             x.n_bonif,
             x.ubicacion_id,
             x.resultado,
             x.cuando
        from inscripcion ins
       cross join lateral (
         select public.hoy_montevideo(v.fecha) as dia,
                1 as n_ventas, v.monto_total::bigint as monto, 0 as n_pres, 0 as n_visitas,
                -- Los libros bonificables de la venta, brutos como las ventas (ADR-002: las devoluciones van aparte);
                -- los de un combo cuentan cada uno por su cantidad (S63, como libros_bonificables_de_la_campania, 0149).
                (select coalesce(sum(b.cant), 0)::integer
                   from (select vi.cantidad::bigint as cant
                           from public.venta_item vi
                           join public.producto pr on pr.id = vi.producto_id and pr.es_bonificable
                          where vi.venta_id = v.id and vi.deleted_at is null
                         union all
                         select vi.cantidad::bigint * (c ->> 'cantidad')::bigint
                           from public.venta_item vi
                          cross join lateral jsonb_array_elements(coalesce(vi.componentes, '[]'::jsonb)) c
                           join public.producto pr on pr.id = (c ->> 'producto_id')::uuid and pr.es_bonificable
                          where vi.venta_id = v.id and vi.deleted_at is null and vi.producto_id is null) b) as n_bonif,
                null::uuid as ubicacion_id, null::text as resultado, v.fecha as cuando
           from public.venta v
          where v.colportor_id = ins.usuario_id
            and v.deleted_at is null
         union all
         select public.hoy_montevideo(vi.fecha), 0, 0::bigint,
                case when vi.tipo_resultado = any (c_presentacion) then 1 else 0 end, 1, 0,
                es.ubicacion_id, vi.tipo_resultado, vi.fecha
           from public.visita vi
           join public.espacio es on es.id = vi.espacio_id
          where vi.colportor_id = ins.usuario_id
            and vi.deleted_at is null
            and vi.tipo_resultado <> c_visita_de_cobro
       ) x
       cross join lateral (
         -- La ciudad de la zona que tenía en el instante x.cuando (0022: desde <= instante < hasta; lo hecho entre la salida de otra campaña y el alta cuenta con la zona del alta, 0205,
         -- hasta null = vigente). Sin tramo, o con un tramo cuya zona ya no tiene ciudad: sin ciudad.
         select coalesce(
                  (select ci.ciudad_id
                     from public.campania_colportor_zona_historial h
                     join public.zona z on z.id = h.zona_id
                     join public.campania_ciudad ci on ci.id = z.campania_ciudad_id
                    where h.campania_colportor_id = ins.inscripcion_id
                      and h.deleted_at is null
                      and h.desde <= public.instante_para_buscar_la_zona(x.cuando, ins.salto_desde, ins.alta_real)
                      and (h.hasta is null or public.instante_para_buscar_la_zona(x.cuando, ins.salto_desde, ins.alta_real) < h.hasta)
                    order by h.desde desc
                    limit 1),
                  c_sin_ciudad) as ciudad_k
       ) zd
       where x.cuando >= (v_desde_leer::timestamp at time zone 'America/Montevideo')
         and x.cuando <  ((v_fin + 1)::timestamp at time zone 'America/Montevideo')
         and x.dia >= v_campania.fecha_inicio
         and x.dia <= coalesce(v_campania.fecha_fin, 'infinity'::date)
         and public.inscripcion_cubre_el_instante(ins.alta, ins.baja, ins.afuera, x.cuando)
         and (p_ciudad_id is null
              or (zd.ciudad_k = p_ciudad_id and p_ciudad_id <> c_sin_ciudad))
    ),
    diario as materialized (
      -- Lo hecho por colportor y día de Montevideo.
      select h.ciudad_k,
             h.usuario_id,
             h.dia,
             (sum(h.n_ventas))::integer as ventas,
             (sum(h.monto))::bigint as monto,
             (sum(h.n_pres))::integer as presentaciones,
             (sum(h.n_visitas))::integer as visitas,
             (sum(h.n_bonif))::integer as bonificables
        from hechos h
       group by h.ciudad_k, h.usuario_id, h.dia
    ),
    casa_del_periodo as (
      -- Cada casa visitada en cada período, con el resultado de su ÚLTIMA visita del período (decisión R4 de docs#222, P4:
      -- un solo estado por casa, como el color del mapa). Mismo instante: gana el de número más chico del mapa
      -- (VENTA y ENTREVISTA, luego NO_CONTESTO, luego RECHAZO), que no depende del orden de las filas.
      select distinct on (h.ciudad_k, h.usuario_id, per.p_ini, h.ubicacion_id)
             h.ciudad_k, h.usuario_id, per.p_ini, h.ubicacion_id, h.resultado
        from hechos h
       cross join lateral (
         select case p_agrupar
                  when 'dia' then h.dia
                  when 'semana' then date_trunc('week', h.dia::timestamp)::date
                  else date_trunc('month', h.dia::timestamp)::date
                end as p_ini
       ) per
       where h.ubicacion_id is not null
         and h.dia between v_ini and v_fin
       order by h.ciudad_k, h.usuario_id, per.p_ini, h.ubicacion_id, h.cuando desc,
                case h.resultado when 'RECHAZO' then 3 when 'NO_CONTESTO' then 2 else 1 end
    ),
    por_casa as (
      select c.ciudad_k, c.usuario_id, c.p_ini,
             count(*)::integer as n_casas,
             (count(*) filter (where c.resultado = 'RECHAZO'))::integer as n_rechazo,
             (count(*) filter (where c.resultado = 'NO_CONTESTO'))::integer as n_no_contesta
        from casa_del_periodo c
       group by c.ciudad_k, c.usuario_id, c.p_ini
    ),
    actual as (
      -- Lo del período (dentro del rango redondeado).
      select s.*, cs.n_casas, cs.n_rechazo, cs.n_no_contesta
        from (
          select d.ciudad_k, d.usuario_id,
                 case p_agrupar
                   when 'dia' then d.dia
                   when 'semana' then date_trunc('week', d.dia::timestamp)::date
                   else date_trunc('month', d.dia::timestamp)::date
                 end as p_ini,
                 sum(d.ventas)::integer as ventas,
                 sum(d.monto)::bigint as monto,
                 sum(d.presentaciones)::integer as presentaciones,
                 sum(d.visitas)::integer as visitas,
                 sum(d.bonificables)::integer as bonificables
            from diario d
           where d.dia between v_ini and v_fin
           group by 1, 2, 3
        ) s
        left join por_casa cs
               on cs.ciudad_k = s.ciudad_k and cs.usuario_id = s.usuario_id and cs.p_ini = s.p_ini
    ),
    anterior as (
      -- Cada día con datos, puesto como «anterior» del período contra el que se compara:
      --   día: el día siguiente (un sábado también del lunes; un domingo de nadie);
      --   semana: la semana siguiente;
      --   mes: el mes siguiente, y si es el mes en curso, solo hasta el día de hoy.
      select d.ciudad_k, d.usuario_id, k.clave,
             sum(d.ventas)::integer as ventas,
             sum(d.monto)::bigint as monto,
             sum(d.presentaciones)::integer as presentaciones
        from diario d
       cross join lateral unnest(
         case p_agrupar
           when 'dia' then
             case extract(isodow from d.dia)::integer
               when 7 then array[]::date[]
               when 6 then array[d.dia + 1, d.dia + 2]
               else array[d.dia + 1]
             end
           when 'semana' then
             array[date_trunc('week', d.dia::timestamp)::date + 7]
           else
             case
               when (date_trunc('month', d.dia::timestamp) + interval '1 month')::date
                      = date_trunc('month', v_hoy::timestamp)::date
                    and extract(day from d.dia) > extract(day from v_hoy)
                 then array[]::date[]
               else array[(date_trunc('month', d.dia::timestamp) + interval '1 month')::date]
             end
         end
       ) as k(clave)
       where d.ventas > 0 or d.presentaciones > 0 or d.monto <> 0
       group by d.ciudad_k, d.usuario_id, k.clave
    ),
    unidas as (
      select coalesce(a.ciudad_k, p.ciudad_k) as ciudad_k,
             coalesce(a.usuario_id, p.usuario_id) as usuario_id,
             coalesce(a.p_ini, p.clave) as p_ini,
             a.ventas, a.monto, a.presentaciones,
             a.visitas, a.bonificables, a.n_casas, a.n_rechazo, a.n_no_contesta,
             p.ventas as ventas_ant, p.monto as monto_ant, p.presentaciones as pres_ant
        from actual a
        full join anterior p
               on p.ciudad_k = a.ciudad_k and p.usuario_id = a.usuario_id and p.clave = a.p_ini
    ),
    periodos as (
      select u.*,
             case p_agrupar
               when 'dia' then u.p_ini
               when 'semana' then u.p_ini + 6
               else (u.p_ini + interval '1 month' - interval '1 day')::date
             end as p_fin
        from unidas u
       where u.p_ini between v_ini and v_fin
         and u.p_ini <= v_hoy
    ),
    final as (
      select p.*,
             (v_hoy between p.p_ini and p.p_fin) as en_curso
        from periodos p
    )
    select f.p_ini,
           f.p_fin,
           nullif(f.ciudad_k, c_sin_ciudad),
           ciu.nombre,
           f.usuario_id,
           usr.nombre,
           usr.apellido,
           coalesce(f.ventas, 0),
           coalesce(f.monto, 0)::bigint,
           coalesce(f.presentaciones, 0),
           f.en_curso,
           -- Lo en curso no se compara, salvo el mes a la fecha.
           case when f.en_curso and p_agrupar <> 'mes' then null
                else coalesce(f.ventas_ant, 0) end,
           case when f.en_curso and p_agrupar <> 'mes' then null
                else coalesce(f.monto_ant, 0)::bigint end,
           case when f.en_curso and p_agrupar <> 'mes' then null
                else coalesce(f.pres_ant, 0) end,
           -- V2: lo cobrado depende de los cobros (HU-COB-005, HU-CTA-005): null = sin conectar.
           null::bigint,
           null::bigint,
           -- Lo nuevo de la 0215. Las casas son las distintas del período (una casa con varias visitas cuenta una vez) y los
           -- porcentajes se sacan de ellas, de 0 a 100; sin casas visitadas no hay porcentaje: null, no 0.
           coalesce(f.visitas, 0),
           coalesce(f.n_casas, 0),
           case when coalesce(f.n_casas, 0) = 0 then null
                else round(100.0 * f.n_rechazo / f.n_casas, 1) end,
           case when coalesce(f.n_casas, 0) = 0 then null
                else round(100.0 * f.n_no_contesta / f.n_casas, 1) end,
           coalesce(f.bonificables, 0)
      from final f
      left join public.ciudad ciu on ciu.id = nullif(f.ciudad_k, c_sin_ciudad)
      join public.usuario usr on usr.id = f.usuario_id
     -- Una fila vacía solo si hay algo que comparar (un período en curso sin su anterior a la
     -- vista no dice nada).
     where coalesce(f.ventas, 0) > 0
        or coalesce(f.presentaciones, 0) > 0
        or coalesce(f.visitas, 0) > 0
        or not (f.en_curso and p_agrupar <> 'mes')
     order by f.p_ini, ciu.nombre nulls last, usr.apellido, usr.nombre, f.usuario_id;
end;
$$;

comment on function public.ventas_por_ciudad_y_colportor(uuid, date, date, text, uuid, uuid[]) is
  'Vista 32, HU-REP-002 (0061, backend-supabase#96; la ciudad por el historial de zonas desde 0106, #141; sin los huecos de la inscripción desde 0197, #162; sin dejar sin contar lo hecho entre la baja de otra campaña y el alta desde 0205, #313; con visitas, casas, % de rechazo, % de no contesta y bonificables desde 0215, #331): ventas (cantidad y monto en centavos) y '
  'presentaciones (visitas VENTA o ENTREVISTA) por período (p_agrupar = dia | semana | mes) × '
  'ciudad (la de la zona que tenía el colportor el día de cada venta o visita, según el historial de zonas; sin zona ese día, ciudad null) × colportor, de la '
  'campaña (desde el instante en que se inscribió en ella, o desde la hora de su baja de otra campaña ese mismo día (0205), hasta su baja y fuera de los huecos en que estuvo afuera, inscripcion_cubre_el_instante de la 0100), y lo del período anterior para la '
  'tendencia (el día anterior, el lunes contra el sábado; la semana anterior; el mismo tramo '
  'del mes pasado; lo en curso no se compara salvo el mes a la fecha). cobrado y '
  'cobrado_anterior (centavos) son null hasta V2: el panel saca el % por cobrar. visitas = visitas del período (no cuenta la de '
  'cobro, COBRANZA); casas = casas (ubicaciones) distintas visitadas en el período; "porcentajeRechazo" y "porcentajeNoContesta" '
  '(0 a 100, un decimal) = casas cuya ÚLTIMA visita del período fue RECHAZO o NO_CONTESTO sobre las casas visitadas, null si no '
  'hubo casas; bonificables = libros bonificables vendidos (brutos: las devoluciones van aparte, ADR-002; los de un combo cuentan '
  'cada uno). Los nombres son los de las columnas de Reportes (migración 0212). El rango sube a períodos completos; '
  'hasta 366 días. Solo totales: ni clientes, ni cobros, ni ubicaciones. Errores: 42501 sin '
  'permiso; CZ001 campaña inexistente; 22023 agrupación, fechas o rango inválidos. Una campaña '
  'terminada se lee.';

-- `authenticated` y `service_role` también en el revoke: en una base creada desde cero los
-- default privileges de la imagen les dan EXECUTE sobre cada función nueva de public (0008).
revoke all on function public.ventas_por_ciudad_y_colportor(uuid, date, date, text, uuid, uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.ventas_por_ciudad_y_colportor(uuid, date, date, text, uuid, uuid[])
  to authenticated;
