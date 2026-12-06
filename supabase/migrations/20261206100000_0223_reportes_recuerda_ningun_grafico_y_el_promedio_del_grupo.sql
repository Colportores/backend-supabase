-- ============================================================================
-- 0223 · Reportes recuerda «ningún gráfico» y el interruptor «Mostrar promedio del grupo», por coordinador
--        (backend-supabase#356, seguimiento de #325 / 0212; HU-REP-002, vista 32 · K: K · 02 «La elección se recuerda»,
--        K · 07/08 «Quitar gráfico» deja «+ Sumar un gráfico»; decisión del orquestador del 06/12 por el precedente de Cristian del
--        30/11: las preferencias de Reportes se guardan en Supabase por coordinador y no en el navegador)
--
-- ## El caso
--
-- Marta saca todos los gráficos de Reportes y quiere ver solo la tabla. Además enciende «Mostrar promedio del grupo». Cuando vuelve
-- a entrar, desde otra computadora, encuentra las dos cosas como las dejó: la tabla sin gráficos y el promedio encendido. Jorge, que
-- nunca eligió nada, ve los gráficos de todos y el promedio apagado.
--
-- ## Qué cambia respecto de 0212
--
-- En 0212 `graficos = []` quería decir «los de todos», así que «ninguno» no se podía guardar. Ahora la lista distingue:
--   · `graficos = null`  -> SIN ELEGIR: Reportes muestra los gráficos de todos (es lo que ve quien nunca guardó nada y lo que deja
--                           «Restablecer»).
--   · `graficos = []`    -> NINGUNO: Reportes muestra solo la tabla.
--   · `graficos = [...]` -> esos, en ese orden.
-- `columnas` no cambia: `[]` sigue siendo «las de todos».
--
-- Lo ya guardado no se rompe: toda fila con `graficos = []` (en 0212 era «sin elegir», nadie podía guardar «ninguno») pasa a `null`,
-- así Reportes sigue abriendo con los gráficos de todos para quien nunca los tocó. Las listas con gráficos y las columnas quedan
-- como estaban, y el interruptor nace apagado.
--
-- ## Qué hace
--
--   1. `error_de_preferencia_de_reporte(columnas, graficos)` acepta `graficos` null (sin elegir); lo demás igual (misma lista, mismo
--      tope). El CHECK de la tabla la sigue corriendo, así un PATCH directo tampoco se la salta.
--   2. Tabla `preferencia_reportes_coordinador`: `graficos` pasa a admitir null y a nacer null; columna nueva
--      `mostrar_promedio_del_grupo boolean not null default false`.
--   3. `preferencias_de_reporte()` -> (columnas, graficos, actualizado_en, mostrar_promedio_del_grupo). Sin fila (o dada de baja):
--      `[]`, null, null, false. La columna nueva va al final: quien lee por posición no se entera.
--   4. `guardar_preferencias_reporte(p_columnas, p_graficos, p_mostrar_promedio_del_grupo default false)` guarda las tres cosas
--      enteras y devuelve lo guardado (misma forma que la lectura). «Restablecer» = `('[]', null, false)`.
--      La firma cambia: se recrea con drop + create (con las dos firmas a la vez, la llamada por nombre de PostgREST sería
--      ambigua). Quien llame con los dos argumentos de antes sigue andando; el interruptor queda apagado.
--
-- ## Errores (todos con qué pasó y qué hacer; el panel los muestra tal cual)
--
--   · 42501  sin sesión o sin el rol COORDINADOR vigente (igual que antes).
--   · PR001  `columnas` no es una lista de columnas conocidas, sin repetir (igual que antes).
--   · PR002  `graficos` no es null ni una lista de `{cifra, tipo, periodo}` conocidos (igual que antes, salvo que null ya es válido).
--   · PR003  `graficos` pasa el tope (igual que antes).
--   · PR004  `p_mostrar_promedio_del_grupo` es null (nuevo: nunca se lo toma por apagado en silencio).
--
-- ## Para otros repos
--
--   · front-coordinadores-web#83 (P1 y P4): pasa a leer y guardar «ningún gráfico» y el promedio por estas dos RPC.
--   · docs-organizacion: contrato y `esquema-datos.md` (columna nueva, null contra [] y las dos RPC), HU-REP-002.
--
-- Forward-only: esta migración no se edita una vez aplicada. Lo prueba supabase/tests/0223_… .
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Qué es válido: graficos null = sin elegir
-- ----------------------------------------------------------------------------

-- Misma firma que en 0212 (el CHECK de la tabla depende de ella): solo cambia que `p_graficos` null es válido.
create or replace function public.error_de_preferencia_de_reporte(p_columnas jsonb, p_graficos jsonb)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  c_columnas constant text[] := array['horas', 'visitas', 'casas', 'presentaciones', 'porcentajeRechazo',
                                      'porcentajeNoContesta', 'ventas', 'bonificables', 'monto', 'porCobrar',
                                      'diasTrabajados', 'promedio', 'acompaniadas'];
  c_tipos constant text[] := array['cifra', 'barras', 'linea'];
  c_periodos constant text[] := array['ultimas_8', 'ultimas_12', 'toda_la_campania'];
  c_tope_de_graficos constant integer := 20;
  v_item jsonb;
  v_clave text;
  v_claves text[];
