-- ============================================================================
-- Chequeo de la historia de los colportores de Libertador San Martín (solo lectura; demo-lsm-actividad.sql)
--
-- Una sola consulta (corre con `supabase db query --read-only` y en el SQL Editor): por cada colportor inscripto en la
-- campaña de LSM, lo que tiene en LSM y si alcanza para que cada pantalla de la app y del panel muestre algo (`ok`).
-- Lo «de LSM» es lo que cuelga de las casas de la ciudad (visitas, ventas, cobros, entregas, agenda), los depósitos y
-- pedidos de la campaña o del catálogo de LSM, y la cuenta de saldo del colportor (que es una sola por persona).
-- Se corre con `psql -f` o `supabase db query --remote=ohdsavwpasfpapbyutrv --read-only -f supabase/seed-demo/chequeo-demo-lsm.sql`.
-- No cambia nada.
-- ============================================================================

with
camp as (select 'dede0000-0000-7000-8003-000000000002'::uuid as id, date '2026-11-30' as hoy),
col as (
  select u.id uid, u.email, cc.created_at alta
    from public.usuario u
    join public.campania_colportor cc on cc.usuario_id = u.id and cc.deleted_at is null
   where cc.campania_id = (select id from camp)
     and lower(u.email) in ('colportor.demo@example.com', 'colportor1.demo@example.com', 'colportor2.demo@example.com', 'colportor3.demo@example.com')),
ubi as (select u.* from public.ubicacion u where u.ciudad_id = 'dede0000-0000-7000-8002-000000000001' and u.deleted_at is null),
esp as (select e.id from public.espacio e join ubi on ubi.id = e.ubicacion_id where e.deleted_at is null),
vis as (select v.* from public.visita v where v.espacio_id in (select id from esp) and v.deleted_at is null),
ven as (select v.* from public.venta v join public.espacio_persona ep on ep.id = v.espacio_persona_id
         where ep.espacio_id in (select id from esp) and v.deleted_at is null),
cob as (select c.*, v.colportor_id from public.cobranza c join ven v on v.id = c.venta_id where c.deleted_at is null and c.anulado_at is null),
ent as (select e.*, v.colportor_id from public.entrega e join ven v on v.id = e.venta_id where e.deleted_at is null),
age as (select a.* from public.agenda a where a.espacio_id in (select id from esp) and a.deleted_at is null),
dep as (select d.*, t.estado ticket_estado from public.deposito d left join public.ticket t on t.id = d.ticket_id
         where d.campania_id = (select id from camp) and d.deleted_at is null),
ped as (select p.* from public.pedido_casa_editora p
         where p.deleted_at is null and exists (select 1 from public.pedido_item i where i.pedido_id = p.id and i.producto_id::text like 'dede0000-0000-7000-8005-%')),
