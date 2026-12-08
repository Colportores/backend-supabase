-- ============================================================================
-- 0226 · Los libros a elegir de un combo valen EXACTAMENTE el precio de venta que fija la colección
--        (backend-supabase#360, HU-CAT-009 y HU-VEN-001; pedido de Cristian del 08/12 y su corrección
--        del mismo día, p261208-03 y p261208-04)
--
-- «Pamplona» deja elegir un libro de $U 4.300; «Receta/Hábitos», uno de $U 2.814. Quien vende elige el
-- libro dentro de ESE precio. Hoy los N libros se elegían de todo el catálogo.
--
-- ## Qué había (la verificación que pide el issue)
--
--   · Nada lo restringía. La 0071 dice a propósito que `venta_item.componentes` NO se valida contra
--     el catálogo («ni que respete libros_a_elegir»: la venta se hace sin conexión y una venta hecha
--     nunca se rechaza por el catálogo). No hay trigger, CHECK ni RPC que mire qué libros se eligen,
--     ni en la venta ni en el sync. Esta migración es la primera regla sobre lo elegido.
--   · Qué columna es cada precio (no están mezclados): el precio de VENTA (lo que paga quien compra al
--     colportor y lo que figura en la venta: `venta_item.precio_unitario`) sale de
--     `precio_por_ciudad.precio_venta` (el de la ciudad de la campaña) o, si no hay, de
--     `precio_general.precio_venta`, y lo resuelve `precio_vigente()` (0034). El precio de COMPRA
--     (lo que el colportor le paga a la casa editora) es `producto.precio_base_compra` y solo lo usan
--     pedidos, transferencias y becas. Esta migración mira solo el de venta.
--
-- ## Qué cambia
--
--   1. `coleccion.precio_de_los_libros_a_elegir` (integer, centavos, opcional). El precio de venta
--      EXACTO que tiene que tener cada libro que se elige en esa colección: «Pamplona» 430000,
--      «Receta/Hábitos» 281400. Forma elegida (a criterio del implementador, dice el issue): una
--      columna en la colección y no una tabla `coleccion_elegible`, porque la lista de libros no hay
--      que mantenerla: cuando Administración cambia el precio de un libro, el libro entra o sale
--      solo de los elegibles. La igualdad es exacta (no «hasta»), como corrigió Cristian.
--        · Sin valor (null) = la colección no restringe: así quedan todas las colecciones de hoy
--          (ninguna fila se toca) y colportores-produccion las carga con el precio cuando quiera.
--        · CHECK `coleccion_precio_de_los_libros_a_elegir_forma`: null o >= 0.
--        · CHECK `coleccion_precio_de_los_libros_solo_si_elige`: solo una colección que deja elegir
--          libros (`libros_a_elegir > 0`) puede llevarlo.
--        · Baja al teléfono con el resto de la colección: el pull serializa todas las columnas de la
--          tabla (`sync.expresion_json`). El teléfono ya tiene `precio_general` y `precio_por_ciudad`
--          (0144), así que arma la lista de elegibles con lo que baja: los libros cuyo precio de
--          venta vigente en su ciudad es igual a este.
--
--   2. Trigger AFTER `venta_item_libros_a_elegir_del_precio` (alta, o cambio de `componentes`,
--      `coleccion_id`, `venta_id` o `deleted_at`), SECURITY DEFINER. Con la venta del ítem y la
--      colección con precio, mira cada libro ELEGIDO y rechaza con 23514 (el push lo devuelve
--      `invalid`) al que no vale exactamente ese precio de venta.
--        · Lo ELEGIDO = los productos de `componentes` que NO son ni fueron parte fija del combo
--          (ninguna fila de `producto_coleccion` de esa colección, viva o dada de baja). La
--          composición fija de HOY no sirve para juzgar una venta hecha con la de antes (la 0056
--          deja subir y bajar `cantidad`): por eso un producto que es o fue fijo no se juzga nunca,
--          ni en la cantidad que traía. Consecuencia aceptada: elegir otra vez un libro fijo del
--          combo no se controla. Lo fijo nunca se rechaza.
--        · El precio que rige es el de venta del libro, en la ciudad de la venta y el día de la
--          venta (`hoy_montevideo(venta.fecha)`, el mismo día de Montevideo de los precios): la ciudad
--          sale de la casa de la venta (espacio_persona → espacio → ubicacion) y la campaña de
--          `campania_del_ticket(colportor, fecha)`. Un libro sin precio de venta ahí no se ofrece
--          (R-CT05): tampoco vale.
--        · Si el servidor no puede saber la ciudad de la campaña de esa venta (el colportor no estaba
--          inscripto ese día, o la ciudad no es de esa campaña), NO rechaza: sin contexto no hay un
--          precio que comparar, y una venta hecha no se pierde por un dato que el servidor no tiene
--          (pendiente §2 del archivo de esta entrega).
--        · NO mira cuántos libros se eligieron (`libros_a_elegir`) ni que existan: eso sigue como en
--          la 0071.
--        · No se vuelve a evaluar al tocar otra columna del ítem ni al cambiar el precio del libro
--          después: la venta ya hecha conserva su historia.
--
-- ## Los datos
--
-- Solo se suma una columna opcional (null) y dos CHECK que ninguna fila cumple menos: ninguna fila se
-- reescribe, ninguna sube de versión de sync ni se rechaza. El trigger rige para ventas nuevas o
-- corregidas.
--
-- ## Para otros repos
--
--   · front-colportores-mobile (issue hermano): el selector del combo muestra solo los libros cuyo
--     precio de venta vigente en la ciudad es `coleccion.precio_de_los_libros_a_elegir`; sin valor,
--     todos, como hasta hoy. La tabla local `coleccion` suma la columna (opcional).
--   · colportores-produccion: cargar `precio_de_los_libros_a_elegir` en «Pamplona» y «Receta/Hábitos»
--     (centavos: el mismo entero de `precio_general.precio_venta`).
--   · docs-organizacion: `esquema-datos.md` (coleccion), HU-CAT-009, HU-VEN-001 y contrato de sync §2
--     (payload de `coleccion`); la nota de «No se valida contra el catálogo» (esquema, venta_item).
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. El precio de venta de los libros a elegir
-- ----------------------------------------------------------------------------

