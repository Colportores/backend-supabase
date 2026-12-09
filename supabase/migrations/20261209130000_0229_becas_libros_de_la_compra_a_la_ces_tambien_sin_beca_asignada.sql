-- 0229 · Becas: los libros de la compra a la CES también sin beca asignada
--        (backend-supabase#374, seguimiento de #369; pedido de Cristian del 08/12 sobre front-coordinadores-web#260)
--
-- ## Por qué
--
-- En Equipo → Becas en libros, el colportor que ya alcanzó la beca pero no la tiene asignada (sin meta) mostraba
-- «N libros vendidos» contando cada componente de los combos vendidos, mientras las demás filas cuentan libros de
-- beca (compra a la CES ÷ $2.640). Sin meta, `libros_faltantes` es null y el panel no conoce el valor del combo.
--
-- ## Qué hace
--
--   `becas_de_campania(...)` suma al final la columna `libros_de_la_compra` = `libros_del_monto_de_beca(compra_ces)`:
--   los libros que cubre lo comprado a la CES, ROUND(compra ÷ valor del combo) con la mitad para arriba (la misma
--   regla de redondeo que la meta y los faltantes, 0227). Va para todas las filas, con o sin beca. 0 con compra 0;
--   null si falta el parámetro `valor_combo_beca`. Solo suma una columna: el resto de la función es el cuerpo de 0227.
--   Cambia el tipo de retorno: drop + create y permisos como antes.
--
-- Depende de 0227 (`libros_del_monto_de_beca`, `valor_combo_beca`).

-- ----------------------------------------------------------------------------
-- 1. becas_de_campania: suma libros_de_la_compra
-- ----------------------------------------------------------------------------

-- Sumar una columna de salida pide drop + create + los permisos de nuevo (como en 0132, 0149, 0196 y 0227).
drop function public.becas_de_campania(uuid, integer, integer);

create function public.becas_de_campania(p_campania_id uuid, p_limite integer default null, p_desplazamiento integer default 0)
returns table (usuario_id uuid, nombre text, apellido text, carrera_id uuid, carrera_nombre text,
               carrera_elegida_en timestamptz, tipo_beca text, meta_libros integer, meta_monto_ces bigint,
               meta_configurada boolean, meta_recalculada_en timestamptz,
               libros_bonificables integer, compra_ces bigint, estado_beca text, beca_alcanzada_tipo text, libros_faltantes integer,
               libros_de_la_compra integer)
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
           end,
           -- Los libros enteros que cubre lo comprado a la CES (0229, #374), con o sin beca asignada: la misma cuenta
           -- que la meta (monto ÷ combo, mitad para arriba). 0 con compra 0; null sin el parámetro del combo.
           public.libros_del_monto_de_beca(av.compra)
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
  'Vista 33, HU-BEC-002/004/006 (0117, 0132, 0149, 0196, 0227, 0229; backend-supabase#112, #202, #221, #290, #369 y #374): los '
  'inscriptos vivos de p_campania_id con su carrera y cuándo se eligió (carrera_elegida_en), el tipo de beca asignado, '
  'las dos metas (meta_monto_ces copiada, en centavos; meta_libros calculada al consultar como ROUND(meta_monto_ces ÷ '
  'parametro_global.valor_combo_beca), ya no la copiada), si la carrera tiene meta cargada para el tipo de la campaña '
  '(meta_configurada), meta_recalculada_en (el aviso «Carrera corregida: meta de <carrera>») y el avance: '
  'libros_bonificables (vendidos menos devueltos, por componente), compra_ces (lo comprado a la casa editora en '
  'bonificables, centavos), estado_beca (null | EN_PROGRESO | ALCANZADA: se alcanza con la compra a la CES), '
  'beca_alcanzada_tipo (MEDIA | COMPLETA, aunque después le cambien el tipo: lo alcanzado no se pierde) y, desde 0227, '
  'libros_faltantes: ROUND((meta_monto_ces − compra_ces) ÷ valor del combo) con piso 1 mientras no alcance la meta, 0 si ya la alcanzó, null sin beca; '
  'y, desde 0229, libros_de_la_compra: ROUND(compra_ces ÷ valor del combo) para todas las filas, con o sin beca (0 con compra 0, null sin el parámetro). '
  'Errores: 42501 sin permiso; CZ001 inexistente; BC001 terminada.'
  ' Paginación opcional (0196, #290): p_limite (de 1 a 1000; null = todas, como antes) y p_desplazamiento (desde 0, por defecto); el orden es fijo y único, así que páginas seguidas no repiten ni saltean filas. Sin parámetros devuelve lo mismo que antes, pero PostgREST corta en 1000 filas (max_rows): una lista que pueda pasar de ahí se pide por páginas, hasta que una venga con menos filas que p_limite. Un p_limite o un p_desplazamiento fuera de rango es 22023.';

revoke all on function public.becas_de_campania(uuid, integer, integer)
  from public, anon, authenticated, service_role;
grant execute on function public.becas_de_campania(uuid, integer, integer) to authenticated;