begin
  -- Columnas: una lista de textos de la lista, sin repetir (vacía = las de todos).
  if p_columnas is null or jsonb_typeof(p_columnas) <> 'array' then
    return 'PR001';
  end if;
  if jsonb_array_length(p_columnas) > cardinality(c_columnas) then
    return 'PR001';
  end if;
  v_claves := array[]::text[];
  for v_item in select e.value from jsonb_array_elements(p_columnas) e loop
    if jsonb_typeof(v_item) <> 'string' then
      return 'PR001';
    end if;
    v_clave := v_item #>> '{}';
    if not (v_clave = any (c_columnas)) or v_clave = any (v_claves) then
      return 'PR001';
    end if;
    v_claves := v_claves || v_clave;
  end loop;

  -- Gráficos: null (sin elegir: los de todos), [] (ninguno) o una lista de objetos con exactamente cifra, tipo y periodo.
  -- Solo el null de SQL es «sin elegir»: la tabla no guarda un null de JSON (las RPC lo pasan a null de SQL antes de validar).
  if p_graficos is null then
    return null;
  end if;
  if jsonb_typeof(p_graficos) <> 'array' then
    return 'PR002';
  end if;
  if jsonb_array_length(p_graficos) > c_tope_de_graficos then
    return 'PR003';
  end if;
  for v_item in select e.value from jsonb_array_elements(p_graficos) e loop
    if jsonb_typeof(v_item) <> 'object' then
      return 'PR002';
    end if;
    select array_agg(k order by k) into v_claves from jsonb_object_keys(v_item) k;
    if v_claves is distinct from array['cifra', 'periodo', 'tipo'] then
      return 'PR002';
    end if;
    if jsonb_typeof(v_item -> 'cifra') <> 'string' or not ((v_item ->> 'cifra') = any (c_columnas))
       or jsonb_typeof(v_item -> 'tipo') <> 'string' or not ((v_item ->> 'tipo') = any (c_tipos))
       or jsonb_typeof(v_item -> 'periodo') <> 'string' or not ((v_item ->> 'periodo') = any (c_periodos)) then
      return 'PR002';
    end if;
  end loop;

  return null;
end;
$$;

comment on function public.error_de_preferencia_de_reporte(jsonb, jsonb) is
  'Reportes (0212, 0223; backend-supabase#325 y #356): null si las columnas y los gráficos elegidos son válidos, o el código del primer '
  'problema (PR001 columnas, PR002 gráficos, PR003 más gráficos que el tope). Gráficos null = sin elegir (los de todos), [] = ninguno. '
  'La lista conocida es la del panel y de informe-reportes.';

-- ----------------------------------------------------------------------------
-- 2. La tabla: «sin elegir» contra «ninguno», y el interruptor del promedio
-- ----------------------------------------------------------------------------

alter table public.preferencia_reportes_coordinador alter column graficos drop not null;
alter table public.preferencia_reportes_coordinador alter column graficos drop default;

-- Lo ya guardado: en 0212 un [] era «sin elegir» (no se podía guardar «ninguno»), así que pasa a null y Reportes sigue abriendo con los
-- gráficos de todos. Las listas con gráficos no se tocan.
update public.preferencia_reportes_coordinador set graficos = null where graficos = '[]'::jsonb;

alter table public.preferencia_reportes_coordinador
  add column mostrar_promedio_del_grupo boolean not null default false;

comment on column public.preferencia_reportes_coordinador.graficos is
  'La lista de gráficos: objetos {cifra, tipo (cifra|barras|linea), periodo (ultimas_8|ultimas_12|toda_la_campania)}, hasta el tope. '
  'null = sin elegir (los de todos); [] = ninguno (solo la tabla).';
comment on column public.preferencia_reportes_coordinador.mostrar_promedio_del_grupo is
  'El interruptor «Mostrar promedio del grupo» de Reportes. Nace apagado.';

-- ----------------------------------------------------------------------------
-- 3. Las RPC del panel
-- ----------------------------------------------------------------------------

-- La firma de retorno y los parámetros cambian: drop + create (los grants se vuelven a dar abajo).
drop function public.preferencias_de_reporte();
drop function public.guardar_preferencias_reporte(jsonb, jsonb);

