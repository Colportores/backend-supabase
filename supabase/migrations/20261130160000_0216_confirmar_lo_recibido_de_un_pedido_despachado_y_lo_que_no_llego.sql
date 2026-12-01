-- ============================================================================
-- 0216 · Confirmar lo recibido de un pedido despachado desde el teléfono (sube después), suma lo recibido al stock,
--        deja marcado lo que no llegó y la coordinadora decide si lo descuenta o espera
--        (backend-supabase#334, BACK-HU-STK-009, pedido de front-colportores-mobile#790, vista 37C)
--
-- Origen: decisiones de Cristian del 30/11 en front-colportores-mobile#794 («Recibido»: «Desde el teléfono, sube
-- después»; «No llegó»: «Lo decide la coordinadora»), la del agente de decisiones por la regla R1 (el pull trae la
-- fecha de despacho y la de recepción) y la del 30/11 sobre docs-organizacion#230 (el saldo por pedido, después de
-- descontar, es `monto_autorizado − monto_descontado`). Los cambios de documentación (esquema, contrato, HU) los trae
-- el seguimiento de docs-organizacion#229; acá se escribe el servidor.
--
-- El caso: Mariela recibe la caja de un pedido que quedó DESPACHADO. Cuenta lo que llegó (4 de Salud y Hogar, 1 de 2
-- de Nuestros Hijos, 20 de Vida Feliz) y confirma en el teléfono, aunque no tenga señal. Cuando vuelve la señal, el
-- pedido pasa a RECIBIDO, lo recibido entra a su stock y, si llegó menos de lo autorizado, la coordinadora ve la
-- diferencia en el panel y elige descontarla de la deuda o esperar a que llegue.
--
-- ## Qué sube el teléfono y en qué orden
--
--   1. Una `update` de `pedido_item` por línea: `{ id, cantidad_recibida }` (entero de 0 a lo despachado: la
--      `cantidad_autorizada` de la línea o, si está vacía, su `cantidad`). La línea ya no es columna del servidor.
--   2. Al final, una `update` del pedido: `{ id, estado: 'RECIBIDO', recibido_en }`, con `recibido_en` = la hora del
--      teléfono en que la colportora confirmó (decisión del agente de decisiones, 30/11, por coherencia con `anulado_at`
--      y `fecha_devolucion`; mapa §2). Opcional: sin ella (o en un cambio del servidor) vale la hora del servidor.
--   Las líneas van ANTES que el pedido: el servidor aplica el lote en el orden en que llega y, al pasar a RECIBIDO,
--   suma al stock lo que ya está contado. Un pedido que llega a RECIBIDO con una línea sin contar vuelve `invalid`
--   RC002 (el teléfono la cuenta y vuelve a confirmar): nada queda a medias. Las dos son `update` que NO comparan
--   `sync_version` (como cancelar, 0138): la confirmación es de la colportora y no depende de qué versión de la fila
--   tenía el teléfono; el motor no reintenta un `conflict`, y una confirmación perdida es plata y libros perdidos.
--
-- ## Lo que valida el servidor (todo mensaje dice qué hacer)
--
--   · el pedido es suyo: la RLS lo esconde si no (`FILA_INEXISTENTE`, como cualquier fila ajena);
--   · el pedido está DESPACHADO (`RC001`: todavía no salió de la casa editora, o ya está recibido, rechazado o
--     cancelado);
--   · `recibido_en` creíble (`RC004`): ni más de 5 minutos en el futuro ni anterior al despacho (si se conoce), como la
--     hora de la devolución (0172). NO hay tope contra la hora en que sube: un teléfono que estuvo días sin señal confirma
--     igual (HU-STK-009, «se sube cuando vuelve la conexión»; decisión del agente de decisiones del 30/11 sobre la
--     revisión del PR 340, mapa §2). Una vez recibido, un reintento con otra hora no la cambia: queda la primera;
--   · cada línea de 0 a lo despachado (`RC003` si pasa; 23514 si es negativa);
--   · confirmar no vuelve atrás: una línea ya contada con OTRA cantidad es `42501` («después no se cambia»); con la
--     misma es un éxito idempotente (reintento). El pedido no vuelve de RECIBIDO desde el teléfono (42501);
--   · todas las líneas vivas contadas al pasar a RECIBIDO (`RC002`).
--   «Con todo en cero no se confirma» es una regla de la pantalla (decisión del orquestador, P3): el servidor acepta
--   un recibido en cero (no suma nada al stock, y la diferencia completa queda para la coordinadora).
--
-- ## Qué hace el servidor al pasar a RECIBIDO (por cualquier camino: teléfono, panel futuro, SQL)
--
--   · `recibido_en` = la hora del teléfono si la mandó (validada arriba) o la del servidor si no;
--   · `monto_faltante` = Σ (despachado − recibido) × `precio_unitario` de las líneas vivas (0 si llegó todo; una
--     línea sin contar, que solo puede venir del servidor, cuenta como recibida entera: la misma regla de 0149);
--   · un `movimiento_stock` `ENTRADA_PEDIDO` por línea con cantidad recibida mayor que 0 y la suma al `stock` de la
--     colportora (que baja en el pull, igual que el movimiento);
--   · el evento `pedido_recibido` en `audit_log`.
--   Al pasar a DESPACHADO guarda `despachado_en` (el servidor, V3 o un SQL a mano; hoy no hay función que despache).
--   Un pedido que se CARGA ya despachado o recibido (una carga de datos, como seed-demo) no pasa por esas transiciones:
--   queda sin marcas ni movimientos, tal como lo cargaron.
--
-- ## Lo que no llegó (HU-STK-003): lo decide la coordinadora
--
--   `decidir_lo_que_no_llego(pedido, 'DESCONTAR' | 'ESPERAR')`, para el ADMIN o el coordinador de la campaña a la que
--   pertenece el pedido (el mismo permiso que autorizar, `pedido_para(…, true)`):
--     · DESCONTAR baja `cuenta_colportor.deuda_total` por `monto_faltante`, deja `monto_descontado` y el evento
--       `pedido_faltante_descontado`; es definitivo (PE009 si después pide esperar);
--     · ESPERAR no toca la deuda: deja la decisión marcada (`pedido_faltante_en_espera`) y puede pasar después a
--       DESCONTAR;
--     · repetir la decisión que ya está es un éxito (`ya_estaba`), sin tocar nada.
--   Errores: 42501 sin permiso; PE001 el pedido no existe; PE006 no está recibido; PE007 no falta nada; PE008 la
--   decisión no es una de las dos; PE009 ya se descontó y no se cambia.
--   NO está resuelto qué pasa cuando llega lo que la coordinadora eligió esperar o ya descontó (el pedido ya está
--   RECIBIDO y confirmar no vuelve atrás): pendiente de Cristian (Cristian §3, «Llegó tarde»), sin implementar.
--
-- ## El saldo por pedido después de descontar
--
--   `pedido_casa_editora.monto_descontado` (opcional; vacío = nada descontado) baja por el pull. El reparto de
--   `mi_deuda_con_la_casa_editora()` usa `monto_autorizado − monto_descontado` (y `monto_total` si todavía no hay
--   autorizado), así la suma de los saldos por pedido da la deuda total. `monto_autorizado` no cambia: sigue siendo
--   «lo que se cargó» (deshacer resta exactamente eso).
--
-- ## Lo que lee el panel (columnas nuevas al FINAL: el código que lee por nombre no se entera)
--
--   · `pedidos_de_campania`: `despachado_en`, `recibido_en`, `unidades_recibidas` (solo en RECIBIDO), `monto_faltante`,
--     `faltante_decision` y `monto_descontado`: la bandeja ve el pedido contra lo recibido;
--   · `pedido_lineas`: `cantidad_recibida` de cada línea (null = todavía sin contar).
--   Las dos cambian el tipo de retorno: drop + create con los privilegios de antes.
--
-- ## Códigos para el teléfono (INVALID como el resto, sin tumbar el lote)
--
--   RC001 el pedido no está despachado · RC002 falta contar una línea · RC003 más de lo despachado · RC004 la hora de
--   recepción no es creíble (futura o anterior al despacho). Se suman a la lista de `sync.aplicar_job`. 42501: ya confirmado con otra cantidad, o un cambio que el teléfono no puede hacer.
--
-- ## Los datos
--
-- Solo suma: siete columnas opcionales en `pedido_casa_editora` (ninguna fila cambia), triggers y funciones. Un pedido
-- ya RECIBIDO antes de esta migración no tiene movimientos de stock ni marcas (los datos son de prueba y no se
-- reconstruyen). Lo prueba supabase/tests_migracion/0216_ok.
--
-- ## Para otros repos
--
--   · front-colportores-mobile#796: sube primero las líneas y al final el pedido (arriba); `pedido_casa_editora`
--     baja con `despachado_en`, `recibido_en`, `monto_faltante`, `monto_descontado`, `faltante_decision`,
--     `faltante_decidido_por` y `faltante_decidido_en`; el stock del servidor (en el pull) reemplaza al provisorio
--     que el teléfono muestra al confirmar. El teléfono manda `recibido_en` (su hora de confirmación) en el `update` del pedido.
--   · front-coordinadores-web#227: la bandeja de lo que no llegó (`pedidos_de_campania`, `pedido_lineas`,
--     `decidir_lo_que_no_llego`).
--   · front-colportores-mobile#671: el saldo por pedido es `monto_autorizado − monto_descontado`.
--   · docs-organizacion: esquema-datos.md y contrato-sync-engine.md (columnas, códigos RC001-RC004 y PE006-PE009, orden
--     del lote, línea sobre `monto_descontado`).
--
-- Forward-only: esta migración no se edita una vez aplicada.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Las columnas: las marcas de la entrega y lo que no llegó
-- ----------------------------------------------------------------------------