fila as (
  select c.email, x.orden, x.chequeo, x.valor, x.ok
    from col c
    cross join lateral (values
      (1, 'casas registradas por el colportor en LSM (Equipo · Casas registradas)',
          (select count(*) from ubi where ubi.created_by = c.uid and ubi.created_at >= c.alta)::text,
          (select count(*) from ubi where ubi.created_by = c.uid and ubi.created_at >= c.alta) > 0),
      (2, 'casas suyas fuera del rectángulo de LSM',
          (select count(*) from ubi where ubi.created_by = c.uid and not (ubi.lat between -32.095 and -32.04 and ubi.lon between -60.495 and -60.43))::text,
          (select count(*) from ubi where ubi.created_by = c.uid and ubi.id::text like 'dede0000-0000-7000-8301-%'
                                      and not (ubi.lat between -32.095 and -32.04 and ubi.lon between -60.495 and -60.43)) = 0),
      (3, 'jornadas en LSM (cerradas / abiertas): ninguna queda abierta',
          (select count(distinct j.id) filter (where j.fin is not null) || ' / ' || count(distinct j.id) filter (where j.fin is null)
             from public.jornada j join vis on vis.jornada_id = j.id where j.colportor_id = c.uid and j.deleted_at is null),
          (select count(distinct j.id) filter (where j.fin is not null) >= 3 and count(distinct j.id) filter (where j.fin is null) = 0
             from public.jornada j join vis on vis.jornada_id = j.id where j.colportor_id = c.uid and j.deleted_at is null)
          and not exists (select 1 from public.jornada j where j.colportor_id = c.uid and j.fin is null and j.deleted_at is null)),
      (4, 'visitas por resultado',
          (select string_agg(r || '=' || n, ' ' order by r) from (select tipo_resultado r, count(*) n from vis where vis.colportor_id = c.uid group by 1) q),
          (select count(distinct tipo_resultado) from vis where vis.colportor_id = c.uid) >= 3),
      (5, 'ventas (con saldo)',
          (select count(*) || ' (' || count(*) filter (where v.monto_total > coalesce((select sum(cb.monto) from cob cb where cb.venta_id = v.id), 0)) || ')'
             from ven v where v.colportor_id = c.uid),
          (select count(*) from ven v where v.colportor_id = c.uid) >= 3),
      (6, 'cobros por medio',
          (select string_agg(m || '=' || n, ' ' order by m) from (select medio m, count(*) n from cob where cob.colportor_id = c.uid group by 1) q),
          (select count(distinct medio) from cob where cob.colportor_id = c.uid) >= 2),
      (7, 'cuotas: vencidas sin cobrar / por cobrar esta semana / cumplidas',
          (select count(*) filter (where a.estado = 'PROGRAMADA' and a.fecha_programada::date < (select hoy from camp))
                  || ' / ' || count(*) filter (where a.estado = 'PROGRAMADA' and a.fecha_programada::date between (select hoy from camp) and (select hoy from camp) + 6)
                  || ' / ' || count(*) filter (where a.estado = 'CUMPLIDA')
             from age a where a.colportor_id = c.uid and a.tipo = 'COBRANZA'),
          (select count(*) from age a where a.colportor_id = c.uid and a.tipo = 'COBRANZA' and a.estado = 'PROGRAMADA') > 0),
      (8, 'agenda de hoy / de los próximos 7 días',
          (select count(*) filter (where a.fecha_programada::date = (select hoy from camp)) || ' / '
                  || count(*) filter (where a.fecha_programada::date between (select hoy from camp) + 1 and (select hoy from camp) + 7)
             from age a where a.colportor_id = c.uid and a.estado = 'PROGRAMADA'),
          (select count(*) from age a where a.colportor_id = c.uid and a.estado = 'PROGRAMADA'
              and a.fecha_programada::date between (select hoy from camp) and (select hoy from camp) + 7) > 0),
      (9, 'entregas hechas / pendientes / con stock inconsistente',
          (select count(*) filter (where not e.pendiente) || ' / ' || count(*) filter (where e.pendiente) || ' / ' || count(*) filter (where e.stock_inconsistente)
             from ent e where e.colportor_id = c.uid),
          -- Las de esta tanda no pueden quedar inconsistentes (las cargadas desde la app quedan como están).
          (select count(*) filter (where e.stock_inconsistente and e.id::text like 'dede0000-0000-7000-830a-%') from ent e where e.colportor_id = c.uid) = 0
          and (select count(*) from ent e where e.colportor_id = c.uid) > 0),
      (10, 'stock: títulos del catálogo de LSM / con cantidad negativa',
          (select count(*) filter (where s.cantidad_disponible > 0) || ' / ' || count(*) filter (where s.cantidad_disponible < 0)
             from public.stock s where s.usuario_id = c.uid and s.deleted_at is null and s.producto_id::text like 'dede0000-0000-7000-8005-%'),
          (select count(*) filter (where s.cantidad_disponible < 0) from public.stock s where s.usuario_id = c.uid and s.deleted_at is null) = 0
          and (select count(*) from public.stock s where s.usuario_id = c.uid and s.deleted_at is null and s.cantidad_disponible > 0
                  and s.producto_id::text like 'dede0000-0000-7000-8005-%') > 0),
      (11, 'movimientos de stock (entradas / salidas)',
          (select count(*) filter (where m.tipo like 'ENTRADA%' or m.tipo = 'AJUSTE_ENTRADA') || ' / ' || count(*) filter (where m.tipo like 'SALIDA%' or m.tipo = 'AJUSTE_SALIDA')
             from public.movimiento_stock m where m.usuario_id = c.uid and m.deleted_at is null and m.producto_id::text like 'dede0000-0000-7000-8005-%'),
          (select count(*) filter (where m.tipo like 'SALIDA%') from public.movimiento_stock m
            where m.usuario_id = c.uid and m.deleted_at is null and m.producto_id::text like 'dede0000-0000-7000-8005-%') > 0),
      (12, 'pedidos a la casa editora por estado',
          (select string_agg(e || '=' || n, ' ' order by e) from (select estado e, count(*) n from ped where ped.colportor_id = c.uid group by 1) q),
          (select count(distinct estado) from ped where ped.colportor_id = c.uid) >= 2),
      (13, 'depósitos de la campaña (confirmados / sin confirmar / rechazados)',
          (select count(*) filter (where d.validado_en is not null) || ' / '
                  || count(*) filter (where d.validado_en is null and d.rechazado_en is null and d.ticket_estado is distinct from 'RECHAZADO') || ' / '
                  || count(*) filter (where d.rechazado_en is not null or d.ticket_estado = 'RECHAZADO')
             from dep d where d.colportor_id = c.uid),
          (select count(*) filter (where d.validado_en is not null) from dep d where d.colportor_id = c.uid) > 0
          and (select count(*) filter (where d.validado_en is null and d.rechazado_en is null) from dep d where d.colportor_id = c.uid) > 0),
      (14, 'alquiler de LSM (monto / pagado / por validar / debe)',
          (select ca.alquiler_monto || ' / ' || ca.alquiler_pagado || ' / ' || ca.alquiler_por_validar || ' / ' || ca.alquiler_debe
             from public.cuenta_alquiler ca where ca.usuario_id = c.uid and ca.campania_id = (select id from camp) and ca.deleted_at is null),
          exists (select 1 from public.cuenta_alquiler ca where ca.usuario_id = c.uid and ca.campania_id = (select id from camp) and ca.deleted_at is null)),
      (15, 'cuenta: deuda con la casa / depositado / en mano / por cobrar',
          (select cu.deuda_total || ' / ' || cu.dinero_depositado || ' / ' || cu.dinero_en_mano || ' / ' || cu.dinero_por_cobrar
             from public.cuenta_colportor cu where cu.usuario_id = c.uid and cu.deleted_at is null),
          (select cu.deuda_total > 0 from public.cuenta_colportor cu where cu.usuario_id = c.uid and cu.deleted_at is null)),
      (16, '«En mano» guardado = efectivo cobrado − depositado (lo que calcula efectivo_en_mano())',
          (select cu.dinero_en_mano || ' = ' || greatest(
                    coalesce((select sum(cb.monto) from public.cobranza cb join public.venta v on v.id = cb.venta_id
                               where v.colportor_id = c.uid and v.deleted_at is null and cb.medio = 'EFECTIVO' and cb.deleted_at is null and cb.anulado_at is null), 0)
                  - coalesce((select sum(d.monto) from public.deposito d left join public.ticket t on t.id = d.ticket_id
                               where d.colportor_id = c.uid and d.deleted_at is null and d.rechazado_en is null and t.estado is distinct from 'RECHAZADO'), 0), 0)
             from public.cuenta_colportor cu where cu.usuario_id = c.uid and cu.deleted_at is null),
          (select cu.dinero_en_mano = greatest(
                    coalesce((select sum(cb.monto) from public.cobranza cb join public.venta v on v.id = cb.venta_id
                               where v.colportor_id = c.uid and v.deleted_at is null and cb.medio = 'EFECTIVO' and cb.deleted_at is null and cb.anulado_at is null), 0)
                  - coalesce((select sum(d.monto) from public.deposito d left join public.ticket t on t.id = d.ticket_id
                               where d.colportor_id = c.uid and d.deleted_at is null and d.rechazado_en is null and t.estado is distinct from 'RECHAZADO'), 0), 0)
             from public.cuenta_colportor cu where cu.usuario_id = c.uid and cu.deleted_at is null)),
      (17, 'casas suyas con color en el mapa (house_status) / casas suyas',
          (select count(h.ubicacion_id) || ' / ' || count(*) from ubi left join public.house_status h on h.ubicacion_id = ubi.id and h.deleted_at is null
            where ubi.created_by = c.uid),
          (select count(*) filter (where h.ubicacion_id is null) from ubi left join public.house_status h on h.ubicacion_id = ubi.id and h.deleted_at is null
            where ubi.created_by = c.uid and ubi.id::text like 'dede0000-0000-7000-8301-%') = 0),
      (18, 'acompañamientos del coordinador',
          (select count(*) from public.jornada_acompaniante ja join public.jornada j on j.id = ja.jornada_id
            where j.colportor_id = c.uid and ja.deleted_at is null)::text,
          null::boolean)
    ) x(orden, chequeo, valor, ok)
)
select email, orden, chequeo, coalesce(valor, '—') as valor, ok from fila order by email, orden;