-- Lo que Reportes abre para quien llama. Sin fila (o dada de baja): columnas [], graficos null (los de todos), sin fecha y el promedio
-- apagado.
create function public.preferencias_de_reporte()
returns table (columnas jsonb, graficos jsonb, actualizado_en timestamptz, mostrar_promedio_del_grupo boolean)
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Hace falta iniciar sesión. Entrá con tu cuenta de coordinador.'
      using errcode = 'insufficient_privilege';
  end if;
  if not public.tiene_rol('COORDINADOR') then
    raise exception 'Esta cuenta no es de coordinador, así que no guarda cómo ve Reportes. Entrá con tu cuenta de coordinador.'
      using errcode = 'insufficient_privilege';
  end if;

  return query
    select p.columnas, p.graficos, p.updated_at, p.mostrar_promedio_del_grupo
      from public.preferencia_reportes_coordinador p
     where p.usuario_id = auth.uid()
       and p.deleted_at is null
    union all
    select '[]'::jsonb, null::jsonb, null::timestamptz, false
     where not exists (select 1 from public.preferencia_reportes_coordinador p
                        where p.usuario_id = auth.uid() and p.deleted_at is null);
end;
$$;

comment on function public.preferencias_de_reporte() is
  'Reportes (0212, 0223; backend-supabase#325 y #356): las columnas, los gráficos y el interruptor «Mostrar promedio del grupo» que eligió '
  'quien llama. Gráficos null = sin elegir (los de todos), [] = ninguno. Sin nada guardado: [], null, sin fecha y promedio apagado. '
  'INVOKER: manda la RLS. Errores: 42501 sin sesión o sin el rol COORDINADOR.';

-- Guarda las tres cosas ENTERAS (no un cambio): lo que el panel tiene en pantalla. `('[]', null, false)` es «Restablecer»: la fila queda
-- vacía y no se borra; si estaba dada de baja, vuelve. Devuelve lo guardado.
create function public.guardar_preferencias_reporte(
  p_columnas jsonb,
  p_graficos jsonb,
  p_mostrar_promedio_del_grupo boolean default false
)
returns table (columnas jsonb, graficos jsonb, actualizado_en timestamptz, mostrar_promedio_del_grupo boolean)
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_error text;
  v_graficos jsonb;
begin
  if auth.uid() is null then
    raise exception 'Hace falta iniciar sesión. Entrá con tu cuenta de coordinador.'
      using errcode = 'insufficient_privilege';
  end if;
  if not public.tiene_rol('COORDINADOR') then
    raise exception 'Esta cuenta no es de coordinador, así que no guarda cómo ve Reportes. Entrá con tu cuenta de coordinador.'
      using errcode = 'insufficient_privilege';
  end if;

  -- Un null de JSON ('null'::jsonb) es lo mismo que un null de SQL: sin elegir.
  v_graficos := case when jsonb_typeof(p_graficos) = 'null' then null else p_graficos end;

  v_error := public.error_de_preferencia_de_reporte(p_columnas, v_graficos);
  if v_error = 'PR001' then
    raise exception 'Las columnas de Reportes no son válidas: tiene que ser una lista de columnas conocidas, sin repetir. Volvé a elegirlas o tocá «Restablecer».'
      using errcode = 'PR001';
  elsif v_error = 'PR002' then
    raise exception 'Algún gráfico de Reportes no es válido: cada uno lleva su cifra, su tipo (cifra, barras o línea) y su período. Volvé a elegirlo o tocá «Restablecer».'
      using errcode = 'PR002';
  elsif v_error = 'PR003' then
    raise exception 'Tenés más gráficos de los que se pueden guardar en Reportes. Quitá alguno y guardá de nuevo.'
      using errcode = 'PR003';
  end if;
  if p_mostrar_promedio_del_grupo is null then
    raise exception 'Falta decir si «Mostrar promedio del grupo» está encendido o apagado. Elegí una de las dos y guardá de nuevo.'
      using errcode = 'PR004';
  end if;

  return query
    insert into public.preferencia_reportes_coordinador as p (usuario_id, columnas, graficos, mostrar_promedio_del_grupo)
    values (auth.uid(), p_columnas, v_graficos, p_mostrar_promedio_del_grupo)
    on conflict (usuario_id) do update
      set columnas = excluded.columnas,
          graficos = excluded.graficos,
          mostrar_promedio_del_grupo = excluded.mostrar_promedio_del_grupo,
          deleted_at = null
    returning p.columnas, p.graficos, p.updated_at, p.mostrar_promedio_del_grupo;
end;
$$;

comment on function public.guardar_preferencias_reporte(jsonb, jsonb, boolean) is
  'Reportes (0212, 0223; backend-supabase#325 y #356): guarda las columnas, los gráficos y el interruptor «Mostrar promedio del grupo» de '
  'quien llama (las tres cosas enteras) y devuelve lo guardado. Gráficos null = sin elegir (los de todos), [] = ninguno. («[]», null, false) = '
  '«Restablecer»: la fila queda vacía, no se borra. INVOKER: manda la RLS. Errores: 42501 sin sesión o sin rol COORDINADOR; PR001 columnas; '
  'PR002 gráficos; PR003 más gráficos que el tope; PR004 promedio null.';

revoke all on function public.preferencias_de_reporte() from public, anon, authenticated, service_role;
revoke all on function public.guardar_preferencias_reporte(jsonb, jsonb, boolean) from public, anon, authenticated, service_role;
grant execute on function public.preferencias_de_reporte() to authenticated;
grant execute on function public.guardar_preferencias_reporte(jsonb, jsonb, boolean) to authenticated;