alter table public.pedido_casa_editora
  add column despachado_en          timestamptz,
  add column recibido_en            timestamptz,
  add column monto_faltante         bigint,
  add column monto_descontado       bigint,
  add column faltante_decision      text,
  add column faltante_decidido_por  uuid references public.usuario(id),
  add column faltante_decidido_en   timestamptz;

alter table public.pedido_casa_editora
  add constraint pedido_casa_editora_monto_faltante_check
  check (monto_faltante is null or monto_faltante >= 0),
  add constraint pedido_casa_editora_faltante_decision_check
  check (faltante_decision is null or faltante_decision in ('DESCONTAR', 'ESPERAR')),
  -- La decisión, quién la tomó y cuándo van juntos: los tres o ninguno. Solo existe en un pedido recibido.
  add constraint pedido_casa_editora_faltante_decision_completa_check
  check ((faltante_decision is null) = (faltante_decidido_por is null)
         and (faltante_decision is null) = (faltante_decidido_en is null)
         and (faltante_decision is null or estado = 'RECIBIDO')),
  -- `monto_descontado` existe si y solo si se eligió descontar, y no pasa de lo que faltó (`is not distinct from`:
  -- un CHECK con null pasa).
  add constraint pedido_casa_editora_monto_descontado_check
  check ((faltante_decision is not distinct from 'DESCONTAR') = (monto_descontado is not null)
         and (monto_descontado is null or (monto_descontado > 0 and monto_descontado <= monto_faltante)));

create index pedido_casa_editora_faltante_decidido_por_idx on public.pedido_casa_editora (faltante_decidido_por)
  where faltante_decidido_por is not null;

comment on column public.pedido_casa_editora.despachado_en is
  'Cuándo pasó a DESPACHADO, con la hora del servidor (0216). null mientras no se despachó y en los pedidos que ya '
  'estaban despachados antes de la migración. Baja al teléfono por el pull.';
comment on column public.pedido_casa_editora.recibido_en is
  'Cuándo la colportora confirmó lo recibido (0216): la hora de su teléfono, validada (RC004: ni futura ni anterior al despacho), o la del servidor si no la '
  'mandó. Baja al teléfono por el pull («Recibido hoy 14:40»).';
comment on column public.pedido_casa_editora.monto_faltante is
  'Lo que no llegó, en centavos (0216): Σ (despachado − recibido) × precio_unitario de las líneas vivas, fijado al pasar a '
  'RECIBIDO; 0 si llegó todo; null mientras no está recibido. La deuda no cambia sola: la decide la coordinadora '
  '(decidir_lo_que_no_llego).';
comment on column public.pedido_casa_editora.monto_descontado is
  'Lo que la coordinadora descontó de la deuda de lo que no llegó, en centavos (0216, decisión «No llegó» de Cristian y '
  'regla R1 del 30/11): opcional, vacío = nada descontado. El saldo por pedido es monto_autorizado − monto_descontado. '
  'Baja al teléfono por el pull.';
comment on column public.pedido_casa_editora.faltante_decision is
  'DESCONTAR o ESPERAR, lo que la coordinadora decidió de lo que no llegó (0216); null = todavía no decidió. DESCONTAR '
  'es definitivo; ESPERAR puede pasar después a DESCONTAR.';
comment on column public.pedido_casa_editora.faltante_decidido_por is
  'Quien decidió lo que no llegó (0216). Va con faltante_decision y faltante_decidido_en.';
comment on column public.pedido_casa_editora.faltante_decidido_en is
  'Cuándo se decidió lo que no llegó (0216), con la hora del servidor.';

-- Lo que decide el servidor no se escribe desde el teléfono (se descarta del payload aunque venga; los privilegios por
-- columna de 0124 tampoco lo abren). `pedido_item.cantidad_recibida` y `pedido_casa_editora.recibido_en` dejan de ser del
-- servidor: las manda el teléfono al confirmar lo recibido.
update sync.entidad
   set columnas_servidor = columnas_servidor
       || array['despachado_en', 'monto_faltante', 'monto_descontado', 'faltante_decision',
                'faltante_decidido_por', 'faltante_decidido_en']
 where nombre = 'pedido_casa_editora';

update sync.entidad
   set columnas_servidor = array_remove(columnas_servidor, 'cantidad_recibida')
 where nombre = 'pedido_item';

-- ----------------------------------------------------------------------------
-- 2. Las marcas y lo que cuenta al recibir (por todo camino)
-- ----------------------------------------------------------------------------

-- BEFORE UPDATE OF estado. Al pasar a DESPACHADO guarda cuándo; al pasar a RECIBIDO guarda cuándo y cuánto no llegó.
-- Lo hace el servidor, venga el cambio de donde venga (el teléfono, el panel futuro, un SQL a mano). Un pedido que se
-- CARGA ya despachado o recibido (una carga de datos, como las de seed-demo) no pasó por ninguna transición: queda con
-- las marcas que traiga, vacías si no trae. Si el cambio ya trae una marca puesta a mano, se respeta.
create function public.tg_pedido_casa_editora_marcas_de_la_entrega()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.estado is not distinct from old.estado then
    return new;
  end if;

  if new.estado = 'DESPACHADO' then
    new.despachado_en := coalesce(new.despachado_en, now());
  elsif new.estado = 'RECIBIDO' then
    new.recibido_en := coalesce(new.recibido_en, now());
    -- Lo que faltó, con lo contado hasta ahora. Una línea sin contar (solo la deja así el servidor) cuenta entera.
    new.monto_faltante := (
      select coalesce(sum((coalesce(i.cantidad_autorizada, i.cantidad)
                           - coalesce(i.cantidad_recibida, coalesce(i.cantidad_autorizada, i.cantidad)))::bigint
                          * i.precio_unitario), 0)::bigint
        from public.pedido_item i
       where i.pedido_id = new.id and i.deleted_at is null);
  end if;
  return new;
end;
$$;

comment on function public.tg_pedido_casa_editora_marcas_de_la_entrega() is
  'BEFORE UPDATE OF estado de pedido_casa_editora (0216): al pasar a DESPACHADO guarda despachado_en; al pasar a RECIBIDO '
  'guarda recibido_en y monto_faltante (Σ (despachado − recibido) × precio_unitario de las líneas vivas). Por todo camino. '
  'Un pedido que se carga ya despachado o recibido no pasa por acá.';

