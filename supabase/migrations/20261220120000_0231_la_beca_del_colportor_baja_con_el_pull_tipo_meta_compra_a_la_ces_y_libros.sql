-- ============================================================================
-- 0231 · La beca del colportor baja con el pull: tipo, meta, compra a la CES y libros que faltan
--        (backend-supabase#383, parte de front-colportores-mobile#874 / HU-BEC-003 «Mi progreso hacia la beca»; decisiones
--        del 09/12 en ese issue, puntos 1, 4 y 7)
--
-- ## El caso
--
-- Lucía, colportora con media beca, abre «Mi cuenta» sin conexión y quiere ver cuántos libros le faltan. Hoy el teléfono no
-- recibe lo necesario: `tipo_beca` y `meta_monto_ces` ya viajan en la fila de su inscripción (`campania_colportor`, entidad de
-- solo bajada desde 0014, que serializa todas las columnas), pero lo comprado a la CES y los libros que faltan se calculan al
-- consultar (0149, 0227, 0229) y solo los devuelve `becas_de_campania()`, que es del coordinador.
--
-- ## Qué hace
--
--   1. `beca_de_mi_inscripcion(inscripcion)` (DEFINER, solo `authenticated`): devuelve `{compra_ces, libros_faltantes,
--      libros_de_la_compra}` de la inscripción PROPIA, con la misma cuenta que `becas_de_campania()` (0227, 0229):
--        · `compra_ces`: lo comprado a la casa editora en la campaña, solo bonificables, en centavos (`compra_a_la_ces`, 0149);
--        · `libros_faltantes`: ROUND((meta_monto_ces − compra_ces) ÷ valor del combo) con piso 1 mientras no alcance la meta,
--          0 si ya la alcanzó, null sin beca (sin tipo o sin meta);
--        · `libros_de_la_compra`: ROUND(compra_ces ÷ valor del combo) con o sin beca (0 con compra 0; null sin el parámetro
--          `valor_combo_beca`).
--      Si la inscripción no es de quien llama, o es de una campaña PERMANENTE (no hay becas, HU-BEC-001, 0132), los tres
--      valores son null: nadie ve la beca de otra persona.
--   2. `sync.expresion_json('public.campania_colportor')` suma esas tres claves a la fila que baja en el pull (como 0051 con
--      `unida_a_id`): el teléfono las recibe junto con `tipo_beca` y `meta_monto_ces`. No son columnas: no se escriben ni se
--      suben (la entidad es de solo bajada) y no cambian la tabla.
--   3. Para que el delta las lleve cuando cambian, lo que las mueve «toca» la inscripción (sin cambiar ningún valor:
--      `tg_auditoria_update` sube `sync_version` y `xmin_w`, como 0051), una sola vez por transacción:
--        · un pedido que pasa a RECIBIDO, deja de serlo, se da de baja o cambia de fecha o de colportor;
--        · una línea de un pedido RECIBIDO que cambia de cantidad, precio, producto o baja;
--        · un producto que cambia `es_bonificable`;
--        · el parámetro `valor_combo_beca` (todas las inscripciones vivas: cambia el valor de todos los libros).
--      El tipo y la meta ya mueven la fila por sí solos.
--   4. Las inscripciones vivas ya existentes se tocan una vez, para que los teléfonos que ya bajaron la entidad reciban las
--      claves nuevas en su próximo pull.
--
-- ## Lo que NO hace
--
--   · No cambia quién lee qué: el pull baja solo las inscripciones propias (`columna_duenio`, 0014) y la función además
--     devuelve null para la de otra persona. `becas_de_campania()` y la RLS de la tabla siguen igual.
--   · No cambia `meta_libros` (la copia vieja, 0227): el teléfono no la usa para mostrar, usa `libros_faltantes` y los
--     libros de la compra del servidor.
--   · No mira cambios de las fechas de la inscripción ni de la campaña que muevan la campaña de un pedido viejo
--     (`campania_del_ticket`): son casos raros que se arreglan solos con el próximo cambio de la inscripción.
--
-- ## Los datos
--
-- No cambia ningún valor: el toque del punto 4 solo hace avanzar `sync_version` y `updated_at` de las inscripciones vivas
-- (para que el teléfono las vuelva a bajar). Solo suma; lo prueba supabase/tests/0231_… y supabase/tests_migracion/0231_ok.
-- Forward-only.
--
-- ## Para otros repos
--
--   · front-colportores-mobile#874: lee `tipo_beca`, `meta_monto_ces`, `compra_ces`, `libros_faltantes` y
--     `libros_de_la_compra` de la fila `campania_colportor` del pull.
--   · docs-organizacion: contrato del sync (§2, la fila de `campania_colportor` suma tres claves calculadas) y
--     `esquema-datos.md`, como issue de docs aparte.
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. La beca de MI inscripción
-- ----------------------------------------------------------------------------

