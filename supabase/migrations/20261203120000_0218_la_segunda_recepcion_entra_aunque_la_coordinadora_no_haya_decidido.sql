-- ============================================================================
-- 0218 · La segunda recepción entra aunque la coordinadora todavía no haya decidido
--        (backend-supabase#344, BACK-HU-STK-003; seguimiento de #341 / 0217 y de docs-organizacion#240)
--
-- Origen: decisión de Cristian del 03/12 («Llegó antes», pregunta en el PR #342): sí, la confirmación entra igual.
-- El caso: Mariela confirmó 25 de los 26 libros del pedido; la coordinadora todavía no decidió qué hacer con el que faltó
-- y esa semana le llega. Mariela confirma lo que llegó: se suma a su stock, la deuda no cambia, y la coordinadora decide
-- después solo sobre lo que siga faltando (`decidir_lo_que_no_llego`, 0217: sobre `monto_faltante − monto_llegado_tarde`;
-- PE007 si llegó todo).
--
-- ## Qué cambia
--
--   · `pedido_no_acepta_lo_que_llego_tarde` ya no devuelve SIN_DECISION: un pedido RECIBIDO con la decisión sin tomar
--     (`faltante_decision` null) acepta lo que llegó tarde.
--   · `tg_pedido_item_recibido_del_cliente` pierde la rama de RC005 por SIN_DECISION (el resto de su cuerpo es el de 0217).
--   · Sin decisión, la deuda no cambia: `tg_pedido_item_llego_tarde` (0217) solo devuelve a la deuda lo que estaba DESCONTADO
--     (`faltante_decision = 'DESCONTAR'`); con la decisión en null suma al stock, deja el movimiento y el evento
--     `pedido_faltante_llego` y no toca `cuenta_colportor` ni `monto_devuelto`. No hace falta tocarlo.
--
-- ## Códigos
--
--   `RC005` sigue saliendo por las otras dos causas (decisión del orquestador, 03/12, por el mapa de decisiones; el contrato
--   ya lo dice así, docs-organizacion#242): el pedido que no está RECIBIDO (NO_RECIBIDO) y la línea sin `cantidad_recibida`
--   (la que no estaba contada en la primera recepción). Deja de salir solo la causa SIN_DECISION.
--
-- ## Los datos
--
-- Solo reemplaza dos funciones. No toca filas ni esquema.
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ¿Se puede confirmar lo que llegó tarde de una línea de este pedido de QUIEN LLAMA? null si sí; AJENO si es de otra o no
-- existe; NO_RECIBIDO si el pedido todavía no está RECIBIDO. Sin importar si la coordinadora ya decidió qué hacer con lo que
-- faltó (0218). Candado compartido sobre el pedido hasta el final de la transacción: la coordinadora que decide a la vez
-- espera a que la línea quede, o la línea ve la decisión ya tomada. Volátil por el candado.
create or replace function public.pedido_no_acepta_lo_que_llego_tarde(p_pedido_id uuid)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_dueno     uuid;
  v_estado    text;
begin
  select p.colportor_id, p.estado into v_dueno, v_estado
    from public.pedido_casa_editora p
   where p.id = p_pedido_id and p.deleted_at is null
     for share;
  if v_dueno is null or v_dueno is distinct from (select auth.uid()) then
    return 'AJENO';
  end if;
  if v_estado <> 'RECIBIDO' then
    return 'NO_RECIBIDO';
  end if;
  return null;
end;
$$;

comment on function public.pedido_no_acepta_lo_que_llego_tarde(uuid) is
  'null si de este pedido de quien llama (auth.uid()) se puede confirmar lo que llegó tarde de una línea (está RECIBIDO, '
  'haya decidido o no la coordinadora qué hacer con lo que faltó: 0218); AJENO si es de otra o no existe; NO_RECIBIDO. '
  'Candado compartido sobre el pedido. Interna: la llama el trigger de pedido_item.';

revoke all on function public.pedido_no_acepta_lo_que_llego_tarde(uuid) from public, anon, authenticated, service_role;
grant execute on function public.pedido_no_acepta_lo_que_llego_tarde(uuid) to authenticated;

-- Cuerpo de 0217 sin la rama de RC005 por SIN_DECISION: lo único que el teléfono cambia de una línea es `cantidad_recibida`
-- (una sola vez, de 0 a lo despachado) o, después, `cantidad_recibida_tarde` (el total, de 0 a lo que faltó, sin bajar).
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
    raise exception 'Este pedido ya no está despachado, así que no se puede confirmar lo recibido de sus productos.'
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
  'BEFORE UPDATE de pedido_item, solo para authenticated (0216, 0217, 0218): el teléfono solo confirma cantidad_recibida de una '
  'línea de su pedido DESPACHADO (RC001 si ya no lo está), de 0 a lo despachado (RC003 si pasa; 23514 si es negativa), '
  'una sola vez (42501 si ya estaba confirmada con otra cantidad; con la misma es idempotente); o, después, el total de lo '
  'que llegó tarde (cantidad_recibida_tarde) de una línea de su pedido RECIBIDO, haya decidido o no la coordinadora qué hacer '
  'con lo que faltó (RC005 si el pedido no está recibido o la línea no estaba contada), con una hora de llegada creíble si la '
  'manda (RC004), de 0 a lo que faltó de la línea (RC003 si pasa; 23514 si es negativo), sin bajar (42501). Nada más '
  'cambia. El servidor no pasa por acá.';