revoke all on function public.tg_pedido_casa_editora_marcas_de_la_entrega() from public, anon, authenticated, service_role;

create trigger pedido_casa_editora_marcas_de_la_entrega
  before update of estado on public.pedido_casa_editora
  for each row execute function public.tg_pedido_casa_editora_marcas_de_la_entrega();

-- AFTER UPDATE OF estado: al pasar a RECIBIDO, lo recibido entra al stock de la colportora (movimiento + stock) y queda
-- el evento. DEFINER: el push corre INVOKER y no escribe `stock` ni `movimiento_stock`. Solo corre en la transición
-- (un reintento sobre un pedido ya RECIBIDO no vuelve a sumar).
create function public.tg_pedido_casa_editora_recibido_suma_al_stock()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  r             record;
  v_recibidas   bigint := 0;
  v_despachadas bigint := 0;
begin
  for r in
    select i.producto_id as prod_id,
           coalesce(i.cantidad_autorizada, i.cantidad) as despachada,
           coalesce(i.cantidad_recibida, coalesce(i.cantidad_autorizada, i.cantidad)) as recibida
      from public.pedido_item i
     where i.pedido_id = new.id and i.deleted_at is null
     order by i.producto_id
  loop
    v_despachadas := v_despachadas + r.despachada;
    v_recibidas := v_recibidas + r.recibida;
    if r.recibida > 0 then
      -- Una fila de stock dada de baja cuenta como cero (como en 0126 y 0148).
      insert into public.stock as s (usuario_id, producto_id, cantidad_disponible)
      values (new.colportor_id, r.prod_id, r.recibida)
      on conflict (usuario_id, producto_id) do update
        set cantidad_disponible = case when s.deleted_at is null then s.cantidad_disponible else 0 end
                                  + excluded.cantidad_disponible,
            deleted_at = null;

      insert into public.movimiento_stock (usuario_id, producto_id, tipo, cantidad, fecha, pedido_id)
      values (new.colportor_id, r.prod_id, 'ENTRADA_PEDIDO', r.recibida, coalesce(new.recibido_en, now()), new.id);
    end if;
  end loop;

  perform auditoria.registrar(
    'pedido_recibido', 'pedido_casa_editora', new.id, new.colportor_id,
    jsonb_build_object('unidades_despachadas', v_despachadas,
                       'unidades_recibidas', v_recibidas,
                       'monto_faltante', new.monto_faltante));
  return null;
end;
$$;

comment on function public.tg_pedido_casa_editora_recibido_suma_al_stock() is
  'AFTER UPDATE OF estado de pedido_casa_editora cuando pasa a RECIBIDO (0216): por cada línea viva con cantidad recibida '
  'mayor que 0 deja un movimiento_stock ENTRADA_PEDIDO y suma al stock de la colportora, y deja el evento '
  'pedido_recibido en audit_log. Una línea sin contar cuenta entera (solo el servidor la deja así). DEFINER.';

revoke all on function public.tg_pedido_casa_editora_recibido_suma_al_stock() from public, anon, authenticated, service_role;

create trigger pedido_casa_editora_recibido_suma_al_stock
  after update of estado on public.pedido_casa_editora
  for each row
  when (old.estado is distinct from new.estado and new.estado = 'RECIBIDO')
  execute function public.tg_pedido_casa_editora_recibido_suma_al_stock();

-- ----------------------------------------------------------------------------
-- 3. Lo que el teléfono cambia de un pedido: cancelar o confirmar lo recibido
-- ----------------------------------------------------------------------------

-- Cuerpo de 0124 con la rama de RECIBIDO. Las demás columnas ya las frena el privilegio (UPDATE solo sobre id, estado,
-- created_at y deleted_at); la baja lógica la frena este trigger: un pedido no se borra.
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

  -- Confirmar lo recibido (0216): solo desde DESPACHADO y con todas las líneas contadas. Lo recibido y la diferencia
  -- los calcula el servidor (tg_pedido_casa_editora_marcas_de_la_entrega) y entra al stock al terminar.
  if new.estado = 'RECIBIDO' then
    if old.estado <> 'DESPACHADO' then
      if old.estado in ('RECHAZADO', 'CANCELADO') then
        raise exception 'Este pedido está %: no hay nada que recibir.',
                        case old.estado when 'RECHAZADO' then 'rechazado' else 'cancelado' end
          using errcode = 'RC001';
      end if;
      raise exception 'Este pedido todavía no salió de la casa editora, así que no se puede confirmar lo recibido. Esperá a que figure como despachado.'
        using errcode = 'RC001';
    end if;
    -- La hora que el teléfono dice (0216, mapa §2): creíble o RC004. Sin hora, la pone el servidor. Sin tope contra la hora
    -- en que sube: un teléfono sin señal durante días confirma igual.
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
  'BEFORE UPDATE de pedido_casa_editora, solo para authenticated (0124, 0216): el teléfono solo cancela un pedido por '
  'autorizar (no lo borra; uno autorizado lo cancela el coordinador, 42501) o confirma como recibido uno DESPACHADO '
  'con todas sus líneas contadas (RC001 si no está despachado, RC002 si falta contar una línea) y la hora de recepción del '
  'teléfono (RC004 si es futura o anterior al despacho; sin tope contra la hora de subida). El servidor no pasa por acá.';

-- ¿Se puede confirmar lo recibido de una línea de este pedido de QUIEN LLAMA? null si sí; AJENO si es de otra o no
-- existe; ESTADO si ya no está DESPACHADO. Candado compartido sobre el pedido hasta el final de la transacción: la
-- coordinadora que lo cancela a la vez espera a que la línea quede, o la línea ve el pedido ya cambiado. Volátil por el
-- candado.
create function public.pedido_no_acepta_lo_recibido(p_pedido_id uuid)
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
  if v_estado <> 'DESPACHADO' then
    return 'ESTADO';
  end if;
  return null;
end;
$$;

comment on function public.pedido_no_acepta_lo_recibido(uuid) is
  'null si de este pedido de quien llama (auth.uid()) se puede confirmar lo recibido de una línea (está DESPACHADO); AJENO si '
  'es de otra o no existe; ESTADO si ya no está despachado (0216). Candado compartido sobre el pedido. Interna: la llama '
  'el trigger de pedido_item.';

revoke all on function public.pedido_no_acepta_lo_recibido(uuid) from public, anon, authenticated, service_role;
grant execute on function public.pedido_no_acepta_lo_recibido(uuid) to authenticated;

-- Lo único que el teléfono cambia de una línea es `cantidad_recibida`, una sola vez, de 0 a lo despachado. El resto de
-- las columnas que el privilegio deja ver (por si el motor manda la fila entera) tiene que quedar igual.
create function public.tg_pedido_item_recibido_del_cliente()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_motivo     text;
  v_despachada integer;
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
  'BEFORE UPDATE de pedido_item, solo para authenticated (0216): el teléfono solo confirma cantidad_recibida de una '
  'línea de su pedido DESPACHADO (RC001 si ya no lo está), de 0 a lo despachado (RC003 si pasa; 23514 si es negativa), '
  'una sola vez (42501 si ya estaba confirmada con otra cantidad; con la misma es idempotente). Nada más cambia. El '
  'servidor no pasa por acá.';

revoke all on function public.tg_pedido_item_recibido_del_cliente() from public, anon, authenticated, service_role;

create trigger pedido_item_recibido_del_cliente
  before update on public.pedido_item
  for each row execute function public.tg_pedido_item_recibido_del_cliente();

-- RLS y privilegios: la colportora cambia lo recibido de SUS líneas. El privilegio por columna deja ver las que el
-- motor podría mandar de la fila entera; el trigger de arriba exige que no cambien. El alta ignora `cantidad_recibida`
-- (el trigger de 0124 la deja en null: una línea nace sin contar).
-- El teléfono manda la hora de recepción al confirmar (0216): el cambio lo valida el trigger de arriba; el alta la ignora
-- (por si el motor manda la fila entera: una colportora no nace con un pedido ya recibido).
grant insert (recibido_en) on public.pedido_casa_editora to authenticated;
grant update (recibido_en) on public.pedido_casa_editora to authenticated;

