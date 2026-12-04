-- ============================================================================
-- 0212 · Cada coordinador guarda cómo ve Reportes: sus columnas y sus gráficos, en el servidor
--        (backend-supabase#325, HU-REP-002; decisión de Cristian del 30/11, vista 32 · K:
--        https://github.com/Colportores/front-coordinadores-web/issues/83#issuecomment-7291604979 ; forma decidida por el agente de
--        decisiones el 30/11, regla R7: https://github.com/Colportores/docs-organizacion/pull/222#issuecomment-7291899600)
--
-- ## El caso
--
-- Marta coordina Rivera. En Reportes toca «✎ Editar columnas», saca HORAS y BONIFICABLES, sube % POR COBRAR al principio y cambia el
-- gráfico de % RECHAZO a una línea. Cuando vuelve a entrar, desde otra computadora, Reportes abre tal cual lo dejó. Jorge, que
-- también coordina Rivera y nunca cambió nada, ve las columnas y los gráficos de todos. Lo de Marta es de Marta: no de la campaña
-- ni de la ciudad, y nadie más lo lee ni lo pisa (tampoco un ADMIN que no sea coordinador).
--
-- ## Qué hace
--
--   1. Tabla `preferencia_reportes_coordinador`: UNA fila por coordinador (`usuario_id` único) con dos jsonb: `columnas` (la
--      lista ordenada de las columnas que se ven; `[]` = las de todos) y `graficos` (la lista de gráficos: `cifra`, `tipo` y
--      `periodo` de cada uno; `[]` = los de todos). Solo nube: no está en `sync.entidad`, el panel no es offline.
--   2. RLS por dueño: cada coordinador lee y escribe SOLO su fila (`usuario_id = auth.uid()` con el rol COORDINADOR vigente).
--      Sin DELETE: la baja es lógica (`deleted_at`). Un ADMIN sin rol de coordinador no la lee ni la escribe.
--   3. El servidor valida lo mismo que el panel, en la tabla (así también un PATCH directo): `error_de_preferencia_de_reporte()`
--      dice qué está mal o `null`. Cualquier forma fuera de la lista conocida se rechaza; nunca se recorta en silencio.
--   4. Dos RPC para el panel (ADR-013, sin BFF), las dos INVOKER (manda la RLS):
--        `preferencias_de_reporte()`                         -> la elección de quien llama (`[]` y `[]` si nunca guardó nada)
--        `guardar_preferencias_reporte(columnas, graficos)`  -> guarda las dos listas enteras y devuelve lo guardado
--      «Restablecer» = guardar `[]` y `[]`: la fila queda vacía, no se borra (y si estaba dada de baja, vuelve).
--
-- ## Lo que dice la lista (la misma que el panel)
--
--   · Columnas / cifras de los gráficos (COLPORTOR va siempre primera y no figura): `horas`, `visitas`, `casas`,
--     `presentaciones`, `porcentajeRechazo`, `porcentajeNoContesta`, `ventas`, `bonificables`, `monto`, `porCobrar`, más las tres
--     del rango libre que el panel ya conoce: `diasTrabajados`, `promedio`, `acompaniadas`. Sin repetir.
--   · Tipo de gráfico: `cifra`, `barras`, `linea`.   · Período: `ultimas_8`, `ultimas_12`, `toda_la_campania`.
--   · Tope de gráficos: 20 (una guarda de tamaño: nadie arma tantos; el valor está en un solo lugar).
--
-- ## Errores (todos con qué pasó y qué hacer; el panel los muestra tal cual)
--
--   · 42501  sin sesión o sin el rol COORDINADOR vigente (una cuenta suspendida o de baja tampoco lo tiene).
--   · PR001  `columnas` no es una lista de columnas conocidas, sin repetir.
--   · PR002  `graficos` no es una lista de `{cifra, tipo, periodo}` conocidos (ni una clave de más ni de menos).
--   · PR003  `graficos` pasa el tope.
--
-- ## Para otros repos
--
--   · front-coordinadores-web#83: hoy lo lee del navegador; pasa a estas dos RPC. Los nombres de cifra, tipo y período de arriba
--     son los del contrato.
--   · informe-reportes (esta misma entrega): parámetro opcional `columnas`, validado contra esta misma lista.
--   · docs-organizacion: `esquema-datos.md` (la tabla deja de decir «propuesta»), «Lecturas del panel» y HU-REP-002 / HU-REP-005.
--
-- Forward-only: esta migración no se edita una vez aplicada. Lo prueba supabase/tests/0212_… .
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Qué es válido (una sola fuente, la del panel)
-- ----------------------------------------------------------------------------

-- Devuelve null si la elección es válida o el código del primer problema (PR001, PR002, PR003). Pura: la usan el CHECK de la
-- tabla y las RPC (que la levantan como error con su texto). INVOKER e IMMUTABLE; no lee tablas.
create function public.error_de_preferencia_de_reporte(p_columnas jsonb, p_graficos jsonb)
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

  -- Gráficos: una lista de objetos con exactamente cifra, tipo y periodo.
  if p_graficos is null or jsonb_typeof(p_graficos) <> 'array' then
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
  'Reportes (0212, backend-supabase#325): null si las columnas y los gráficos elegidos son válidos, o el código del primer problema '
  '(PR001 columnas, PR002 gráficos, PR003 más gráficos que el tope). La lista conocida es la del panel y de informe-reportes.';

-- Pura y sin datos: la ejecuta quien escribe la tabla (el CHECK corre con sus permisos); anon y PUBLIC no.
revoke all on function public.error_de_preferencia_de_reporte(jsonb, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.error_de_preferencia_de_reporte(jsonb, jsonb) to authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 2. La tabla: una fila por coordinador
-- ----------------------------------------------------------------------------

create table public.preferencia_reportes_coordinador (
  id            uuid primary key default public.uuid_generate_v7(),
  usuario_id    uuid not null references public.usuario(id) on delete cascade,
  columnas      jsonb not null default '[]'::jsonb,
  graficos      jsonb not null default '[]'::jsonb,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  created_by    uuid default auth.uid() references public.usuario(id) on delete set null,
  deleted_at    timestamptz,
  sync_version  bigint not null default 0,
  xmin_w        xid8 not null default pg_current_xact_id(),
  constraint preferencia_reportes_coordinador_usuario_key unique (usuario_id),
  constraint preferencia_reportes_coordinador_forma
    check (public.error_de_preferencia_de_reporte(columnas, graficos) is null)
);

comment on table public.preferencia_reportes_coordinador is
  'Cómo ve Reportes (vista 32) cada coordinador (0212, backend-supabase#325, HU-REP-002): qué columnas y en qué orden, y qué gráficos '
  '(cifra, tipo y período). Una fila por coordinador (usuario_id único); es suya, no de la campaña ni de la ciudad. [] = lo de todos. '
  'RLS por dueño; baja lógica. Solo nube: no viaja por el sync. Sin datos personales.';
comment on column public.preferencia_reportes_coordinador.usuario_id is
  'El coordinador dueño de la elección (public.usuario.id). Único: una fila por coordinador.';
comment on column public.preferencia_reportes_coordinador.columnas is
  'La lista ordenada de las columnas que se ven (sin COLPORTOR, que va siempre primera): textos de la lista conocida, sin repetir. [] = las de todos.';
comment on column public.preferencia_reportes_coordinador.graficos is
  'La lista de gráficos: objetos {cifra, tipo (cifra|barras|linea), periodo (ultimas_8|ultimas_12|toda_la_campania)}, hasta el tope. [] = los de todos.';

create trigger preferencia_reportes_coordinador_auditoria_insert
  before insert on public.preferencia_reportes_coordinador
  for each row execute function public.tg_auditoria_insert();
create trigger preferencia_reportes_coordinador_auditoria_update
  before update on public.preferencia_reportes_coordinador
  for each row execute function public.tg_auditoria_update();

-- ----------------------------------------------------------------------------
-- 3. RLS: cada coordinador su fila (un ADMIN sin rol de coordinador, nada)
-- ----------------------------------------------------------------------------

alter table public.preferencia_reportes_coordinador enable row level security;

create policy preferencia_reportes_coordinador_select_propia on public.preferencia_reportes_coordinador
  for select to authenticated
  using (usuario_id = (select auth.uid()) and (select public.tiene_rol('COORDINADOR')));

create policy preferencia_reportes_coordinador_insert_propia on public.preferencia_reportes_coordinador
  for insert to authenticated
  with check (usuario_id = (select auth.uid()) and (select public.tiene_rol('COORDINADOR')));

create policy preferencia_reportes_coordinador_update_propia on public.preferencia_reportes_coordinador
  for update to authenticated
  using (usuario_id = (select auth.uid()) and (select public.tiene_rol('COORDINADOR')))
  with check (usuario_id = (select auth.uid()) and (select public.tiene_rol('COORDINADOR')));

-- Sin política de DELETE ni privilegio: la fila no se borra.
revoke all on public.preferencia_reportes_coordinador from anon, authenticated;
grant select, insert, update on public.preferencia_reportes_coordinador to authenticated;
grant all on public.preferencia_reportes_coordinador to service_role;

-- ----------------------------------------------------------------------------
-- 4. Las RPC del panel
-- ----------------------------------------------------------------------------

-- Lo que Reportes abre para quien llama. Sin fila (o dada de baja) devuelve las dos listas vacías y `actualizado_en` null: el panel
-- muestra las columnas y los gráficos de todos.
create function public.preferencias_de_reporte()
returns table (columnas jsonb, graficos jsonb, actualizado_en timestamptz)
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
    select p.columnas, p.graficos, p.updated_at
      from public.preferencia_reportes_coordinador p
     where p.usuario_id = auth.uid()
       and p.deleted_at is null
    union all
    select '[]'::jsonb, '[]'::jsonb, null::timestamptz
     where not exists (select 1 from public.preferencia_reportes_coordinador p
                        where p.usuario_id = auth.uid() and p.deleted_at is null);
end;
$$;

comment on function public.preferencias_de_reporte() is
  'Reportes (0212, backend-supabase#325): las columnas y los gráficos que eligió quien llama, o [] y [] si nunca guardó nada (lo de '
  'todos). INVOKER: manda la RLS. Errores: 42501 sin sesión o sin el rol COORDINADOR.';

-- Guarda las dos listas ENTERAS (no un cambio): lo que el panel tiene en pantalla. `[]` y `[]` es «Restablecer»: la fila queda vacía
-- y no se borra; si estaba dada de baja, vuelve. Devuelve lo guardado.
create function public.guardar_preferencias_reporte(p_columnas jsonb, p_graficos jsonb)
returns table (columnas jsonb, graficos jsonb, actualizado_en timestamptz)
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_error text;
begin
  if auth.uid() is null then
    raise exception 'Hace falta iniciar sesión. Entrá con tu cuenta de coordinador.'
      using errcode = 'insufficient_privilege';
  end if;
  if not public.tiene_rol('COORDINADOR') then
    raise exception 'Esta cuenta no es de coordinador, así que no guarda cómo ve Reportes. Entrá con tu cuenta de coordinador.'
      using errcode = 'insufficient_privilege';
  end if;

  v_error := public.error_de_preferencia_de_reporte(p_columnas, p_graficos);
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

  return query
    insert into public.preferencia_reportes_coordinador as p (usuario_id, columnas, graficos)
    values (auth.uid(), p_columnas, p_graficos)
    on conflict (usuario_id) do update
      set columnas = excluded.columnas,
          graficos = excluded.graficos,
          deleted_at = null
    returning p.columnas, p.graficos, p.updated_at;
end;
$$;

comment on function public.guardar_preferencias_reporte(jsonb, jsonb) is
  'Reportes (0212, backend-supabase#325): guarda las columnas y los gráficos de quien llama (las dos listas enteras) y devuelve lo '
  'guardado. [] y [] = «Restablecer»: la fila queda vacía, no se borra. INVOKER: manda la RLS. Errores: 42501 sin sesión o sin rol '
  'COORDINADOR; PR001 columnas; PR002 gráficos; PR003 más gráficos que el tope.';

revoke all on function public.preferencias_de_reporte() from public, anon, authenticated, service_role;
revoke all on function public.guardar_preferencias_reporte(jsonb, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.preferencias_de_reporte() to authenticated;
grant execute on function public.guardar_preferencias_reporte(jsonb, jsonb) to authenticated;