create function public.beca_de_mi_inscripcion(p_inscripcion_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_cc    record;
  v_compra bigint;
begin
  select cc.usuario_id, cc.campania_id, cc.tipo_beca, cc.meta_monto_ces
    into v_cc
    from public.campania_colportor cc
    join public.campania c on c.id = cc.campania_id
   where cc.id = p_inscripcion_id
     and cc.usuario_id = auth.uid()
     and c.tipo <> 'PERMANENTE';

  -- De otra persona, inexistente o de una campaña permanente: sin beca que mostrar.
  if not found then
    return jsonb_build_object('compra_ces', null, 'libros_faltantes', null, 'libros_de_la_compra', null);
  end if;

  v_compra := public.compra_a_la_ces(v_cc.usuario_id, v_cc.campania_id);

  return jsonb_build_object(
    'compra_ces', v_compra,
    -- Como en becas_de_campania (0227): alcanzada = 0; si no, el monto que falta en libros con piso 1; sin beca, null.
    'libros_faltantes',
      case when v_cc.tipo_beca is not null and v_cc.meta_monto_ces is not null
           then case when v_compra >= v_cc.meta_monto_ces then 0
                     else case public.libros_del_monto_de_beca(v_cc.meta_monto_ces - v_compra)
                            when 0 then 1
                            else public.libros_del_monto_de_beca(v_cc.meta_monto_ces - v_compra)
                          end
                end
      end,
    -- Como en becas_de_campania (0229): los libros que cubre lo comprado, con o sin beca.
    'libros_de_la_compra', public.libros_del_monto_de_beca(v_compra));
end;
$$;

comment on function public.beca_de_mi_inscripcion(uuid) is
  'La beca de la inscripción propia (0231, backend-supabase#383): {compra_ces, libros_faltantes, libros_de_la_compra}, con la '
  'cuenta de becas_de_campania (0227, 0229): compra a la CES en centavos, libros que faltan para la meta (piso 1 mientras no la '
  'alcance, 0 si la alcanzó, null sin beca) y libros que cubre la compra. Los tres en null si la inscripción no es de quien llama '
  'o es de una campaña PERMANENTE. La lee sync.expresion_json en el pull de campania_colportor.';

revoke all on function public.beca_de_mi_inscripcion(uuid) from public, anon, authenticated, service_role;
grant execute on function public.beca_de_mi_inscripcion(uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 2. La fila de campania_colportor que baja en el pull lleva esas tres claves
-- ----------------------------------------------------------------------------

-- Igual que en 0198 (ubicacion.unida_a_id de 0051 y producto.tipo), más la beca de campania_colportor. El alias de la tabla es `t` en todos los que la
-- usan (pull, push). create or replace conserva privilegios.
create or replace function sync.expresion_json(p_tabla regclass)
returns text
language sql
stable
set search_path = ''
as $$
  select case when p_tabla = 'public.campania_colportor'::regclass then '(' else '' end
         || 'jsonb_build_object(' || string_agg(
           format('%L, %s', c.attname,
             case when c.atttypid = 'pg_catalog.numeric'::regtype
                  then format('(t.%I)::text', c.attname)
                  else format('t.%I', c.attname) end),
           ', ' order by c.attnum)
         || case when p_tabla = 'public.ubicacion'::regclass
                 then ', ''unida_a_id'', public.ubicacion_unida_a(t.id)'
                 when p_tabla = 'public.producto'::regclass
                 then ', ''tipo'', public.tipo_de_categoria(t.categoria)'
                 else '' end
         || ')'
         || case when p_tabla = 'public.campania_colportor'::regclass
                 then ' || public.beca_de_mi_inscripcion(t.id))'
                 else '' end
  from pg_catalog.pg_attribute c
  where c.attrelid = p_tabla
    and c.attnum > 0
    and not c.attisdropped
    and c.attname::text <> 'xmin_w';
$$;

comment on function sync.expresion_json(regclass) is
  'Serializa una fila a jsonb con los numeric como texto. Se usa con execute format(); los '
  'nombres salen del catálogo y pasan por %I, así que no hay inyección posible. La fila de ubicacion '
  'suma unida_a_id (0051): a qué ubicación se unió, o null; no es una columna. La de producto suma `tipo` (0198): el tipo '
  'heredado derivado de la categoría, mientras la tabla local del teléfono lo exija. La de campania_colportor suma '
  'compra_ces, libros_faltantes y libros_de_la_compra (0231): la beca calculada de la inscripción propia; tampoco son columnas.';

-- ----------------------------------------------------------------------------
-- 3. Lo que mueve esos números toca la inscripción, para que el delta la lleve
-- ----------------------------------------------------------------------------

-- Sin cambiar ningún valor: tg_auditoria_update sube sync_version y xmin_w. Si la inscripción ya se tocó en esta transacción no
-- hace falta tocarla de nuevo (0051). Interna: la llaman triggers DEFINER.
create function public.avisar_la_beca_al_telefono(p_colportor_id uuid, p_campania_id uuid)
returns void
language sql
volatile
security definer
set search_path = ''
as $$
  update public.campania_colportor cc
     set updated_at = cc.updated_at
   where cc.usuario_id = p_colportor_id
     and cc.campania_id = p_campania_id
     and cc.xmin_w is distinct from pg_current_xact_id();
$$;

comment on function public.avisar_la_beca_al_telefono(uuid, uuid) is
  'Toca la inscripción (colportor, campaña) sin cambiar ningún valor para que su xmin_w avance y el pull vuelva a llevar la beca '
  'calculada (0231). Si ya se tocó en la misma transacción, no hace nada. Interna.';

revoke all on function public.avisar_la_beca_al_telefono(uuid, uuid) from public, anon, authenticated, service_role;

-- 3.1. Un pedido que entra o sale de RECIBIDO, se da de baja o cambia de fecha o de colportor.
create function public.tg_pedido_avisa_la_beca_al_telefono()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.estado = 'RECIBIDO' and old.deleted_at is null then
    perform public.avisar_la_beca_al_telefono(old.colportor_id, public.campania_del_ticket(old.colportor_id, old.fecha_pedido));
  end if;
  if new.estado = 'RECIBIDO' and new.deleted_at is null then
    perform public.avisar_la_beca_al_telefono(new.colportor_id, public.campania_del_ticket(new.colportor_id, new.fecha_pedido));
  end if;
  return null;
end;
$$;

comment on function public.tg_pedido_avisa_la_beca_al_telefono() is
  'AFTER INSERT / UPDATE OF estado, deleted_at, fecha_pedido, colportor_id de pedido_casa_editora cuando el pedido está o estaba '
  'RECIBIDO: toca la inscripción de la campaña del pedido para que baje la compra a la CES nueva (0231).';

revoke all on function public.tg_pedido_avisa_la_beca_al_telefono() from public, anon, authenticated, service_role;

create trigger pedido_avisa_la_beca_al_telefono_alta
  after insert on public.pedido_casa_editora
  for each row
  when (new.estado = 'RECIBIDO')
  execute function public.tg_pedido_avisa_la_beca_al_telefono();

create trigger pedido_avisa_la_beca_al_telefono
  after update of estado, deleted_at, fecha_pedido, colportor_id on public.pedido_casa_editora
  for each row
  when (new.estado = 'RECIBIDO' or old.estado = 'RECIBIDO')
  execute function public.tg_pedido_avisa_la_beca_al_telefono();

-- 3.2. Una línea de un pedido ya RECIBIDO que cambia lo que cuenta en la compra.
create function public.tg_pedido_item_avisa_la_beca_al_telefono()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pedido record;
begin
  select p.colportor_id, p.fecha_pedido
    into v_pedido
    from public.pedido_casa_editora p
   where p.id = new.pedido_id and p.estado = 'RECIBIDO' and p.deleted_at is null;
  if found then
    perform public.avisar_la_beca_al_telefono(v_pedido.colportor_id, public.campania_del_ticket(v_pedido.colportor_id, v_pedido.fecha_pedido));
  end if;
  return null;
end;
$$;

comment on function public.tg_pedido_item_avisa_la_beca_al_telefono() is
  'AFTER INSERT / UPDATE OF cantidad, cantidad_autorizada, cantidad_recibida, precio_unitario, producto_id, deleted_at de '
  'pedido_item: si el pedido ya está RECIBIDO, toca la inscripción de su campaña (0231). Con el pedido sin recibir no hace '
  'nada: cuando pase a RECIBIDO lo avisa el trigger del pedido.';

revoke all on function public.tg_pedido_item_avisa_la_beca_al_telefono() from public, anon, authenticated, service_role;

create trigger pedido_item_avisa_la_beca_al_telefono
  after insert or update of cantidad, cantidad_autorizada, cantidad_recibida, precio_unitario, producto_id, deleted_at
  on public.pedido_item
  for each row execute function public.tg_pedido_item_avisa_la_beca_al_telefono();

-- 3.3. Un producto que pasa a ser o deja de ser bonificable.
create function public.tg_producto_avisa_la_beca_al_telefono()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.campania_colportor cc
     set updated_at = cc.updated_at
   where cc.xmin_w is distinct from pg_current_xact_id()
     and exists (select 1
                   from public.pedido_casa_editora p
                   join public.pedido_item i on i.pedido_id = p.id and i.deleted_at is null
                  where i.producto_id = new.id
                    and p.estado = 'RECIBIDO' and p.deleted_at is null
                    and p.colportor_id = cc.usuario_id
                    and public.campania_del_ticket(p.colportor_id, p.fecha_pedido) = cc.campania_id);
  return null;
end;
$$;

comment on function public.tg_producto_avisa_la_beca_al_telefono() is
  'AFTER UPDATE OF es_bonificable de producto (cuando cambia): toca las inscripciones con pedidos RECIBIDO de ese producto, '
  'porque la compra a la CES solo cuenta bonificables (0231).';

revoke all on function public.tg_producto_avisa_la_beca_al_telefono() from public, anon, authenticated, service_role;

create trigger producto_avisa_la_beca_al_telefono
  after update of es_bonificable on public.producto
  for each row
  when (old.es_bonificable is distinct from new.es_bonificable)
  execute function public.tg_producto_avisa_la_beca_al_telefono();

-- 3.4. El valor del combo cambia: cambian los libros de todas las inscripciones.
create function public.tg_parametro_combo_avisa_la_beca_al_telefono()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.campania_colportor cc
     set updated_at = cc.updated_at
   where cc.deleted_at is null
     and cc.xmin_w is distinct from pg_current_xact_id();
  return null;
end;
$$;

comment on function public.tg_parametro_combo_avisa_la_beca_al_telefono() is
  'AFTER INSERT / UPDATE OF valor, deleted_at de parametro_global cuando la clave es valor_combo_beca: toca todas las '
  'inscripciones vivas, porque cambian los libros que faltan y los de la compra (0231).';

revoke all on function public.tg_parametro_combo_avisa_la_beca_al_telefono() from public, anon, authenticated, service_role;

create trigger parametro_combo_avisa_la_beca_al_telefono
  after insert or update of valor, deleted_at on public.parametro_global
  for each row
  when (new.clave = 'valor_combo_beca')
  execute function public.tg_parametro_combo_avisa_la_beca_al_telefono();

-- ----------------------------------------------------------------------------
-- 4. Las inscripciones que ya estaban vuelven a bajar una vez, con las claves nuevas
-- ----------------------------------------------------------------------------

update public.campania_colportor cc
   set updated_at = cc.updated_at
 where cc.deleted_at is null;