create function public.tg_pedido_casa_editora_alta_sin_recepcion_del_cliente()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') then
    new.recibido_en := null;
  end if;
  return new;
end;
$$;

comment on function public.tg_pedido_casa_editora_alta_sin_recepcion_del_cliente() is
  'BEFORE INSERT de pedido_casa_editora, solo para authenticated (0216): recibido_en se ignora en el alta (solo se manda al '
  'confirmar lo recibido).';

revoke all on function public.tg_pedido_casa_editora_alta_sin_recepcion_del_cliente()
  from public, anon, authenticated, service_role;

create trigger pedido_casa_editora_alta_sin_recepcion_del_cliente
  before insert on public.pedido_casa_editora
  for each row execute function public.tg_pedido_casa_editora_alta_sin_recepcion_del_cliente();

create policy pedido_item_update_propio on public.pedido_item
  for update to authenticated
  using (colportor_id = (select auth.uid()))
  with check (colportor_id = (select auth.uid()));

grant insert (cantidad_recibida) on public.pedido_item to authenticated;
grant update (id, pedido_id, producto_id, cantidad, cantidad_recibida, created_at, deleted_at)
  on public.pedido_item to authenticated;

-- ----------------------------------------------------------------------------
-- 4. El push: confirmar lo recibido no compara versión, y RC001 a RC004 vuelven invalid
-- ----------------------------------------------------------------------------

