-- ============================================================================
-- 0221 · El pedido autorizado se confirma como recibido, y el coordinador carga pedidos a nombre del colportor
--        (backend-supabase#350, BACK-HU-STK-001 y BACK-HU-STK-009; docs-organizacion#249; panel: front-coordinadores-web#94 y #248)
--
-- Origen: decisiones de Cristian del 03/12 (sesión de diseño de la vista 35: el pedido usa tres estados, «Por autorizar →
-- Autorizado → Recibido»; `DESPACHADO` queda en el esquema y en el código, sin usar) y del 04/12 (el pedido que el
-- coordinador carga a nombre del colportor se autoriza en el mismo paso: Borrador → Autorizado, sin pasar por «Por
-- autorizar»), más las decisiones del orquestador del 04/12 por la regla R7 (el diseño 35 B·01 a B·04, aprobado en
-- docs-organizacion#255): el borrador no suma deuda ni lo ve la colportora, se edita y se elimina con baja lógica, y el
-- «Deshacer» del alta vuelve a Borrador.
--
-- ## 1. Confirmar lo recibido desde AUTORIZADO (HU-STK-009; lo que hizo la 0216)
--
-- El caso: Valentina tiene un pedido Autorizado y le llegan los libros. Los cuenta en el celular y toca «Confirmar lo
-- recibido», aunque no tenga señal. La 0216 lo rechazaba con `RC001` porque el pedido no estaba `DESPACHADO`, y nadie lo
-- marca despachado (el despacho de la casa editora va por fuera de la app).
--
--   · El push acepta `pedido_casa_editora.estado = RECIBIDO` desde `AUTORIZADO` y desde `DESPACHADO`, con las mismas
--     reglas de la 0216: solo la dueña, sin comparar `sync_version`, las líneas `{id, cantidad_recibida}` antes que el
--     pedido, cada línea de 0 a lo autorizado (`cantidad_autorizada` o, si está vacía, `cantidad`), idempotente con la
--     misma cantidad, `RC002` si falta contar una línea, `RC003` si pasa de lo autorizado, `RC004` si la hora no es
--     creíble.
--   · `pedido_item.cantidad_recibida` se acepta en las líneas de un pedido `AUTORIZADO` (antes solo `DESPACHADO`).
--   · `RC001` pasa a ser «el pedido no está AUTORIZADO ni DESPACHADO»: todavía por autorizar, rechazado, cancelado o
--     (en la línea) ya recibido. En un pedido en borrador la colportora no llega ni a verlo.
--   · `DESPACHADO` sigue en el `CHECK` del estado y en el código: `AUTORIZADO → DESPACHADO → RECIBIDO` sigue andando para un
--     pedido que ya esté despachado.
--   · Al pasar a `RECIBIDO` desde `AUTORIZADO` pasa lo mismo que desde `DESPACHADO` (los triggers de 0216 miran la
--     transición a RECIBIDO, no el estado de partida): `recibido_en`, `monto_faltante`, el `movimiento_stock`
--     `ENTRADA_PEDIDO` por línea con algo recibido, el stock y el evento `pedido_recibido` en `audit_log`. La segunda
--     recepción (0217/0218) y `decidir_lo_que_no_llego` no cambian.
--   · `recibido_en` en un pedido sin `despachado_en`: ni más de 5 minutos en el futuro y, solo si el pedido tiene
--     `despachado_en`, no anterior a él. Contra qué se mide sin despacho está pendiente (docs-organizacion#249, P1:
--     `~/.claude/orgs/colportores/estado/pendientes/docs-organizacion-249-impl-261204-0015.md`); hasta la decisión no corta
--     la confirmación.
--
-- ## 2. El alta del coordinador a nombre del colportor (HU-STK-001)
--
-- El caso: Joaquín le pidió libros por teléfono a su coordinadora, Laura. Ella carga el pedido en el panel a nombre de él
-- (vista 35, «+ Cargar pedido») y lo autoriza en el mismo paso, o lo guarda como borrador si todavía no lo termina.
--
--   cargar_pedido_a_nombre_del_colportor(p_colportor_id, p_lineas, p_nota, p_autorizar, p_pedido_id)
--     -> (pedido_id, numero, estado, monto_total, monto_autorizado, limite_deuda, supera_limite_por, cargado_en,
--         decidido_en, deshacer_hasta, ya_estaba)
--   eliminar_borrador_de_pedido(p_pedido_id) -> (pedido_id, ya_estaba)
--   colportores_para_pedir(p_campania_id) -> a quién se puede pedir, con su cuenta y su stock
--   productos_para_pedir() -> qué se puede pedir, con el costo de la casa editora
--
--   · `p_lineas` = `[{"producto_id": uuid, "cantidad": 1..9999}]`, sin repetir producto y al menos una. Un combo no es un
--     producto: no se pide. El costo de cada línea es la foto de `producto.precio_base_compra` (nadie lo tipea) y la
--     base calcula `monto_total` y `excede_limite` (el límite de deuda solo avisa: R-ST06).
--   · `p_nota` es opcional (hasta 500 caracteres, recortada; en blanco = sin nota): «me lo pidió por teléfono». Queda en el
--     pedido (`pedido_casa_editora.nota`, del servidor: el teléfono no la escribe).
--   · Sin `p_pedido_id` crea un pedido nuevo: `origen = COORDINADOR`, `coordinador_id` = quien lo carga, `BORRADOR`.
--     Con `p_pedido_id` vuelve a guardar ese borrador (otro colportor, otras líneas, otra nota) o lo autoriza.
--     `fecha_pedido` es la del último guardado.
--   · `p_autorizar = true` lo autoriza en el mismo paso: `BORRADOR → AUTORIZADO` sin pasar por `PENDIENTE_AUTORIZACION`;
--     `monto_autorizado = monto_total` (acá no se reduce: la reducción es de lo que pide el colportor), suma la deuda del
--     colportor con la casa editora y deja el evento `pedido_autorizado` en `audit_log`. Un reintento de quien ya lo
--     autorizó con las mismas líneas devuelve `ya_estaba = true` sin sumar la deuda de nuevo.
--   · Un borrador NO suma deuda y la colportora NO lo ve: la política de lectura de `pedido_casa_editora` lo oculta a su
--     dueña, así que el pull no lo baja (y el de sus líneas tampoco). Cuando se autoriza, baja con el pull como cualquier
--     pedido y ella lo confirma como recibido desde el celular igual que uno suyo.
--   · Permiso: ADMIN, o COORDINADOR de la campaña a la que pertenece el colportor inscripto (el mismo permiso que
--     autorizar, con la campaña abierta para escribir). `eliminar_borrador_de_pedido` y volver a guardar un borrador piden
--     lo mismo sobre el colportor del borrador.
--   · `eliminar_borrador_de_pedido`: solo un borrador del coordinador; la baja es lógica (`deleted_at` del pedido y de sus
--     líneas, no se borra ninguna fila) y deja el evento `pedido_borrador_eliminado`. Uno ya autorizado no se elimina.
--   · `deshacer_decision_de_pedido` (0112): un pedido con `origen = COORDINADOR` vuelve a `BORRADOR`, no a
--     `PENDIENTE_AUTORIZACION`. Resta la deuda que había sumado, borra `cantidad_autorizada` y `monto_autorizado`, y la
--     colportora deja de verlo. El del colportor sigue volviendo a `PENDIENTE_AUTORIZACION`. Mismo plazo (8 s) y mismo
--     permiso (solo quien lo decidió).
--   · `pedidos_de_campania`: lista también los `BORRADOR` que cargó quien llama (la pestaña «Borradores»; solo la lee el
--     panel) y suma `nota` al final. `pedido_contexto`: `deuda_con_pedido` y `supera_limite_por` también en `BORRADOR`.
--   · `colportores_para_pedir(campania)`: los colportores inscriptos (sin baja) de la campaña, con ciudad, deuda actual,
--     por cobrar, libros por entregar, último depósito, stock (jsonb) y el límite de la campaña.
--     `productos_para_pedir()`: productos vivos con `precio_base_compra`.
--
-- ## Errores nuevos (todos con mensaje que dice qué hacer)
--
--   42501 sin permiso (sin sesión, colportor, coordinador ajeno, campaña ya cerrada para escribir)
--   PE001 el pedido no existe · PE005 ya no se puede deshacer (0112)
--   PE010 el colportor no está inscripto (sin baja) en una campaña, o no existe
--   PE011 las líneas no sirven (forma, sin líneas, producto repetido, cantidad fuera de 1 a 9999, producto que no está en el
--         catálogo o sin precio de compra)
--   PE012 la nota pasa de 500 caracteres
--   PE013 el pedido no es un borrador del coordinador (ya se autorizó, lo armó el colportor, o ya siguió su camino)
--
-- ## Los datos
--
-- Suma una columna opcional (`pedido_casa_editora.nota`), cambia una política de lectura (la dueña no lee sus borradores:
-- no existía ninguno) y reemplaza funciones. Ninguna fila cambia. Lo prueba supabase/tests_migracion/0221_ok.
--
-- ## Para otros repos
--
--   · front-coordinadores-web#248 (vista 35, 35 B·01 a B·04): las cinco piezas del panel.
--       (a) cargar a nombre del colportor, borrador o autorizado en el mismo paso: `cargar_pedido_a_nombre_del_colportor`
--           (`p_autorizar` false/true; devuelve número, estado y hasta cuándo se puede deshacer);
--       (b) volver a guardar o autorizar un borrador: la misma RPC con `p_pedido_id`;
--       (c) eliminar un borrador: `eliminar_borrador_de_pedido`;
--       (d) leer los borradores: `pedidos_de_campania` (estado `BORRADOR`, `origen = COORDINADOR`; solo los que cargó quien
--           llama) y su detalle con `pedido_lineas` y `pedido_contexto`;
--       (e) a quién y qué se puede pedir: `colportores_para_pedir(campania)` y `productos_para_pedir()`.
--     «Deshacer · 8 s» del alta: `deshacer_decision_de_pedido` (devuelve `BORRADOR`).
--     Códigos nuevos: PE010 a PE013.
--   · front-colportores-mobile#842: la colportora no recibe los borradores en el pull (se filtra acá, no en el teléfono).
--     Si un teléfono bajó el pedido autorizado dentro de los 8 s del «Deshacer» y después el coordinador lo deshizo, la fila
--     queda en el teléfono hasta que el motor la reemplace: la baja no viaja porque la política la esconde.
--   · docs-organizacion#258: esquema-datos.md y contrato-sync-engine.md (columna `nota`, estados de partida de RECIBIDO,
--     `RC001`, las cuatro RPC nuevas, `deshacer_decision_de_pedido`, `pedidos_de_campania` y `pedido_contexto`).
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Confirmar lo recibido desde AUTORIZADO
-- ----------------------------------------------------------------------------

-- Cuerpo de 0216 con un cambio: el pedido pasa a RECIBIDO desde AUTORIZADO o DESPACHADO. La hora que dice el teléfono no
-- puede ser futura ni anterior al despacho si el pedido lo tiene (un pedido que no pasó por el despacho no tiene contra
-- qué medirse por abajo: pendiente docs-organizacion#249 P1).
create or replace function public.tg_pedido_casa_editora_cancelar_del_cliente()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if new.deleted_at is distinct from old.deleted_at then
    raise exception 'Un pedido no se borra: se cancela mientras esté por autorizar.'
      using errcode = '42501';
  end if;

  -- Sin cambio de estado, la hora de recepción no se toca (un reintento con otra hora deja la primera).
  if new.estado is not distinct from old.estado then
    new.recibido_en := old.recibido_en;
    return new;
  end if;

  -- La hora de recepción solo viaja al confirmar lo recibido.
  if new.estado <> 'RECIBIDO' then
    new.recibido_en := old.recibido_en;
  end if;

  -- Confirmar lo recibido (0216, 0221): desde AUTORIZADO o DESPACHADO y con todas las líneas contadas. Lo recibido y la
  -- diferencia los calcula el servidor (tg_pedido_casa_editora_marcas_de_la_entrega) y entra al stock al terminar.
  if new.estado = 'RECIBIDO' then
    if old.estado not in ('AUTORIZADO', 'DESPACHADO') then
      if old.estado in ('RECHAZADO', 'CANCELADO') then
        raise exception 'Este pedido está %: no hay nada que recibir.',
                        case old.estado when 'RECHAZADO' then 'rechazado' else 'cancelado' end
          using errcode = 'RC001';
      end if;
      raise exception 'Este pedido todavía no está autorizado, así que no se puede confirmar lo recibido. Esperá a que tu coordinador lo autorice.'
        using errcode = 'RC001';
    end if;
    -- La hora que el teléfono dice (0216, mapa §2): creíble o RC004. Sin hora, la pone el servidor. Sin tope contra la hora
    -- en que sube: un teléfono sin señal durante días confirma igual. Contra el despacho solo si el pedido lo tiene.
    if new.recibido_en is not null
       and (new.recibido_en > now() + interval '5 minutes'
            or new.recibido_en < old.despachado_en) then
      raise exception 'La hora en que confirmaste lo recibido no es válida (no puede ser futura ni anterior al despacho del pedido). Revisá la fecha y la hora de tu teléfono y volvé a confirmar.'
        using errcode = 'RC004';
    end if;
    if exists (select 1 from public.pedido_item i
                where i.pedido_id = new.id and i.deleted_at is null and i.cantidad_recibida is null) then
      raise exception 'Falta contar algún producto del pedido. Contá todos y volvé a confirmar lo recibido.'
        using errcode = 'RC002';
    end if;
    return new;
  end if;

  if new.estado <> 'CANCELADO' then
    raise exception 'Desde el teléfono un pedido solo se puede cancelar o confirmar como recibido.'
      using errcode = '42501';
  end if;

  if old.estado in ('AUTORIZADO', 'DESPACHADO', 'RECIBIDO') then
    raise exception 'Tu coordinador ya autorizó este pedido: pedile a él que lo cancele.'
      using errcode = '42501';
  elsif old.estado <> 'PENDIENTE_AUTORIZACION' then
    raise exception 'Este pedido ya no se puede cancelar: ya no está por autorizar.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

comment on function public.tg_pedido_casa_editora_cancelar_del_cliente() is
  'BEFORE UPDATE de pedido_casa_editora, solo para authenticated (0124, 0216, 0221): el teléfono solo cancela un pedido por '
  'autorizar (no lo borra; uno autorizado lo cancela el coordinador, 42501) o confirma como recibido uno AUTORIZADO o '
  'DESPACHADO con todas sus líneas contadas (RC001 si no está en ninguno de los dos, RC002 si falta contar una línea) y la '
  'hora de recepción del teléfono (RC004 si es futura o anterior al despacho, cuando el pedido lo tiene; sin tope contra la '
  'hora de subida). El servidor no pasa por acá.';

-- ¿Se puede confirmar lo recibido de una línea de este pedido de QUIEN LLAMA? null si sí; AJENO si es de otra o no
-- existe; ESTADO si no está AUTORIZADO ni DESPACHADO. Candado compartido sobre el pedido hasta el final de la
-- transacción: la coordinadora que lo cancela a la vez espera a que la línea quede, o la línea ve el pedido ya cambiado.
-- Volátil por el candado.
create or replace function public.pedido_no_acepta_lo_recibido(p_pedido_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_dueno   uuid;
  v_estado  text;
begin
  select p.colportor_id, p.estado into v_dueno, v_estado
    from public.pedido_casa_editora p
   where p.id = p_pedido_id and p.deleted_at is null
     for share;
  if v_dueno is null or v_dueno is distinct from (select auth.uid()) then
    return 'AJENO';
  end if;
  if v_estado not in ('AUTORIZADO', 'DESPACHADO') then
    return 'ESTADO';
  end if;
  return null;
end;
$$;

comment on function public.pedido_no_acepta_lo_recibido(uuid) is
  'null si de este pedido de quien llama (auth.uid()) se puede confirmar lo recibido de una línea (está AUTORIZADO o '
  'DESPACHADO); AJENO si es de otra o no existe; ESTADO si no está en ninguno de los dos (0216, 0221). Candado compartido '
  'sobre el pedido. Interna: la llama el trigger de pedido_item.';

revoke all on function public.pedido_no_acepta_lo_recibido(uuid) from public, anon, authenticated, service_role;
grant execute on function public.pedido_no_acepta_lo_recibido(uuid) to authenticated;

-- Cuerpo de 0218 con un cambio: el aviso de RC001 ya no dice «despachado» (el pedido se confirma desde AUTORIZADO).
create or replace function public.tg_pedido_item_recibido_del_cliente()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_motivo     text;
  v_despachada integer;
  v_faltaba    integer;
  v_despacho   timestamptz;
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if new.pedido_id is distinct from old.pedido_id
     or new.producto_id is distinct from old.producto_id
     or new.cantidad is distinct from old.cantidad
     or new.deleted_at is distinct from old.deleted_at then
    raise exception 'Un producto de un pedido no se cambia ni se saca: solo se confirma lo que recibiste.'
      using errcode = '42501';
  end if;

  -- Lo que llegó después de la primera recepción (0217): el total, aparte de lo recibido.
  if new.cantidad_recibida_tarde is distinct from old.cantidad_recibida_tarde then
    if new.cantidad_recibida is distinct from old.cantidad_recibida then
      raise exception 'Lo que llegó después se confirma aparte de lo que recibiste: confirmá una cosa por vez.'
        using errcode = '42501';
    end if;
    -- Una cantidad negativa la frena el CHECK de la columna (23514).
    if new.cantidad_recibida_tarde < 0 then
      return new;
    end if;
    if new.cantidad_recibida_tarde is null
       or new.cantidad_recibida_tarde < coalesce(old.cantidad_recibida_tarde, 0) then
      raise exception 'Lo que llegó después de este producto ya está confirmado y no se baja. Si te equivocaste, avisale a tu coordinador.'
        using errcode = '42501';
    end if;

    v_motivo := public.pedido_no_acepta_lo_que_llego_tarde(old.pedido_id);
    if v_motivo = 'AJENO' then
      raise exception 'Ese pedido no es tuyo. Confirmá solo lo que llegó de tus pedidos.'
        using errcode = '42501';
    elsif v_motivo = 'NO_RECIBIDO' then
      raise exception 'Este pedido todavía no está recibido. Primero confirmá lo que recibiste y después, si algo llega más tarde, lo confirmás acá.'
        using errcode = 'RC005';
    end if;
    if old.cantidad_recibida is null then
      raise exception 'Este producto no estaba contado en lo que recibiste, así que no hay nada que haya llegado tarde. Avisale a tu coordinador.'
        using errcode = 'RC005';
    end if;

    -- La hora que el teléfono dice (0217, mapa §2, como recibido_en): creíble o RC004. Sin tope contra la hora en que sube.
    if new.recibido_tarde_en is not null and new.recibido_tarde_en is distinct from old.recibido_tarde_en then
      select p.despachado_en into v_despacho from public.pedido_casa_editora p where p.id = old.pedido_id;
      if new.recibido_tarde_en > now() + interval '5 minutes' or new.recibido_tarde_en < v_despacho then
        raise exception 'La hora en que confirmaste lo que llegó no es válida (no puede ser futura ni anterior al despacho del pedido). Revisá la fecha y la hora de tu teléfono y volvé a confirmar.'
          using errcode = 'RC004';
      end if;
    end if;

    v_faltaba := coalesce(old.cantidad_autorizada, old.cantidad) - old.cantidad_recibida;
    if new.cantidad_recibida_tarde > v_faltaba then
      if v_faltaba = 0 then
        raise exception 'De este producto no faltaba nada: no hay nada que confirmar como llegado.'
          using errcode = 'RC003';
      end if;
      raise exception 'No podés confirmar más de lo que faltaba: de este producto faltaban como máximo % en total.', v_faltaba
        using errcode = 'RC003';
    end if;
    return new;
  end if;

  -- Lo mismo otra vez (un reintento, o la fila tal como bajó): nada que validar.
  if new.cantidad_recibida is not distinct from old.cantidad_recibida then
    return new;
  end if;

  if old.cantidad_recibida is not null then
    raise exception 'Lo que recibiste de este producto ya está confirmado y después no se cambia. Si falta algo, avisale a tu coordinador.'
      using errcode = '42501';
  end if;

  v_motivo := public.pedido_no_acepta_lo_recibido(old.pedido_id);
  if v_motivo = 'AJENO' then
    raise exception 'Ese pedido no es tuyo. Confirmá solo lo que recibiste de tus pedidos.'
      using errcode = '42501';
  elsif v_motivo = 'ESTADO' then
    raise exception 'Este pedido no está autorizado, así que no se puede confirmar lo recibido de sus productos. Revisá cómo quedó en tus pedidos.'
      using errcode = 'RC001';
  end if;

  v_despachada := coalesce(old.cantidad_autorizada, old.cantidad);
  if new.cantidad_recibida > v_despachada then
    raise exception 'No podés confirmar más de lo que te mandaron: de este producto vinieron como máximo % en el pedido.', v_despachada
      using errcode = 'RC003';
  end if;
  return new;
end;
$$;

comment on function public.tg_pedido_item_recibido_del_cliente() is
  'BEFORE UPDATE de pedido_item, solo para authenticated (0216, 0217, 0218, 0221): el teléfono solo confirma '
  'cantidad_recibida de una línea de su pedido AUTORIZADO o DESPACHADO (RC001 si no está en ninguno de los dos), de 0 a lo '
  'autorizado (RC003 si pasa; 23514 si es negativa), una sola vez (42501 si ya estaba confirmada con otra cantidad; con '
  'la misma es idempotente); o, después, el total de lo que llegó tarde (cantidad_recibida_tarde) de una línea de su '
  'pedido RECIBIDO, haya decidido o no la coordinadora qué hacer con lo que faltó (RC005 si el pedido no está recibido o '
  'la línea no estaba contada), con una hora de llegada creíble si la manda (RC004), de 0 a lo que faltó de la línea '
  '(RC003 si pasa; 23514 si es negativo), sin bajar (42501). Nada más cambia. El servidor no pasa por acá.';

-- ----------------------------------------------------------------------------
-- 2. La nota del pedido y el borrador que la colportora no ve
-- ----------------------------------------------------------------------------

alter table public.pedido_casa_editora
  add column nota text;

alter table public.pedido_casa_editora
  add constraint pedido_casa_editora_nota_check
  check (nota is null or (nota ~ '[^\s​-‍﻿]' and length(nota) <= 500));

comment on column public.pedido_casa_editora.nota is
  'La nota opcional de quien cargó el pedido a nombre del colportor («me lo pidió por teléfono», 0221; canvas 35 B·01): hasta 500 '
  'caracteres, recortada, y null si está en blanco. Solo la escribe el servidor (cargar_pedido_a_nombre_del_colportor): el '
  'teléfono no la manda. Es texto libre: no se copia a audit_log.';

-- La nota es del servidor: se descarta del payload aunque el teléfono la mande tal como bajó del pull (los grants por columna
-- de 0124 tampoco se la abren).
update sync.entidad
   set columnas_servidor = columnas_servidor || array['nota']
 where nombre = 'pedido_casa_editora';

-- Un BORRADOR (lo que el coordinador todavía arma, 0221) no suma deuda y la colportora no lo ve: su política de lectura lo
-- esconde, así que no baja en el pull ni sus líneas (`pedido_item_select` mira el pedido con la misma política). El ADMIN y
-- quien coordina al colportor lo leen como antes.
drop policy pedido_casa_editora_select on public.pedido_casa_editora;

create policy pedido_casa_editora_select on public.pedido_casa_editora
  for select to authenticated
  using ((colportor_id = (select auth.uid()) and estado <> 'BORRADOR')
         or (select public.tiene_rol('ADMIN'))
         or public.coordina_al_colportor(colportor_id));

-- ----------------------------------------------------------------------------
-- 3. «Deshacer» el alta del coordinador vuelve a BORRADOR
-- ----------------------------------------------------------------------------

-- Cuerpo de 0112 con un cambio: un pedido con origen COORDINADOR vuelve a BORRADOR (lo que tenía antes de autorizar), no a
-- PENDIENTE_AUTORIZACION; el del colportor sigue volviendo a PENDIENTE_AUTORIZACION. Misma firma y mismos privilegios.
create or replace function public.deshacer_decision_de_pedido(p_pedido_id uuid)
returns table (pedido_id uuid, estado text, ya_estaba boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_pedido  public.pedido_casa_editora;
  v_vuelve  text;
begin
  v_pedido := public.pedido_para(p_pedido_id, true);

  -- Un reintento de deshacer: ya volvió a donde empieza y nadie lo volvió a decidir.
  if v_pedido.decidido_en is null
     and (v_pedido.estado = 'PENDIENTE_AUTORIZACION'
          or (v_pedido.estado = 'BORRADOR' and v_pedido.origen = 'COORDINADOR')) then
    return query select v_pedido.id, v_pedido.estado, true;
    return;
  end if;

  if v_pedido.estado not in ('AUTORIZADO', 'RECHAZADO') then
    raise exception 'Este pedido ya siguió su camino y no se puede deshacer. Recargá la bandeja para ver cómo quedó.'
      using errcode = 'PE005';
  end if;
  if v_pedido.decidido_por is distinct from auth.uid() then
    raise exception 'Solo quien decidió el pedido puede deshacerlo. Recargá la bandeja para ver cómo quedó.'
      using errcode = 'PE005';
  end if;
  if clock_timestamp() > v_pedido.decidido_en + public.plazo_para_deshacer_pedido()
                          + public.gracia_para_deshacer_pedido() then
    raise exception 'Pasaron más de 8 segundos: la decisión ya no se puede deshacer. Si hace falta, pedile al colportor que lo vuelva a pedir.'
      using errcode = 'PE005';
  end if;

  -- El pedido que cargó el coordinador no pasó por «Por autorizar»: vuelve a su borrador (0221).
  v_vuelve := case when v_pedido.origen = 'COORDINADOR' then 'BORRADOR' else 'PENDIENTE_AUTORIZACION' end;

  if v_pedido.estado = 'AUTORIZADO' then
    perform public.mover_deuda_casa_editora(v_pedido.colportor_id, -v_pedido.monto_autorizado);
    update public.pedido_item it
       set cantidad_autorizada = null
     where it.pedido_id = v_pedido.id and it.cantidad_autorizada is not null;
  end if;

  update public.pedido_casa_editora pe
     set estado = v_vuelve,
         monto_autorizado = null,
         motivo_rechazo = null,
         decidido_por = null,
         decidido_en = null
   where pe.id = v_pedido.id;

  perform auditoria.registrar(
    'pedido_decision_deshecha', 'pedido_casa_editora', v_pedido.id, v_pedido.colportor_id,
    jsonb_build_object('decision_deshecha', v_pedido.estado,
                       'vuelve_a', v_vuelve,
                       'monto_total', v_pedido.monto_total,
                       'monto_autorizado', v_pedido.monto_autorizado));

  return query select v_pedido.id, v_vuelve, false;
end;
$$;

comment on function public.deshacer_decision_de_pedido(uuid) is
  'Vista 35, HU-STK-003 (0112, backend-supabase#104, decisión «Reducir ped.» del 25/10; 0221, #350): vuelve atrás un pedido '
  'AUTORIZADO o RECHAZADO dentro de los 8 segundos de decidido y solo por quien lo decidió: el del colportor a '
  'PENDIENTE_AUTORIZACION, el que cargó el coordinador (origen COORDINADOR) a BORRADOR, y la colportora deja de verlo. Si '
  'estaba autorizado, resta de la deuda lo que sumó y borra las cantidades autorizadas; si estaba rechazado, borra el motivo. '
  'Deja el evento pedido_decision_deshecha en audit_log. Un reintento sobre un pedido ya deshecho devuelve ya_estaba = '
  'true. Errores: 42501; PE001; PE005 (fuera de plazo, ya siguió su camino o lo decidió otra persona).';

-- ----------------------------------------------------------------------------
-- 4. El borrador en la bandeja y en el contexto del panel
-- ----------------------------------------------------------------------------

-- Cuerpo de 0217 con tres cambios: salen también los BORRADOR que cargó quien llama (la pestaña «Borradores»; los de otro
-- coordinador no), `supera_limite_por` también en el borrador (como en un pedido por autorizar) y `nota` al final. Cambian
-- las columnas de salida: drop + create, con los privilegios de antes.
drop function public.pedidos_de_campania(uuid);

create function public.pedidos_de_campania(p_campania_id uuid)
returns table (pedido_id uuid, numero bigint, colportor_id uuid, nombre text, apellido text,
               ciudad_id uuid, ciudad_nombre text, departamento text, de_baja boolean,
               estado text, origen text, fecha_pedido timestamptz,
               productos integer, unidades integer, unidades_autorizadas integer,
               monto_total bigint, monto_autorizado bigint, excede_limite boolean,
               decidido_en timestamptz, motivo_rechazo text, deshacer_hasta timestamptz,
               limite_deuda bigint, supera_limite_por bigint,
               despachado_en timestamptz, recibido_en timestamptz, unidades_recibidas integer,
               monto_faltante bigint, faltante_decision text, monto_descontado bigint,
               monto_llegado_tarde bigint, monto_devuelto bigint, monto_por_llegar bigint,
               unidades_por_llegar integer, nota text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_motivo  text;
  v_limite  bigint;
begin
  v_motivo := public.motivo_mapa_de_campania(p_campania_id);
  if v_motivo = 'SIN_PERMISO' then
    raise exception 'Solo el coordinador de la campaña o un administrador puede ver sus pedidos. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_motivo is distinct from 'CAMPANIA_TERMINADA' then
    perform public.lanzar_motivo_mapa(v_motivo);
  end if;

  select c.limite_deuda into v_limite
    from public.campania c
   where c.id = p_campania_id and c.deleted_at is null;

  return query
    select pe.id,
           pe.numero,
           i.usuario_id,
           usr.nombre,
           usr.apellido,
           ciu.id,
           ciu.nombre,
           ciu.departamento,
           (i.deleted_at is not null),
           pe.estado,
           pe.origen,
           pe.fecha_pedido,
           ln.productos,
           ln.unidades,
           case when pe.monto_autorizado is null then null else ln.unidades_autorizadas end,
           pe.monto_total,
           pe.monto_autorizado,
           pe.excede_limite,
           pe.decidido_en,
           pe.motivo_rechazo,
           case when pe.estado in ('AUTORIZADO', 'RECHAZADO')
                then pe.decidido_en + public.plazo_para_deshacer_pedido() end,
           v_limite,
           case when pe.estado in ('PENDIENTE_AUTORIZACION', 'BORRADOR')
                then public.supera_limite_de_deuda_por(i.usuario_id, p_campania_id, pe.monto_total) end,
           pe.despachado_en,
           pe.recibido_en,
           case when pe.estado = 'RECIBIDO' then ln.unidades_recibidas end,
           pe.monto_faltante,
           pe.faltante_decision,
           pe.monto_descontado,
           pe.monto_llegado_tarde,
           pe.monto_devuelto,
           case when pe.estado = 'RECIBIDO' and pe.monto_faltante is not null
                then pe.monto_faltante - coalesce(pe.monto_llegado_tarde, 0) end,
           case when pe.estado = 'RECIBIDO' then ln.unidades_por_llegar end,
           pe.nota
      from public.campania_colportor i
      join public.pedido_casa_editora pe
        on pe.colportor_id = i.usuario_id
       and pe.deleted_at is null
       and (pe.estado in ('PENDIENTE_AUTORIZACION', 'AUTORIZADO', 'DESPACHADO', 'RECIBIDO', 'RECHAZADO')
            or (pe.estado = 'BORRADOR' and pe.origen = 'COORDINADOR' and pe.coordinador_id = auth.uid()))
       and public.campania_del_ticket(i.usuario_id, pe.fecha_pedido) = i.campania_id
      join public.usuario usr on usr.id = i.usuario_id
      left join public.zona z
             on z.id = i.zona_id and z.deleted_at is null and i.deleted_at is null
      left join public.campania_ciudad cc
             on cc.id = z.campania_ciudad_id and cc.deleted_at is null
      left join public.ciudad ciu on ciu.id = cc.ciudad_id
     cross join lateral (
       select (count(*))::integer as productos,
              (coalesce(sum(it.cantidad), 0))::integer as unidades,
              (coalesce(sum(coalesce(it.cantidad_autorizada, it.cantidad)), 0))::integer as unidades_autorizadas,
              (coalesce(sum(coalesce(it.cantidad_recibida, it.cantidad_autorizada, it.cantidad)
                            + coalesce(it.cantidad_recibida_tarde, 0)), 0))::integer as unidades_recibidas,
              (coalesce(sum(it.falta_llegar), 0))::integer as unidades_por_llegar
         from public.pedido_item it
        where it.pedido_id = pe.id and it.deleted_at is null
     ) ln
     where i.campania_id = p_campania_id
     order by pe.fecha_pedido desc, pe.id;
end;
$$;

comment on function public.pedidos_de_campania(uuid) is
  'Vista 35, HU-STK-003 (0112, backend-supabase#104; el número visible, 0130, #180; el límite de deuda, 0204, #308): los pedidos a la casa editora de los colportores de '
  'la campaña (los que hizo dentro de la ventana de su inscripción, hasta 15 días después del fin si no hubo '
  'baja, y que no son de una inscripción más nueva: no los que pidió en la campaña de otro coordinador) en los cinco estados de las pestañas (por autorizar, autorizado, '
  'despachado, recibido, rechazado) y, desde 0221, los BORRADOR que cargó quien llama (la pestaña «Borradores»; los de otro '
  'coordinador y los cancelados no salen), el más reciente primero, con la ciudad de la zona actual del '
  'colportor, el número visible («Pedido #231»), lo pedido y lo autorizado, el motivo del rechazo y hasta cuándo se puede deshacer lo '
  'decidido. limite_deuda es el límite de la campaña en centavos (null = sin límite); supera_limite_por, solo en un '
  'pedido por autorizar o en borrador, cuánto pasa el límite la deuda del colportor más el pedido (null si no lo pasa). '
  'Desde 0216, al final: despachado_en, recibido_en, unidades_recibidas (solo en RECIBIDO), monto_faltante (lo que no llegó), '
  'faltante_decision (DESCONTAR, ESPERAR o null) y monto_descontado. Desde 0217, al final: monto_llegado_tarde (lo que ya llegó de lo que faltó), '
  'monto_devuelto (lo que volvió a la deuda), monto_por_llegar (lo que sigue faltando, solo en RECIBIDO) y unidades_por_llegar; '
  'unidades_recibidas suma lo que llegó tarde. Desde 0221, al final: nota (la del coordinador que lo cargó). '
  'Errores: 42501 sin permiso; CZ001 campaña inexistente. Una campaña terminada se lee.';

revoke all on function public.pedidos_de_campania(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.pedidos_de_campania(uuid) to authenticated;

-- Cuerpo de 0204 con un cambio: `deuda_con_pedido` y `supera_limite_por` también en un BORRADOR (35 B·03: «Deuda con este
-- pedido (solo por autorizar y en borrador)»). Mismas columnas de salida y mismos privilegios.
create or replace function public.pedido_contexto(p_pedido_id uuid)
returns table (numero bigint, colportor_id uuid, nombre text, apellido text, estado text,
               monto_total bigint, monto_autorizado bigint,
               deuda_actual bigint, deuda_con_pedido bigint, por_cobrar bigint,
               libros_por_entregar integer,
               ultimo_deposito_fecha timestamptz, ultimo_deposito_monto bigint,
               limite_deuda bigint, supera_limite_por bigint)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_pedido    public.pedido_casa_editora;
  v_campania  uuid;
  v_limite    bigint;
begin
  v_pedido := public.pedido_para(p_pedido_id, false);

  v_campania := public.campania_del_ticket(v_pedido.colportor_id, v_pedido.fecha_pedido);
  select c.limite_deuda into v_limite
    from public.campania c
   where c.id = v_campania and c.deleted_at is null;

  return query
    select v_pedido.numero,
           v_pedido.colportor_id,
           usr.nombre,
           usr.apellido,
           v_pedido.estado,
           v_pedido.monto_total,
           v_pedido.monto_autorizado,
           coalesce(cu.deuda_total, 0),
           coalesce(cu.deuda_total, 0)
             + case when v_pedido.estado in ('PENDIENTE_AUTORIZACION', 'BORRADOR') then v_pedido.monto_total else 0 end,
           coalesce(cu.dinero_por_cobrar, 0),
           (select coalesce(sum(en.cantidad), 0)::integer
              from public.venta v
              join public.entrega en on en.venta_id = v.id and en.deleted_at is null and en.pendiente
             where v.colportor_id = v_pedido.colportor_id and v.deleted_at is null),
           dep.fecha,
           dep.monto,
           v_limite,
           case when v_pedido.estado in ('PENDIENTE_AUTORIZACION', 'BORRADOR')
                then public.supera_limite_de_deuda_por(v_pedido.colportor_id, v_campania, v_pedido.monto_total) end
      from public.usuario usr
      left join public.cuenta_colportor cu
             on cu.usuario_id = usr.id and cu.deleted_at is null
      left join lateral (
        select d.fecha, d.monto
          from public.deposito d
         where d.colportor_id = usr.id and d.deleted_at is null
           and d.concepto = 'CASA_EDITORA'
         order by d.fecha desc, d.id
         limit 1
      ) dep on true
     where usr.id = v_pedido.colportor_id;
end;
$$;

comment on function public.pedido_contexto(uuid) is
  'Vista 35, HU-STK-003 (0112; el número visible, 0130, #180; el límite de deuda, 0204, #308; el borrador, 0221, #350): la cuenta del colportor para decidir su pedido: número del pedido, deuda actual '
  '(cuenta_colportor.deuda_total), deuda con el pedido (la actual más el pedido mientras está por autorizar o en borrador), '
  'por cobrar (cuenta_colportor.dinero_por_cobrar), unidades vendidas por entregar y su último depósito, más el '
  'límite de deuda de la campaña del pedido (centavos; null = sin límite o pedido sin campaña) y, solo si el pedido '
  'está por autorizar o en borrador, cuánto pasa el límite la deuda con el pedido (supera_limite_por; null si no lo pasa). Solo '
  'montos y cantidades: ni clientes ni cobros. Errores: 42501 sin permiso; PE001 si el pedido no existe.';

-- ----------------------------------------------------------------------------
-- 5. cargar_pedido_a_nombre_del_colportor: el alta del coordinador (borrador o autorizado en el mismo paso)
-- ----------------------------------------------------------------------------

create function public.cargar_pedido_a_nombre_del_colportor(
  p_colportor_id uuid,
  p_lineas       jsonb,
  p_nota         text default null,
  p_autorizar    boolean default false,
  p_pedido_id    uuid default null)
returns table (pedido_id uuid, numero bigint, estado text, monto_total bigint, monto_autorizado bigint,
               limite_deuda bigint, supera_limite_por bigint, cargado_en timestamptz,
               decidido_en timestamptz, deshacer_hasta timestamptz, ya_estaba boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_yo       uuid := auth.uid();
  v_ahora    timestamptz := clock_timestamp();
  v_pedido   public.pedido_casa_editora;
  v_campania uuid;
  v_nota     text;
  v_prods    uuid[] := array[]::uuid[];
  v_cants    integer[] := array[]::integer[];
  v_el       jsonb;
  v_prod     uuid;
  v_cant     integer;
  v_monto    bigint;
  v_limite   bigint;
  v_supera   bigint;
begin
  if v_yo is null or not (public.tiene_rol('ADMIN') or public.tiene_rol('COORDINADOR')) then
    raise exception 'Solo el coordinador de la campaña o un administrador puede cargar un pedido a nombre de un colportor. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;

  -- Las líneas: una lista de {producto_id, cantidad}, de 1 a 9.999 unidades, sin repetir producto.
  if p_lineas is null or jsonb_typeof(p_lineas) <> 'array' or jsonb_array_length(p_lineas) = 0 then
    raise exception 'Agregá al menos un producto al pedido, con su cantidad. Las líneas tienen que ser una lista de {producto_id, cantidad}.'
      using errcode = 'PE011';
  end if;
  for v_el in select e.value from jsonb_array_elements(p_lineas) e loop
    if jsonb_typeof(v_el) <> 'object' then
      raise exception 'Cada línea del pedido tiene que ser {producto_id, cantidad}. Corregila y volvé a intentar.'
        using errcode = 'PE011';
    end if;
    begin
      v_prod := (v_el ->> 'producto_id')::uuid;
      v_cant := (v_el ->> 'cantidad')::integer;
    exception when invalid_text_representation or numeric_value_out_of_range then
      raise exception 'Cada línea del pedido tiene que traer un producto válido y una cantidad entera. Corregila y volvé a intentar.'
        using errcode = 'PE011';
    end;
    if v_prod is null or v_cant is null or v_cant < 1 or v_cant > 9999 then
      raise exception 'Cada producto del pedido lleva una cantidad de 1 a 9.999 unidades. Corregila y volvé a intentar.'
        using errcode = 'PE011';
    end if;
    v_prods := v_prods || v_prod;
    v_cants := v_cants || v_cant;
  end loop;
  if cardinality(v_prods) <> (select count(distinct x.p) from unnest(v_prods) x(p)) then
    raise exception 'Un producto aparece dos veces en el pedido. Dejá una sola línea por producto.'
      using errcode = 'PE011';
  end if;
  if exists (select 1
               from unnest(v_prods) x(p)
               left join public.producto pr
                      on pr.id = x.p and pr.deleted_at is null and pr.precio_base_compra is not null
              where pr.id is null) then
    raise exception 'Algún producto ya no está en el catálogo o todavía no tiene precio de compra. Sacalo del pedido y volvé a intentar.'
      using errcode = 'PE011';
  end if;

  -- La nota: opcional, recortada; en blanco = sin nota.
  v_nota := nullif(regexp_replace(coalesce(p_nota, ''), '^[\s​-‍﻿]+|[\s​-‍﻿]+$', '', 'g'), '');
  if length(v_nota) > 500 then
    raise exception 'La nota pasa de 500 caracteres. Acortala y volvé a intentar.'
      using errcode = 'PE012';
  end if;

  -- Un borrador que se vuelve a guardar o se autoriza: del coordinador, y todavía borrador.
  if p_pedido_id is not null then
    v_pedido := public.pedido_para(p_pedido_id, true);
    if v_pedido.origen <> 'COORDINADOR' then
      raise exception 'Este pedido lo armó el colportor: se autoriza o se rechaza desde la bandeja, no se carga de nuevo.'
        using errcode = 'PE013';
    end if;
    if v_pedido.estado <> 'BORRADOR' then
      -- Un reintento de quien ya lo autorizó con lo mismo no suma la deuda dos veces.
      if p_autorizar and v_pedido.estado = 'AUTORIZADO' and v_pedido.decidido_por = v_yo
         and v_pedido.colportor_id = p_colportor_id
         and v_pedido.nota is not distinct from v_nota
         and (select count(*) from public.pedido_item it
               where it.pedido_id = v_pedido.id and it.deleted_at is null) = cardinality(v_prods)
         and not exists (select 1
                           from unnest(v_prods, v_cants) x(p, c)
                           left join public.pedido_item it
                                  on it.pedido_id = v_pedido.id and it.producto_id = x.p and it.deleted_at is null
                          where it.id is null or it.cantidad <> x.c) then
        return query
          select pe.id, pe.numero, pe.estado, pe.monto_total, pe.monto_autorizado,
                 (select c.limite_deuda from public.campania c
                   where c.id = public.campania_del_ticket(pe.colportor_id, pe.fecha_pedido) and c.deleted_at is null),
                 null::bigint, pe.fecha_pedido, pe.decidido_en,
                 pe.decidido_en + public.plazo_para_deshacer_pedido(), true
            from public.pedido_casa_editora pe
           where pe.id = v_pedido.id;
        return;
      end if;
      raise exception 'Este pedido ya no es un borrador: ya se autorizó o siguió su camino. Recargá la bandeja para ver cómo quedó.'
        using errcode = 'PE013';
    end if;
  end if;

  -- El colportor: de una campaña de quien llama (o cualquiera, si es ADMIN), inscripto sin baja y con la cuenta viva.
  if p_colportor_id is null then
    raise exception 'Elegí el colportor a cuyo nombre es el pedido.'
      using errcode = 'PE010';
  end if;
  if not public.puede_decidir_pedido_de(p_colportor_id, v_ahora) then
    raise exception 'No podés cargar un pedido a nombre de este colportor: no es de una campaña tuya que siga abierta. Elegí uno de tu campaña.'
      using errcode = 'insufficient_privilege';
  end if;
  select cc.campania_id into v_campania
    from public.campania_colportor cc
    join public.usuario u on u.id = cc.usuario_id and u.deleted_at is null
   where cc.usuario_id = p_colportor_id
     and cc.deleted_at is null
     and cc.campania_id = public.campania_del_ticket(p_colportor_id, v_ahora);
  if v_campania is null then
    raise exception 'Este colportor no está inscripto en una campaña, así que no se le puede cargar un pedido. Elegí otro o inscribilo primero.'
      using errcode = 'PE010';
  end if;

  -- El pedido: nuevo, o el borrador con lo nuevo.
  if v_pedido.id is null then
    insert into public.pedido_casa_editora (colportor_id, coordinador_id, fecha_pedido, estado, origen, nota)
    values (p_colportor_id, v_yo, v_ahora, 'BORRADOR', 'COORDINADOR', v_nota)
    returning * into v_pedido;
  else
    update public.pedido_casa_editora pe
       set colportor_id = p_colportor_id,
           fecha_pedido = v_ahora,
           nota = v_nota
     where pe.id = v_pedido.id
    returning * into v_pedido;
  end if;

  -- Las líneas: las que están se actualizan (o reviven), las que sobran se dan de baja, las que faltan se crean. El costo
  -- es la foto de producto.precio_base_compra.
  update public.pedido_item it
     set colportor_id = p_colportor_id
   where it.pedido_id = v_pedido.id and it.colportor_id is distinct from p_colportor_id;
  update public.pedido_item it
     set cantidad = x.c,
         precio_unitario = pr.precio_base_compra,
         deleted_at = null
    from unnest(v_prods, v_cants) x(p, c)
    join public.producto pr on pr.id = x.p
   where it.pedido_id = v_pedido.id and it.producto_id = x.p;
  update public.pedido_item it
     set deleted_at = v_ahora
   where it.pedido_id = v_pedido.id and it.deleted_at is null and it.producto_id <> all (v_prods);
  insert into public.pedido_item (pedido_id, producto_id, cantidad, precio_unitario)
  select v_pedido.id, x.p, x.c, pr.precio_base_compra
    from unnest(v_prods, v_cants) x(p, c)
    join public.producto pr on pr.id = x.p
   where not exists (select 1 from public.pedido_item it where it.pedido_id = v_pedido.id and it.producto_id = x.p);

  select coalesce(sum(it.cantidad::bigint * it.precio_unitario), 0)::bigint into v_monto
    from public.pedido_item it
   where it.pedido_id = v_pedido.id and it.deleted_at is null;

  -- El límite de deuda solo avisa (R-ST06): cuánto pasa con este pedido sobre la deuda de hoy.
  select c.limite_deuda into v_limite
    from public.campania c
   where c.id = v_campania and c.deleted_at is null;
  v_supera := public.supera_limite_de_deuda_por(p_colportor_id, v_campania, v_monto);

  update public.pedido_casa_editora pe
     set monto_total = v_monto,
         excede_limite = v_supera is not null
   where pe.id = v_pedido.id;

  -- Autorizarlo en el mismo paso: BORRADOR → AUTORIZADO, sin pasar por «Por autorizar»; acá se carga la deuda.
  if p_autorizar then
    update public.pedido_casa_editora pe
       set estado = 'AUTORIZADO',
           monto_autorizado = v_monto,
           decidido_por = v_yo,
           decidido_en = v_ahora
     where pe.id = v_pedido.id;

    perform public.mover_deuda_casa_editora(p_colportor_id, v_monto);

    perform auditoria.registrar(
      'pedido_autorizado', 'pedido_casa_editora', v_pedido.id, p_colportor_id,
      jsonb_build_object('monto_total', v_monto,
                         'monto_autorizado', v_monto,
                         'reducido', false,
                         'excede_limite', v_supera is not null,
                         'origen', 'COORDINADOR'));
  end if;

  return query
    select pe.id, pe.numero, pe.estado, pe.monto_total, pe.monto_autorizado, v_limite, v_supera, v_ahora,
           pe.decidido_en,
           case when pe.estado = 'AUTORIZADO' then pe.decidido_en + public.plazo_para_deshacer_pedido() end,
           false
      from public.pedido_casa_editora pe
     where pe.id = v_pedido.id;
end;
$$;

comment on function public.cargar_pedido_a_nombre_del_colportor(uuid, jsonb, text, boolean, uuid) is
  'Vista 35 B·01 a B·04, HU-STK-001 (0221, backend-supabase#350): el coordinador (o el administrador) carga un pedido a nombre '
  'de un colportor inscripto. p_lineas = [{producto_id, cantidad 1..9999}], sin repetir producto; el costo de cada línea es la '
  'foto de producto.precio_base_compra. Sin p_pedido_id crea un BORRADOR (origen COORDINADOR, coordinador_id = quien lo '
  'carga): no suma deuda y la colportora no lo ve. Con p_pedido_id vuelve a guardar ese borrador. p_autorizar = true lo '
  'autoriza en el mismo paso (BORRADOR → AUTORIZADO, sin «Por autorizar»): suma la deuda del colportor y deja el evento '
  'pedido_autorizado; el límite de deuda solo avisa (supera_limite_por). Un reintento de quien ya lo autorizó con lo mismo '
  'devuelve ya_estaba = true. Errores: 42501; PE001 (el borrador no existe); PE010 (colportor sin campaña); PE011 (líneas); '
  'PE012 (nota de más de 500); PE013 (no es un borrador del coordinador).';

revoke all on function public.cargar_pedido_a_nombre_del_colportor(uuid, jsonb, text, boolean, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.cargar_pedido_a_nombre_del_colportor(uuid, jsonb, text, boolean, uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 6. eliminar_borrador_de_pedido
-- ----------------------------------------------------------------------------

create function public.eliminar_borrador_de_pedido(p_pedido_id uuid)
returns table (pedido_id uuid, ya_estaba boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_yo      uuid := auth.uid();
  v_ahora   timestamptz := clock_timestamp();
  v_pedido  public.pedido_casa_editora;
begin
  if v_yo is null or not (public.tiene_rol('ADMIN') or public.tiene_rol('COORDINADOR')) then
    raise exception 'Solo el coordinador de la campaña o un administrador puede eliminar un borrador. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;

  -- Un reintento: el borrador que quien llama ya eliminó.
  if exists (select 1 from public.pedido_casa_editora pe
              where pe.id = p_pedido_id and pe.deleted_at is not null
                and pe.origen = 'COORDINADOR' and pe.estado = 'BORRADOR' and pe.coordinador_id = v_yo) then
    return query select p_pedido_id, true;
    return;
  end if;

  v_pedido := public.pedido_para(p_pedido_id, true);
  if v_pedido.origen <> 'COORDINADOR' or v_pedido.estado <> 'BORRADOR' then
    raise exception 'Solo se elimina un borrador: este pedido ya se autorizó o siguió su camino. Recargá la bandeja para ver cómo quedó.'
      using errcode = 'PE013';
  end if;

  -- Baja lógica: ninguna fila se borra.
  update public.pedido_item it
     set deleted_at = v_ahora
   where it.pedido_id = v_pedido.id and it.deleted_at is null;
  update public.pedido_casa_editora pe
     set deleted_at = v_ahora
   where pe.id = v_pedido.id;

  perform auditoria.registrar(
    'pedido_borrador_eliminado', 'pedido_casa_editora', v_pedido.id, v_pedido.colportor_id,
    jsonb_build_object('monto_total', v_pedido.monto_total));

  return query select v_pedido.id, false;
end;
$$;

comment on function public.eliminar_borrador_de_pedido(uuid) is
  'Vista 35 B·03, HU-STK-001 (0221, backend-supabase#350): elimina un BORRADOR del coordinador con baja lógica (deleted_at del '
  'pedido y de sus líneas; ninguna fila se borra) y deja el evento pedido_borrador_eliminado. Solo el ADMIN o el '
  'coordinador de la campaña del colportor; uno ya autorizado no se elimina. Un reintento sobre el borrador que quien llama ya '
  'eliminó devuelve ya_estaba = true. Errores: 42501; PE001; PE013 (no es un borrador del coordinador).';

revoke all on function public.eliminar_borrador_de_pedido(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.eliminar_borrador_de_pedido(uuid) to authenticated;

-- ----------------------------------------------------------------------------
-- 7. A quién y qué se puede pedir (el formulario «Nuevo pedido a nombre de un colportor»)
-- ----------------------------------------------------------------------------

create function public.colportores_para_pedir(p_campania_id uuid)
returns table (colportor_id uuid, nombre text, apellido text, ciudad_id uuid, ciudad_nombre text, departamento text,
               deuda_actual bigint, por_cobrar bigint, libros_por_entregar integer,
               ultimo_deposito_fecha timestamptz, ultimo_deposito_monto bigint,
               stock jsonb, limite_deuda bigint)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_motivo  text;
  v_limite  bigint;
begin
  v_motivo := public.motivo_mapa_de_campania(p_campania_id);
  if v_motivo = 'SIN_PERMISO' then
    raise exception 'Solo el coordinador de la campaña o un administrador puede ver a quién cargarle un pedido. Entrá con la cuenta del coordinador de esta campaña.'
      using errcode = 'insufficient_privilege';
  end if;
  if v_motivo is distinct from 'CAMPANIA_TERMINADA' then
    perform public.lanzar_motivo_mapa(v_motivo);
  end if;

  select c.limite_deuda into v_limite
    from public.campania c
   where c.id = p_campania_id and c.deleted_at is null;

  return query
    select i.usuario_id,
           usr.nombre,
           usr.apellido,
           ciu.id,
           ciu.nombre,
           ciu.departamento,
           coalesce(cu.deuda_total, 0),
           coalesce(cu.dinero_por_cobrar, 0),
           (select coalesce(sum(en.cantidad), 0)::integer
              from public.venta v
              join public.entrega en on en.venta_id = v.id and en.deleted_at is null and en.pendiente
             where v.colportor_id = i.usuario_id and v.deleted_at is null),
           dep.fecha,
           dep.monto,
           coalesce((select jsonb_agg(jsonb_build_object('producto_id', st.producto_id,
                                                         'nombre', pr.nombre,
                                                         'cantidad', st.cantidad_disponible)
                                      order by pr.nombre, st.producto_id)
                       from public.stock st
                       join public.producto pr on pr.id = st.producto_id
                      where st.usuario_id = i.usuario_id and st.deleted_at is null), '[]'::jsonb),
           v_limite
      from public.campania_colportor i
      join public.usuario usr on usr.id = i.usuario_id and usr.deleted_at is null
      left join public.zona z
             on z.id = i.zona_id and z.deleted_at is null
      left join public.campania_ciudad cc
             on cc.id = z.campania_ciudad_id and cc.deleted_at is null
      left join public.ciudad ciu on ciu.id = cc.ciudad_id
      left join public.cuenta_colportor cu
             on cu.usuario_id = i.usuario_id and cu.deleted_at is null
      left join lateral (
        select d.fecha, d.monto
          from public.deposito d
         where d.colportor_id = i.usuario_id and d.deleted_at is null
           and d.concepto = 'CASA_EDITORA'
         order by d.fecha desc, d.id
         limit 1
      ) dep on true
     where i.campania_id = p_campania_id
       and i.deleted_at is null
     order by usr.apellido, usr.nombre, i.usuario_id;
end;
$$;

comment on function public.colportores_para_pedir(uuid) is
  'Vista 35 B·01, HU-STK-001 (0221, backend-supabase#350): los colportores inscriptos (sin baja, con la cuenta viva) de la '
  'campaña a quienes se les puede cargar un pedido, con su ciudad (la de su zona; null = sin ciudad), la deuda actual con la '
  'casa editora, lo que tiene por cobrar, los libros vendidos por entregar, su último depósito, su stock '
  '([{producto_id, nombre, cantidad}], jsonb) y el límite de deuda de la campaña (centavos; null = sin límite), para ver '
  'cómo queda con el pedido. Solo montos y cantidades: ni clientes ni cobros. Errores: 42501 sin permiso; CZ001 campaña '
  'inexistente.';

revoke all on function public.colportores_para_pedir(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.colportores_para_pedir(uuid) to authenticated;

create function public.productos_para_pedir()
returns table (producto_id uuid, nombre text, categoria text, precio_base_compra integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not (public.tiene_rol('ADMIN') or public.tiene_rol('COORDINADOR')) then
    raise exception 'Solo el coordinador o un administrador puede ver qué productos se pueden pedir. Entrá con la cuenta del coordinador de la campaña.'
      using errcode = 'insufficient_privilege';
  end if;

  return query
    select pr.id, pr.nombre, pr.categoria, pr.precio_base_compra
      from public.producto pr
     where pr.deleted_at is null
       and pr.precio_base_compra is not null
     order by pr.nombre, pr.id;
end;
$$;

comment on function public.productos_para_pedir() is
  'Vista 35 B·01, HU-STK-001 (0221, backend-supabase#350): los productos que se pueden pedir a la casa editora (vivos y con '
  'precio de compra; un combo no es un producto), con su categoría y el costo de la casa editora (precio_base_compra, '
  'centavos), que es el que copia cada línea del pedido. Errores: 42501 sin permiso.';

revoke all on function public.productos_para_pedir()
  from public, anon, authenticated, service_role;
grant execute on function public.productos_para_pedir() to authenticated;