alter table public.coleccion
  add column precio_de_los_libros_a_elegir integer;

alter table public.coleccion
  add constraint coleccion_precio_de_los_libros_a_elegir_forma
  check (precio_de_los_libros_a_elegir is null or precio_de_los_libros_a_elegir >= 0);

alter table public.coleccion
  add constraint coleccion_precio_de_los_libros_solo_si_elige
  check (precio_de_los_libros_a_elegir is null or libros_a_elegir > 0);

comment on column public.coleccion.precio_de_los_libros_a_elegir is
  'El precio de VENTA exacto (centavos, el de precio_por_ciudad o precio_general) que tiene que tener cada '
  'libro que se elige en este combo: «Pamplona» 430000. Solo con libros_a_elegir > 0. null = no restringe '
  '(0226, backend-supabase#360). Lo que se elige al vender queda en venta_item.componentes y el servidor '
  'rechaza (23514) un libro con otro precio de venta.';

-- ----------------------------------------------------------------------------
-- 2. La validación al registrar la venta
-- ----------------------------------------------------------------------------

create function public.tg_venta_item_libros_a_elegir_del_precio()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_precio     integer;
  v_colportor  uuid;
  v_fecha      timestamptz;
  v_ciudad     uuid;
  v_campania   uuid;
  v_cc         uuid;
  v_dia        date;
  v_libro      record;
  v_vigente    integer;
begin
  -- Solo un ítem de combo vivo, y solo si cambió algo que importa: al tocar otra columna (o al reenviar
  -- la misma fila) la venta ya hecha no se vuelve a juzgar con los precios de hoy.
  if new.deleted_at is not null or new.coleccion_id is null or new.componentes is null then
    return null;
  end if;
  if tg_op = 'UPDATE'
     and old.deleted_at is null
     and new.componentes is not distinct from old.componentes
     and new.coleccion_id is not distinct from old.coleccion_id
     and new.venta_id is not distinct from old.venta_id then
    return null;
  end if;

  select c.precio_de_los_libros_a_elegir into v_precio
    from public.coleccion c
   where c.id = new.coleccion_id;
  if v_precio is null then
    return null;
  end if;

  -- El contexto de los precios: la ciudad de la casa de la venta, en la campaña que cubría al
  -- colportor ese día.
  select v.colportor_id, v.fecha, u.ciudad_id
    into v_colportor, v_fecha, v_ciudad
    from public.venta v
    join public.espacio_persona ep on ep.id = v.espacio_persona_id
    join public.espacio e on e.id = ep.espacio_id
    join public.ubicacion u on u.id = e.ubicacion_id
   where v.id = new.venta_id;
  if not found then
    return null;
  end if;

  v_campania := public.campania_del_ticket(v_colportor, v_fecha);
  if v_campania is null then
    return null;
  end if;
  select cc.id into v_cc
    from public.campania_ciudad cc
   where cc.campania_id = v_campania
     and cc.ciudad_id = v_ciudad
     and cc.deleted_at is null;
  if v_cc is null then
    return null;
  end if;
  v_dia := public.hoy_montevideo(v_fecha);

  -- Cada producto de la venta que no es ni fue parte fija del combo: los elegidos.
  for v_libro in
    select distinct x.producto_id
      from jsonb_to_recordset(new.componentes) as x(producto_id uuid, cantidad bigint)
     where not exists (select 1
                         from public.producto_coleccion pc
                        where pc.coleccion_id = new.coleccion_id
                          and pc.producto_id = x.producto_id)
     order by x.producto_id
  loop
    select pv.precio_venta into v_vigente
      from public.precio_vigente(v_cc, v_libro.producto_id, null, v_dia) pv;
    if v_vigente is distinct from v_precio then
      raise exception 'Elegiste un libro que no vale $U % (los libros de esta colección tienen que costar exactamente eso). Cambialo por uno de ese precio y guardá la venta de nuevo.',
                      (v_precio / 100) || ',' || lpad((v_precio % 100)::text, 2, '0')
        using errcode = '23514',
              hint = 'El precio que cuenta es el de venta del libro en la ciudad de la venta, el día de la venta.';
    end if;
  end loop;

  return null;
end;
$$;

comment on function public.tg_venta_item_libros_a_elegir_del_precio() is
  'AFTER de fila sobre venta_item (alta, o cambio de componentes, coleccion_id, venta_id o deleted_at) (0226, '
  'backend-supabase#360): si la colección del ítem tiene precio_de_los_libros_a_elegir, cada libro ELEGIDO '
  '(lo de componentes que no es ni fue parte fija del combo) tiene que valer exactamente ese precio de '
  'venta (precio_vigente en la ciudad y el día de la venta); si no, 23514. Sin ciudad de campaña para la '
  'venta no rechaza. DEFINER: lee catálogo, venta y precios sin importar la RLS de quien sube.';

revoke all on function public.tg_venta_item_libros_a_elegir_del_precio()
  from public, anon, authenticated, service_role;

create trigger venta_item_libros_a_elegir_del_precio
  after insert or update of componentes, coleccion_id, venta_id, deleted_at on public.venta_item
  for each row execute function public.tg_venta_item_libros_a_elegir_del_precio();