-- Cuerpo de 0194 con UN cambio: el `update` de un pedido a RECIBIDO y el de una línea con `cantidad_recibida`
-- tampoco comparan `sync_version`, como cancelar (0138, 0148). Confirmar lo recibido es de la colportora y no depende
-- de qué versión de la fila tenía el teléfono (el servidor la pudo subir al recalcular o autorizar); un `conflict` no se
-- reintenta y la confirmación se perdería. Si el pedido ya no está despachado o la línea ya estaba confirmada con otra
-- cantidad, los triggers de arriba la frenan (RC001 / 42501) y el push vuelve `invalid` con el texto; con lo mismo
-- es un éxito idempotente.
create or replace function sync.aplicar_job_interno(p_op_id uuid, p_job jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_entidad   text  := p_job ->> 'entity';
  v_op        text  := p_job ->> 'op';
  v_version   bigint;
  v_payload   jsonb := p_job -> 'payload';
  v_tabla     regclass;
  v_pk_col    text;
  v_push_ok   boolean;
  v_pk        uuid;
  v_usadas    text[];
  v_cache     sync.op_cache%rowtype;
  v_actual    jsonb;
  v_nueva     bigint;
  -- EXECUTE no toca FOUND en PL/pgSQL: hay que leer ROW_COUNT a mano. Con FOUND,
  -- un insert que chocó con una PK existente se reportaría `accepted` porque la
  -- variable venía en true de un SELECT anterior.
  v_filas     integer;
  v_juntado   uuid;
  v_duplicada  uuid;
  v_conservada uuid;
  v_union      jsonb;
  v_juntada    jsonb;
  v_tc_version   text;
  v_tc_aceptado  timestamptz;
  v_tc_ya        boolean;
  v_tc_telefono  timestamptz;
  v_baja         jsonb;
begin
  if p_op_id is null then
    return sync.rechazo(p_op_id, 'OP_ID_REQUERIDO', 'falta client_op_id o no es un uuid');
  end if;

  -- El cache gana sobre cualquier validación. Un op ya aplicado vuelve
  -- `duplicate` y no se re-valida: si no, un job aplicado cuya respuesta se
  -- perdió y que en el reintento cae en una validación quedaría INVALID con la
  -- fila ya escrita, y el colportor vería en la cola de error una venta que ya
  -- cobró. Como acá solo entra lo aplicado, un conflicto anterior no lo activa.
  select * into v_cache from sync.op_cache where client_op_id = p_op_id;
  if found then
    return jsonb_build_object('client_op_id', p_op_id, 'outcome', 'duplicate',
                              'sync_version', v_cache.sync_version);
  end if;

  select e.tabla, e.columna_pk, e.permite_push
    into v_tabla, v_pk_col, v_push_ok
    from sync.entidad e where e.nombre = v_entidad;
  if v_tabla is null then
    return sync.rechazo(p_op_id, 'ENTIDAD_DESCONOCIDA',
                        format('%L no está registrada para sync', v_entidad));
  end if;

  -- 0191: «aceptar los Términos» (BACK-HU-AUTH-011, backend-supabase#267; decisión de Cristian del 11/11, «TyC
  -- s/red»: se acepta sin señal y sube después, como «Duplicado»). No es un upsert: no trae PK ni sync_version y lo
  -- aplica aceptar_terminos(version) (0182), con sus permisos y sus errores. Va antes del chequeo de «solo lectura»:
  -- consentimiento_terminos no acepta filas por el push, solo este trabajo.
  --   · la versión va explícita (la que se leyó y se aceptó en el teléfono); sin ella, PAYLOAD_VACIO.
  --   · aplicada -> `accepted`; ya estaba aceptada -> `duplicate`. Los dos con ya_estaba, version, aceptado_en,
  --     aceptado_en_telefono y el sync_version de la fila, y entran al cache. La hora del teléfono, en la sección 0.
  --   · TC001 (versión no publicada) y 42501 (cuenta dada de baja) salen `invalid` (sync.aplicar_job, abajo).
  if v_op = 'aceptar_terminos' then
    if v_entidad <> 'consentimiento_terminos' then
      return sync.rechazo(p_op_id, 'OP_INVALIDA',
                          format('op %L solo va con la entidad consentimiento_terminos', v_op));
    end if;

    if jsonb_typeof(v_payload -> 'version') is distinct from 'string' then
      return sync.rechazo(p_op_id, 'PAYLOAD_VACIO',
                          'el payload no trae version: la versión de los Términos que se leyó y se aceptó (v1, v2…)');
    end if;

    select a.version, a.aceptado_en, a.ya_estaba
      into v_tc_version, v_tc_aceptado, v_tc_ya
      from public.aceptar_terminos(v_payload ->> 'version') a;

    -- La hora del teléfono, solo en la aceptación nueva y solo si es creíble (si no, null; la aceptación vale igual).
    if not v_tc_ya and jsonb_typeof(v_payload -> 'aceptado_en_telefono') = 'string' then
      perform sync.hora_de_aceptacion_del_telefono(v_tc_version, v_payload ->> 'aceptado_en_telefono');
    end if;

    select c.sync_version, c.aceptado_en_telefono into v_nueva, v_tc_telefono
      from public.consentimiento_terminos c
     where c.usuario_id = auth.uid() and c.version = v_tc_version;

    return sync.registrar(p_op_id, v_entidad, case when v_tc_ya then 'duplicate' else 'accepted' end, v_nueva)
           || jsonb_build_object('ya_estaba', v_tc_ya, 'version', v_tc_version, 'aceptado_en', v_tc_aceptado,
                                 'aceptado_en_telefono', v_tc_telefono);
  end if;

  if not v_push_ok then
    return sync.rechazo(p_op_id, 'ENTIDAD_DE_SOLO_LECTURA',
                        format('%L es una réplica: la app no la escribe', v_entidad));
  end if;

  -- 0101: «marcar como duplicado» (HU-UBI-006, backend-supabase#70; decisión de Cristian del 06/10,
  -- «Duplicado»: «Se encola y sube después»). No es un upsert: no tiene PK ni sync_version, y lo aplica
  -- la misma operación atómica e idempotente de la RPC, `marcar_como_duplicado(B, A)`, con los mismos
  -- permisos y los mismos errores. Va después del cache y de los chequeos de la entidad, y antes de
  -- todo lo que piensa en una fila: el payload trae los dos ids (`duplicada_id` = B, `conservada_id` =
  -- A) y no una PK. Se aplica en su lugar del lote: después de lo que ese teléfono subió de A y de B.
  --   · aplicado -> `accepted`; B ya estaba unida (a A o a otra; A ya se había unido a B) -> `duplicate`,
  --     con `ya_unida: true`. Los dos traen `destino_id` (A, o aquella a la que A ya se había unido) y el
  --     `sync_version` de B, y entran al cache: el reintento con el mismo client_op_id es `duplicate`.
  --   · UB003, UB004, 42501 y CG001 salen como `invalid` (los atrapa sync.aplicar_job, abajo) y una
  --     ubicación que no existe, como `invalid FILA_INEXISTENTE`: ninguno tumba el lote.
  if v_op = 'marcar_como_duplicado' then
    if v_entidad <> 'ubicacion' then
      return sync.rechazo(p_op_id, 'OP_INVALIDA',
                          format('op %L solo va con la entidad ubicacion', v_op));
    end if;

    v_duplicada  := (v_payload ->> 'duplicada_id')::uuid;
    v_conservada := (v_payload ->> 'conservada_id')::uuid;
    if v_duplicada is null or v_conservada is null then
      return sync.rechazo(p_op_id, 'PK_FALTANTE', 'el payload no trae duplicada_id y conservada_id');
    end if;

    begin
      v_union := public.marcar_como_duplicado(v_duplicada, v_conservada);
    exception when no_data_found then
      -- La RPC la levanta (P0002) cuando alguna de las dos no existe.
      return sync.rechazo(p_op_id, 'FILA_INEXISTENTE', sqlerrm);
    end;

    select t.sync_version into v_nueva from public.ubicacion t where t.id = v_duplicada;
    return sync.registrar(p_op_id, v_entidad,
                          case when (v_union ->> 'ya_unida')::boolean then 'duplicate' else 'accepted' end,
                          v_nueva)
           || jsonb_build_object('ya_unida', (v_union ->> 'ya_unida')::boolean,
                                 'destino_id', v_union -> 'destino_id');
  end if;

  v_pk := (v_payload ->> v_pk_col)::uuid;
  if v_pk is null then
    return sync.rechazo(p_op_id, 'PK_FALTANTE',
                        format('el payload no trae %L', v_pk_col));
  end if;

  -- Solo las columnas que el cliente puede escribir (contrato §5.4). Las del
  -- servidor se descartan aunque vengan.
  select array_agg(k) into v_usadas
    from jsonb_object_keys(v_payload) k
   where k = any (sync.columnas_escribibles(v_entidad));

  if v_usadas is null then
    return sync.rechazo(p_op_id, 'PAYLOAD_VACIO',
                        'el payload no trae ninguna columna escribible');
  end if;

  -- ---- insert ----
  if v_op = 'insert' then
    execute format(
      'insert into %s (%s) select %s from jsonb_populate_record(null::%s, $1) x '
      'on conflict (%I) do nothing',
      v_tabla,
      (select string_agg(quote_ident(c), ', ' order by c) from unnest(v_usadas) c),
      (select string_agg('x.' || quote_ident(c), ', ' order by c) from unnest(v_usadas) c),
      v_tabla, v_pk_col
    ) using v_payload;
    get diagnostics v_filas = row_count;

    -- 0064: el insert no insertó nada porque el vínculo se juntó con el que ya tenía la misma persona
    -- en el espacio fundido (el trigger de espacio_persona lo registró). No es un duplicado: el
    -- teléfono tiene que saber cuál es el vínculo que quedó. Reintentar da lo mismo.
    if v_filas = 0 and v_entidad = 'espacio_persona' then
      v_juntado := public.vinculo_juntado(v_pk);
      if v_juntado is not null then
        return jsonb_build_object('client_op_id', p_op_id, 'outcome', 'merged',
                                  'merged_into', v_juntado);
      end if;
    end if;

    execute format('select t.sync_version from %s t where t.%I = $1', v_tabla, v_pk_col)
      into v_nueva using v_pk;

    -- La PK ya existía: el UUID v7 lo generó el dispositivo, así que es la misma
    -- fila y no otra. Éxito idempotente, no error (contrato §7, replay).
    return sync.registrar(p_op_id, v_entidad,
                          case when v_filas > 0 then 'accepted' else 'duplicate' end, v_nueva);
  end if;

  if v_op not in ('update', 'delete') then
    return sync.rechazo(p_op_id, 'OP_INVALIDA', format('op %L', v_op));
  end if;

  -- ---- update / delete ----
  begin
    v_version := (p_job ->> 'sync_version')::bigint;
  exception when data_exception then
    v_version := null;
  end;

  -- 0021: corregir lo que cargó otro con la campaña en la gracia de 0020 (decisión de Cristian
  -- del 02/10 en #52). Antes de leer la fila: la lectura no tiene gracia y no la vería.
  if public.correccion_ajena_en_gracia(v_entidad, v_pk) then
    return sync.rechazo(p_op_id, 'CG001',
                        'La campaña ya terminó: solo se guardan tus ventas y lo que cargaste vos. Lo '
                        'que cargó otra persona queda como estaba. Descartá este cambio.');
  end if;

  execute format('select %s from %s t where t.%I = $1',
                 sync.expresion_json(v_tabla), v_tabla, v_pk_col)
    into v_actual using v_pk;
  if v_actual is null then
    -- 0123: un vínculo que se juntó con otro al llegar no existe como fila (0064): su update o delete
    -- se aplica al que quedó (decisión de Cristian del 23/10, «Edición tarde»), con conflicto si el
    -- que quedó cambió después de la unión. Solo si el id lo subió quien llama; si no, sigue como antes.
    if v_entidad = 'espacio_persona' then
      v_juntada := public.aplicar_a_vinculo_juntado(v_pk, v_op, v_payload);
      if v_juntada is not null then
        if v_juntada ->> 'outcome' = 'conflict' then
          return jsonb_build_object(
            'client_op_id', p_op_id, 'outcome', 'conflict',
            'sync_version', (v_juntada ->> 'sync_version')::bigint,
            'server_row', v_juntada -> 'server_row');
        end if;
        return sync.registrar(p_op_id, v_entidad, 'accepted', (v_juntada ->> 'sync_version')::bigint);
      end if;
    end if;
    -- 0194 («Gracia baja», decisión de Cristian del 11/11, aclarada el 11/11 en #280): a quien quitaron de una campaña
    -- en curso hace 15 días o menos se le aplica la corrección de una casa, un depto o un estado de su ciudad aunque
    -- ya no la lea (también la de lo que cargó otro). Pasados los 15 días, 42501.
    if v_entidad in ('ubicacion', 'espacio', 'house_status') then
      v_baja := public.corregir_en_gracia_de_baja(v_entidad, v_op, v_payload, v_version);
      if v_baja is not null then
        if v_baja ->> 'outcome' = 'conflict' then
          return jsonb_build_object(
            'client_op_id', p_op_id, 'outcome', 'conflict',
            'sync_version', (v_baja ->> 'sync_version')::bigint,
            'server_row', v_baja -> 'server_row');
        end if;
        return sync.registrar(p_op_id, v_entidad, 'accepted', (v_baja ->> 'sync_version')::bigint);
      end if;
    end if;
    return sync.rechazo(p_op_id, 'FILA_INEXISTENTE',
                        format('%s no existe en %s', v_pk, v_entidad));
  end if;

  -- 0148 («Cancelar tr.», decisión de Cristian del 28/10): lo mismo para la transferencia de stock que pidió la
  -- colportora: cancelarla no compara versión (el servidor le fija el número y el teléfono puede tener una vieja).
  -- 0138 («Cancelar ped», decisión de Cristian del 27/10): cancelar un pedido propio que está por autorizar NO
  -- compara versión. Cancelar es "no lo quiero" y no depende de qué versión del pedido tenía el teléfono (las
  -- líneas, el monto y el aviso del límite se recalculan en el servidor y el teléfono puede tener una vieja). Se
  -- aplica sobre la versión que hay. Si el pedido ya no está por autorizar, el trigger de pedido_casa_editora
  -- (0124) lo frena con su aviso (42501: el coordinador ya lo autorizó, pedile que lo cancele) y el push vuelve
  -- `invalid` con el texto; si ya estaba cancelado, no cambia nada. Una cancelación nunca vuelve atrás a
  -- «por autorizar»: ese cambio no es una cancelación y sigue comparando versión (y el trigger lo frena).
  -- 0216 («Recibido», decisión de Cristian del 30/11): confirmar lo recibido tampoco compara versión: ni el update del
  -- pedido a RECIBIDO ni el de una línea con su `cantidad_recibida`. Los triggers de pedido_casa_editora y pedido_item
  -- validan (solo la dueña, solo desde DESPACHADO, de 0 a lo despachado, una sola vez); una confirmación repetida con lo
  -- mismo es un éxito idempotente.
  if v_op = 'update'
     and ((v_entidad in ('pedido_casa_editora', 'transferencia_stock') and v_payload ->> 'estado' = 'CANCELADO')
          or (v_entidad = 'pedido_casa_editora' and v_payload ->> 'estado' = 'RECIBIDO')
          or (v_entidad = 'pedido_item' and v_payload ->> 'cantidad_recibida' is not null)) then
    v_version := (v_actual ->> 'sync_version')::bigint;
  end if;

  -- LWW por sync_version (contrato §5.4). Si el servidor tiene una más nueva,
  -- gana él y devuelve su fila: el cliente resuelve sin un pull extra.
  if v_version is null or (v_actual ->> 'sync_version')::bigint <> v_version then
    return jsonb_build_object(
      'client_op_id', p_op_id, 'outcome', 'conflict',
      'sync_version', (v_actual ->> 'sync_version')::bigint,
      'server_row', v_actual);
  end if;

  -- La versión va en el WHERE del propio UPDATE, no solo en el `if` de arriba.
  --
  -- Entre aquel SELECT y este UPDATE hay una ventana: en READ COMMITTED otra
  -- transacción puede bumpear la fila justo ahí. El UPDATE quedaría esperando el
  -- lock, y al soltarse re-leería la fila y escribiría igual, pisando el cambio
  -- ajeno y devolviendo `accepted` con una versión que el cliente creía vieja.
  -- Es la actualización perdida clásica, y acá significa que el estado de una
  -- ubicación que dos dispositivos tocaron a la vez queda en el que llegó
  -- primero, sin que nadie se entere.
  --
  -- Con la versión en el WHERE es un compare-and-swap: o aplica sobre la versión
  -- que el cliente esperaba, o no aplica y se reporta como conflicto.
  --
  -- sync_version, updated_at y xmin_w no se asignan acá: los pone el trigger de
  -- auditoría del 0001 (§8), que corre igual venga la escritura de donde venga.
  if v_op = 'delete' then
    execute format('update %s t set deleted_at = now() where t.%I = $1 and t.sync_version = $2',
                   v_tabla, v_pk_col) using v_pk, v_version;
  else
    execute format(
      'update %s t set %s from jsonb_populate_record(null::%s, $1) x '
      'where t.%I = $2 and t.sync_version = $3',
      v_tabla,
      (select string_agg(format('%I = x.%I', c, c), ', ' order by c) from unnest(v_usadas) c),
      v_tabla, v_pk_col
    ) using v_payload, v_pk, v_version;
  end if;
  get diagnostics v_filas = row_count;

  if v_filas = 0 then
    -- Otro escritor ganó la carrera entre el SELECT y el UPDATE.
    execute format('select %s from %s t where t.%I = $1',
                   sync.expresion_json(v_tabla), v_tabla, v_pk_col)
      into v_actual using v_pk;
    return jsonb_build_object(
      'client_op_id', p_op_id, 'outcome', 'conflict',
      'sync_version', (v_actual ->> 'sync_version')::bigint,
      'server_row', v_actual);
  end if;

  execute format('select t.sync_version from %s t where t.%I = $1', v_tabla, v_pk_col)
    into v_nueva using v_pk;
  return sync.registrar(p_op_id, v_entidad, 'accepted', v_nueva);
end;
$$;

comment on function sync.aplicar_job_interno(uuid, jsonb) is
  'Aplica un job del push. Además de insert/update/delete de una entidad (0002, 0021, 0064), '
  'op ''marcar_como_duplicado'' con entity ''ubicacion'' y payload {duplicada_id, conservada_id}: llama a '
  'marcar_como_duplicado(B, A) y responde accepted, o duplicate con ya_unida (0101, HU-UBI-006); y op '
  '''aceptar_terminos'' con entity ''consentimiento_terminos'' y payload {version}: llama a aceptar_terminos(version) y '
  'responde accepted, o duplicate si ya estaba aceptada, con ya_estaba, version, aceptado_en y aceptado_en_telefono; '
  'guarda la hora del teléfono del payload (aceptado_en_telefono) si es creíble (0191, HU-AUTH-011). El '
  'update o delete de un espacio_persona que se juntó con otro al llegar se aplica al que quedó, con '
  'conflicto si cambió desde la unión (0123). El update de un pedido_casa_editora o de una transferencia_stock a '
  'CANCELADO no compara versión (0138, 0148), ni el de un pedido a RECIBIDO ni el de una línea de pedido con su '
  'cantidad_recibida (0216). El update o delete de una ubicacion, un espacio o un house_status '
  'que ya no lee, de quien quitaron de una campaña en curso hace 15 días o menos, lo aplica '
  'corregir_en_gracia_de_baja() (0194).';

-- Igual que en 0191, más RC001 a RC004 (0216): los códigos de confirmar lo recibido. INVALID como el resto, sin tumbar
-- el lote. Sus privilegios siguen (create or replace los conserva).
create or replace function sync.aplicar_job(p_job jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_id          uuid;
  v_restriccion text;
begin
  -- El cast va adentro del bloque protegido: un client_op_id malformado es un
  -- payload inválido, no un 500.
  begin
    v_id := (p_job ->> 'client_op_id')::uuid;
  exception when data_exception then
    v_id := null;
  end;

  return sync.aplicar_job_interno(v_id, p_job);
exception
  -- Clase 22, clase 23 y 42501: el payload está mal o la RLS rechazó la fila. INVALID, sin
  -- reintento automático, y sin tumbar al resto del lote (ver 0002).
  --
  -- Menos D1 (0017): misma dirección a menos de 100 m de otra ubicación viva. No es un payload
  -- roto: la fila es buena y la resuelve el colportor en la vista 10. Vuelve como conflicto, sin
  -- server_row (no hay fila del servidor que aplicar), y no entra al cache de client_op_id.
  when data_exception or integrity_constraint_violation or insufficient_privilege then
    get stacked diagnostics v_restriccion = constraint_name;
    if sqlstate = '23505' and v_restriccion = 'ubicacion_direccion_unica' then
      return jsonb_build_object(
        'client_op_id', v_id,
        'outcome', 'conflict',
        'code', sqlstate,
        'constraint', v_restriccion,
        'message', sqlerrm
      );
    end if;
    return jsonb_build_object(
      'client_op_id', v_id,
      'outcome', 'invalid',
      'code', sqlstate,
      'message', sqlerrm
    );
  -- La baja de una casa con ventas o con visitas de otro colportor (0018), la corrección ajena en la
  -- gracia (CG001, 0021), reactivar una casa que se unió a otra (UB005, 0051) y los topes de las cuotas
  -- (AG001 a AG003, 0068) y anular un cobro fuera de plazo, con el ticket validado o ya anulado (CB001 a
  -- CB003, CB005 y CB006, 0072), el cobro que ya no se puede cambiar, la hora de anulación inválida y la anulación fuera de la
  -- gracia (CB007 a CB009, 0131), anular una devolución pasadas las 24 h, con una hora inválida o fuera de la gracia
  -- (DV001 a DV004, 0172), aceptar los Términos con una versión que no es una publicada (TC001, 0191) y la unión de duplicados con A de baja o con B = A (UB003 y UB004, 0101) y confirmar lo recibido de un pedido (RC001 a RC004, 0216): códigos propios, que la
  -- app traduce a un aviso. INVALID como el resto, sin tumbar el lote.
  when sqlstate 'UB001' or sqlstate 'UB002' or sqlstate 'UB003' or sqlstate 'UB004' or sqlstate 'CG001' or sqlstate 'UB005'
    or sqlstate 'AG001' or sqlstate 'AG002' or sqlstate 'AG003'
    or sqlstate 'CB001' or sqlstate 'CB002' or sqlstate 'CB003' or sqlstate 'CB005' or sqlstate 'CB006'
    or sqlstate 'CB007' or sqlstate 'CB008' or sqlstate 'CB009'
    or sqlstate 'DV001' or sqlstate 'DV002' or sqlstate 'DV003' or sqlstate 'DV004'
    or sqlstate 'TC001'
    or sqlstate 'RC001' or sqlstate 'RC002' or sqlstate 'RC003' or sqlstate 'RC004' then
    return jsonb_build_object(
      'client_op_id', v_id,
      'outcome', 'invalid',
      'code', sqlstate,
      'message', sqlerrm
    );
end;
$$;

-- ----------------------------------------------------------------------------
-- 5. Lo que no llegó: la coordinadora descuenta o espera
-- ----------------------------------------------------------------------------

-- SECURITY DEFINER, VOLATILE, EXECUTE solo para `authenticated`. Permiso de decisión (el mismo de autorizar): ADMIN, o
-- COORDINADOR de la campaña a la que pertenece el pedido, con el colportor inscripto y el plazo de escritura abierto
-- (`pedido_para(…, true)`, que además bloquea la fila: dos coordinadores a la vez no descuentan dos veces).
create function public.decidir_lo_que_no_llego(p_pedido_id uuid, p_decision text)
returns table (pedido_id uuid, estado text, faltante_decision text, monto_faltante bigint, monto_descontado bigint,
               decidido_en timestamptz, ya_estaba boolean)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_pedido  public.pedido_casa_editora;
  v_ahora   timestamptz := clock_timestamp();
begin
  v_pedido := public.pedido_para(p_pedido_id, true);

  if p_decision is null or p_decision not in ('DESCONTAR', 'ESPERAR') then
    raise exception 'Elegí qué hacer con lo que no llegó: descontarlo de la deuda (DESCONTAR) o esperar a que llegue (ESPERAR).'
      using errcode = 'PE008';
  end if;
  if v_pedido.estado <> 'RECIBIDO' then
    raise exception 'Lo que no llegó se decide cuando la colportora confirma lo recibido, y este pedido todavía no lo está. Recargá la bandeja para ver cómo quedó.'
      using errcode = 'PE006';
  end if;
  if coalesce(v_pedido.monto_faltante, 0) = 0 then
    raise exception 'A este pedido no le falta nada: llegó todo lo autorizado, así que no hay nada que descontar ni esperar.'
      using errcode = 'PE007';
  end if;

  -- Un reintento (o la otra coordinadora, con la misma decisión) no hace nada dos veces.
  if v_pedido.faltante_decision = p_decision then
    return query
      select v_pedido.id, v_pedido.estado, v_pedido.faltante_decision, v_pedido.monto_faltante,
             v_pedido.monto_descontado, v_pedido.faltante_decidido_en, true;
    return;
  end if;
  if v_pedido.faltante_decision = 'DESCONTAR' then
    raise exception 'Ya se descontó lo que no llegó de este pedido y no se cambia. Si llegó después, avisale a un administrador.'
      using errcode = 'PE009';
  end if;

  update public.pedido_casa_editora pe
     set faltante_decision = p_decision,
         faltante_decidido_por = auth.uid(),
         faltante_decidido_en = v_ahora,
         monto_descontado = case when p_decision = 'DESCONTAR' then pe.monto_faltante end
   where pe.id = v_pedido.id;

  if p_decision = 'DESCONTAR' then
    perform public.mover_deuda_casa_editora(v_pedido.colportor_id, -v_pedido.monto_faltante);
    perform auditoria.registrar(
      'pedido_faltante_descontado', 'pedido_casa_editora', v_pedido.id, v_pedido.colportor_id,
      jsonb_build_object('monto_faltante', v_pedido.monto_faltante,
                         'monto_descontado', v_pedido.monto_faltante,
                         'monto_autorizado', v_pedido.monto_autorizado));
  else
    perform auditoria.registrar(
      'pedido_faltante_en_espera', 'pedido_casa_editora', v_pedido.id, v_pedido.colportor_id,
      jsonb_build_object('monto_faltante', v_pedido.monto_faltante));
  end if;

  return query
    select v_pedido.id, v_pedido.estado, p_decision, v_pedido.monto_faltante,
           case when p_decision = 'DESCONTAR' then v_pedido.monto_faltante end, v_ahora, false;
end;
$$;

comment on function public.decidir_lo_que_no_llego(uuid, text) is
  'Vista 35, HU-STK-003 (0216, backend-supabase#334; decisión «No llegó» de Cristian, 30/11): la coordinadora decide qué hacer '
  'con lo que no llegó de un pedido RECIBIDO (monto_faltante > 0). DESCONTAR baja la deuda de la colportora por '
  'monto_faltante (cuenta_colportor.deuda_total), deja monto_descontado y el evento pedido_faltante_descontado, y es '
  'definitivo; ESPERAR no toca la deuda (evento pedido_faltante_en_espera) y puede pasar después a DESCONTAR. Repetir '
  'la decisión que ya está devuelve ya_estaba = true sin tocar nada. Errores: 42501; PE001 el pedido no existe; PE006 no '
  'está recibido; PE007 no falta nada; PE008 decisión inválida; PE009 ya se descontó.';

revoke all on function public.decidir_lo_que_no_llego(uuid, text)
  from public, anon, authenticated, service_role;
grant execute on function public.decidir_lo_que_no_llego(uuid, text) to authenticated;

-- ----------------------------------------------------------------------------
-- 6. El saldo por pedido, después de descontar
-- ----------------------------------------------------------------------------

-- Cuerpo de 0168 con UN cambio: el monto de cada pedido es `monto_autorizado − monto_descontado` (y `monto_total` si
-- todavía no se autorizó), así la suma de los saldos por pedido da la deuda total también después de descontar lo que
-- no llegó (decisión del 30/11, regla R1, sobre docs-organizacion#230).
create or replace function public.mi_deuda_con_la_casa_editora()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid       uuid := auth.uid();
  v_deuda     bigint;
  v_hace_7    bigint;
  v_depositos bigint;
  v_tarjetas  bigint;
  v_pagado    bigint;
  v_suma      bigint;
  v_pedidos   jsonb;
begin
  if v_uid is null then
    raise exception 'Iniciá sesión para ver tu deuda con la casa editora.' using errcode = '42501';
  end if;

  -- La deuda real: la de la cuenta (una cuenta dada de baja no debe nada).
  select cu.deuda_total into v_deuda
    from public.cuenta_colportor cu
   where cu.usuario_id = v_uid and cu.deleted_at is null;
  v_deuda := coalesce(v_deuda, 0);

  -- La de hace 7 días exactos (7 × 24 h): la última registrada hasta entonces; null si no hay un registro de aquel momento.
  select h.deuda into v_hace_7
    from public.cuenta_deuda_historial h
   where h.usuario_id = v_uid and h.deleted_at is null
     and h.desde <= now() - interval '7 days'
   order by h.desde desc, h.id desc
   limit 1;

  -- Lo que pagaron los depósitos validados a la casa editora.
  select coalesce(sum(d.monto), 0)::bigint into v_depositos
    from public.deposito d
   where d.colportor_id = v_uid and d.deleted_at is null
     and d.concepto = 'CASA_EDITORA' and d.validado_en is not null;

  -- Y los cobros con tarjeta validados (0165): pagan como un depósito.
  select coalesce(sum(t.monto), 0)::bigint into v_tarjetas
    from public.ticket t
   where t.usuario_id = v_uid and t.deleted_at is null
     and t.tipo = 'COBRO_TARJETA' and t.estado = 'VALIDADO';

  v_pagado := v_depositos + v_tarjetas;

  -- Los pedidos que cargaron la deuda, del más viejo al más nuevo, con lo que cubrió lo pagado.
  with pedidos as (
    select p.id, p.numero, p.fecha_pedido, p.estado,
           coalesce(p.monto_autorizado, p.monto_total) - coalesce(p.monto_descontado, 0) as monto,
           coalesce(sum(coalesce(p.monto_autorizado, p.monto_total) - coalesce(p.monto_descontado, 0))
                      over (order by p.fecha_pedido, p.numero, p.id
                            rows between unbounded preceding and 1 preceding), 0) as antes
      from public.pedido_casa_editora p
     where p.colportor_id = v_uid and p.deleted_at is null
       and p.estado in ('AUTORIZADO', 'DESPACHADO', 'RECIBIDO')
  ),
  repartido as (
    select q.*,
           least(q.monto, greatest(v_pagado - q.antes, 0)) as pagado
      from pedidos q
  ),
  con_saldo as (
    select r.*, r.monto - r.pagado as saldo
      from repartido r
  )
  select coalesce(sum(s.saldo), 0)::bigint,
         coalesce(jsonb_agg(
           jsonb_build_object(
             'pedido_id', s.id,
             'numero', s.numero,
             'fecha_pedido', s.fecha_pedido,
             'estado', s.estado,
             'monto', s.monto,
             'pagado', s.pagado,
             'saldo', s.saldo,
             'lineas', coalesce((
               select jsonb_agg(jsonb_build_object('producto_id', i.producto_id,
                                                   'nombre', pr.nombre,
                                                   'cantidad', coalesce(i.cantidad_autorizada, i.cantidad))
                                order by pr.nombre, i.producto_id)
                 from public.pedido_item i
                 join public.producto pr on pr.id = i.producto_id
                where i.pedido_id = s.id and i.deleted_at is null
                  and coalesce(i.cantidad_autorizada, i.cantidad) > 0
             ), '[]'::jsonb))
           order by s.fecha_pedido, s.numero, s.id) filter (where s.saldo > 0), '[]'::jsonb)
    into v_suma, v_pedidos
    from con_saldo s;

  return jsonb_build_object(
    'deuda_total', v_deuda,
    'deuda_hace_7_dias', v_hace_7,
    'suma_de_saldos', v_suma,
    'depositos_validados', v_depositos,
    'tarjetas_validadas', v_tarjetas,
    'pedidos', v_pedidos);
end;
$$;

comment on function public.mi_deuda_con_la_casa_editora() is
  'Vista 33B, HU-CTA-002 (0164, backend-supabase#235; 0165 y 0168, #243): la deuda de la colportora autenticada con la '
  'casa editora. Devuelve jsonb: deuda_total (la real, cuenta_colportor), deuda_hace_7_dias (la que figuraba hace 7 '
  'días exactos según cuenta_deuda_historial, sea cual sea la causa del cambio; null si no hay un registro de aquel '
  'momento), suma_de_saldos, depositos_validados, tarjetas_validadas y pedidos (solo los de saldo > 0, el más viejo '
  'primero, con monto, pagado, saldo y lineas). Los depósitos validados a la casa editora y los cobros con tarjeta '
  'validados pagan primero el pedido más viejo (decisiones «Pagado ped.», 03/11, y «Tarjeta ped.», 04/11); los '
  'pedidos son los AUTORIZADO, DESPACHADO y RECIBIDO con monto_autorizado (o monto_total) menos monto_descontado (lo que la '
  'coordinadora descontó de lo que no llegó, 0216). Si deuda_total no coincide '
  'con suma_de_saldos, algo más la movió (transferencia, alquiler). Solo lo suyo (auth.uid()); 42501 sin sesión.';

-- ----------------------------------------------------------------------------
-- 7. La bandeja ve el pedido contra lo recibido
-- ----------------------------------------------------------------------------

-- Cuerpos de 0204 (pedidos_de_campania) y 0198 (pedido_lineas) con columnas nuevas AL FINAL. Cambian el tipo de
-- retorno: drop + create, con los privilegios de antes.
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
               monto_faltante bigint, faltante_decision text, monto_descontado bigint)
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
           case when pe.estado = 'PENDIENTE_AUTORIZACION'
                then public.supera_limite_de_deuda_por(i.usuario_id, p_campania_id, pe.monto_total) end,
           pe.despachado_en,
           pe.recibido_en,
           case when pe.estado = 'RECIBIDO' then ln.unidades_recibidas end,
           pe.monto_faltante,
           pe.faltante_decision,
           pe.monto_descontado
      from public.campania_colportor i
      join public.pedido_casa_editora pe
        on pe.colportor_id = i.usuario_id
       and pe.deleted_at is null
       and pe.estado in ('PENDIENTE_AUTORIZACION', 'AUTORIZADO', 'DESPACHADO', 'RECIBIDO', 'RECHAZADO')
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
              (coalesce(sum(coalesce(it.cantidad_recibida, it.cantidad_autorizada, it.cantidad)), 0))::integer as unidades_recibidas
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
  'despachado, recibido, rechazado; sin borradores ni cancelados), el más reciente primero, con la ciudad de la zona actual del '
  'colportor, el número visible («Pedido #231»), lo pedido y lo autorizado, el motivo del rechazo y hasta cuándo se puede deshacer lo '
  'decidido. limite_deuda es el límite de la campaña en centavos (null = sin límite); supera_limite_por, solo en un '
  'pedido por autorizar, cuánto pasa el límite la deuda del colportor más el pedido (null si no lo pasa). '
  'Desde 0216, al final: despachado_en, recibido_en, unidades_recibidas (solo en RECIBIDO), monto_faltante (lo que no llegó), '
  'faltante_decision (DESCONTAR, ESPERAR o null) y monto_descontado. '
  'Errores: 42501 sin permiso; CZ001 campaña inexistente. Una campaña terminada se lee.';

revoke all on function public.pedidos_de_campania(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.pedidos_de_campania(uuid) to authenticated;

drop function public.pedido_lineas(uuid);

create function public.pedido_lineas(p_pedido_id uuid)
returns table (producto_id uuid, producto_nombre text,
               cantidad integer, cantidad_autorizada integer, precio_unitario bigint,
               subtotal bigint, subtotal_autorizado bigint, stock integer,
               cantidad_recibida integer)
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_pedido  public.pedido_casa_editora;
begin
  v_pedido := public.pedido_para(p_pedido_id, false);

  return query
    select it.producto_id,
           pr.nombre,
           it.cantidad,
           it.cantidad_autorizada,
           it.precio_unitario,
           it.cantidad::bigint * it.precio_unitario,
           coalesce(it.cantidad_autorizada, it.cantidad)::bigint * it.precio_unitario,
           coalesce(st.cantidad_disponible, 0),
           it.cantidad_recibida
      from public.pedido_item it
      join public.producto pr on pr.id = it.producto_id
      left join public.stock st
             on st.usuario_id = v_pedido.colportor_id
            and st.producto_id = it.producto_id
            and st.deleted_at is null
     where it.pedido_id = v_pedido.id and it.deleted_at is null
     order by pr.nombre, it.producto_id;
end;
$$;

comment on function public.pedido_lineas(uuid) is
  'Vista 35, HU-STK-003 (0112, 0198, 0216): las líneas del pedido con su costo unitario de la casa editora (la foto de '
  'precio_base_compra al pedir), lo pedido, lo autorizado (null = lo pedido), los subtotales, el stock que '
  'el colportor tiene hoy de ese producto (puede ser negativo, tal cual) y, al final, lo que confirmó recibir de la línea '
  '(cantidad_recibida; null = todavía sin contar). Errores: 42501 sin permiso; PE001 si el pedido no existe.';

revoke all on function public.pedido_lineas(uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.pedido_lineas(uuid) to authenticated;
