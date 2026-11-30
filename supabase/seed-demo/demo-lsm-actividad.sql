-- ============================================================================
-- Datos de DEMO simulados: la historia de los colportores de Libertador San Martín (Entre Ríos, Argentina)
--
-- Para qué: los evaluadores prueban la app y el panel en la «Campaña Libertador San Martín (demo)» con colportor.demo,
-- colportor1.demo, colportor2.demo y colportor3.demo (y el panel con coordinador.demo). Hasta el 30/11 solo colportor2.demo
-- tenía algo (la siembra del 28/10: una jornada, tres ventas); colportor1 y colportor3 entraban vacíos y en Equipo
-- «Casas registradas» daba 0. Esta tanda le da a cada uno una historia completa y distinta en su zona, desde su alta en
-- la campaña hasta hoy (30/11/2026):
--   · colportor1.demo (Zona Puiggari, beca completa): la más productiva. Kit inicial y una reposición recibidos, un pedido por
--     autorizar, alquiler pagado entero, depósitos al día (uno por validar), un retiro confirmado y una jornada abierta hoy.
--   · colportor2.demo (Zona UAP, media beca): un mes de trabajo con el stock que ya tenía; un pedido rechazado, una reposición
--     despachada que no llegó (muchas entregas pendientes), alquiler pagado en parte (otro pago por validar), jornada abierta hoy.
--   · colportor3.demo (Zona Centro, beca completa): la más floja. Más rechazos y cuotas que no paga, alquiler sin pagar, un
--     retiro rechazado y otro por confirmar, un pedido rechazado y otro por autorizar, jornada abierta hoy.
--   · colportor.demo (Zona Centro de LSM): sus días en LSM después de la historia de Montevideo (que termina el 17/11), con su
--     stock; un pedido despachado y otro por autorizar, un depósito confirmado y un retiro por confirmar, alquiler en parte.
--     No se le abre jornada: ya tiene una abierta desde el 28/10 (cargada desde la app).
-- Cada uno: casas registradas por él (con su fecha), visitas con todos los resultados, ventas con renglones al precio de la
-- ciudad, cobros en efectivo, con tarjeta (con su ticket) y por transferencia, cuotas pagas, vencidas y por cobrar esta semana,
-- entregas hechas, hechas después y pendientes, la agenda de hoy y de los próximos días, ejemplares misioneros, deuda con la
-- casa editora, saldo de alquiler, depósitos confirmados y sin confirmar, acompañamientos del coordinador y el color de cada casa.
--
-- NO es una migración: se corre a mano contra la base local (psql -f) o el proyecto de demo
--   (supabase db query --remote=ohdsavwpasfpapbyutrv --yes -f supabase/seed-demo/demo-lsm-actividad.sql); ver el README.
-- Requiere la demo de LSM del 28/10 (campaña, ciudad, zonas, catálogo y las inscripciones): sin ella no hace nada.
--
-- Reglas:
--   · Solo agrega (INSERT … ON CONFLICT DO NOTHING). Los saldos los mueven las mismas piezas que la app y el panel:
--     mover_deuda_casa_editora() (lo que hace autorizar un pedido), acreditar_en_la_cuenta() (lo que hacen validar un ticket
--     y confirmar un retiro), los disparadores de la entrega y del ajuste de stock (el stock y sus movimientos), el del ejemplar
--     misionero, el del depósito de alquiler (cuenta_alquiler) y el de la cuenta (cuenta_deuda_historial). Los únicos UPDATE
--     son: la fila de stock de lo recibido en un pedido (no hay pieza del servidor para recibir), y en cuenta_colportor
--     «En mano» (= efectivo_en_mano(), la cifra que lee el panel) y «Por cobrar» (+ el saldo de las ventas nuevas).
--   · Ids determinísticos con el prefijo dede0000-0000-7000-83xx (xx = código de tabla de esta tanda) y el colportor en el
--     número: dos corridas dan los mismos ids. Idempotente: la guarda de cada colportor es su primera jornada de esta tanda;
--     si ya está, a ese colportor no se le carga nada.
--   · Determinístico: sin random(); los «azares» salen de un hash. Anclado en el 30/11/2026 (hoy de la historia, 14:00 de
--     Argentina): antes de esa hora no corre (dejaría datos en el futuro).
--   · No toca a otros colportores, la campaña de Uruguay ni lo que ya estaba cargado (ni la siembra del 28/10 de colportor2,
--     ni lo que los evaluadores cargaron desde la app). No crea pedidos AUTORIZADOS: el disparador push.tg_pedido_autorizado
--     le mandaría un aviso al teléfono por cada uno.
--   · Plata en centavos de peso argentino; precios de la ciudad (precio_por_ciudad) o, si no tiene, el general.
--   · Ubicaciones dentro del rectángulo de LSM, sobre calles reales de la ciudad (tramos de ruteo.tramo, OSM). Personas
--     opacas (ADR-018: la nube solo guarda espacio_persona).
-- ============================================================================

do $lsm$
declare
  v_tz        constant text := 'America/Argentina/Buenos_Aires';
  v_hoy       constant date := date '2026-11-30';
  v_ahora     constant timestamptz := timestamptz '2026-11-30 14:00:00-03';
  v_camp      constant uuid := 'dede0000-0000-7000-8003-000000000002';
  v_cc        constant uuid := 'dede0000-0000-7000-8009-000000000002';
  v_ciudad    constant uuid := 'dede0000-0000-7000-8002-000000000001';
  v_coord     uuid;
  c           record;
  d           record;
  h           record;
  r           record;
  v_n_col     int := 0;
  v_dn        int;
  v_seq       int;
  v_abierta   boolean;
  v_inicio    timestamptz;
  v_fin       timestamptz;
  v_nvis      int;
  v_nven      int;
  v_res       text[];
  v_x         double precision;
  v_jor       uuid;
  v_jors      uuid[];
  v_off       int;
  v_ncasas    int;
  v_casa      int;
  v_esp_n     bigint;
  v_esp       uuid;
  v_ep        uuid;
  v_t         timestamptz;
  v_vis       uuid;
  v_vn        bigint;
  v_venta     uuid;
  v_vfecha    timestamptz;
  v_arr       int[];
  v_p         int[];
  v_q         int[];
  v_pr        int[];
  v_ni        int;
  v_total     int;
  v_suma      int;
  v_motivo    text;
  v_j         int;
  v_prevista  timestamptz;
  v_ncuotas   int;
  v_sin_sena  boolean;
  v_cuota     int;
  v_monto     int;
  v_dj        timestamptz;
  v_medio     text;
  v_ticket    uuid;
  v_tk_estado text;
  v_impagas   jsonb;
  v_porcobrar bigint;
  v_deuda0    bigint;
  v_cash      bigint;
  v_dep_prev  bigint;
  v_agenda_f  timestamptz;
begin
  -- --------------------------------------------------------------------------------------------------
  -- 0. Ayudas y guardas
  -- --------------------------------------------------------------------------------------------------
  create or replace function pg_temp.lid(p_tabla int, p_n bigint) returns uuid
    language sql immutable as $f$
      select ('dede0000-0000-7000-83' || lpad(to_hex(p_tabla), 2, '0') || '-' || lpad(to_hex(p_n), 12, '0'))::uuid
    $f$;
  create or replace function pg_temp.lprod(p int) returns uuid
    language sql immutable as $f$ select ('dede0000-0000-7000-8005-' || lpad(to_hex(p), 12, '0'))::uuid $f$;
  create or replace function pg_temp.lr(p_clave text) returns double precision
    language sql immutable as $f$
      select (('x' || substr(md5('lsm-' || p_clave), 1, 7))::bit(28)::int)::double precision / 268435456.0
    $f$;
  -- Precio de venta de un producto en LSM ese día: el de la ciudad si lo tiene, si no el general.
  create or replace function pg_temp.lprecio(p int, p_dia date) returns int
    language sql stable as $f$
      select coalesce(
        (select pc.precio_venta from public.precio_por_ciudad pc
          where pc.producto_id = pg_temp.lprod(p) and pc.campania_ciudad_id = 'dede0000-0000-7000-8009-000000000002'
            and pc.deleted_at is null and p_dia between coalesce(pc.valido_desde, date '1900-01-01') and coalesce(pc.valido_hasta, date '2999-12-31')
          order by pc.valido_desde desc nulls last limit 1),
        (select pg.precio_venta from public.precio_general pg
          where pg.producto_id = pg_temp.lprod(p) and pg.deleted_at is null
            and p_dia between coalesce(pg.valido_desde, date '1900-01-01') and coalesce(pg.valido_hasta, date '2999-12-31')
          order by pg.valido_desde desc nulls last limit 1))
    $f$;

  perform pg_advisory_xact_lock(hashtext('colportores.seed-demo'));

  if now() < v_ahora then
    raise notice 'La historia de LSM está anclada en el 30/11/2026 a las 14:00 de Argentina: antes no se carga (quedarían datos en el futuro). No se cambió nada.';
    return;
  end if;
  if not exists (select 1 from public.campania x where x.id = v_camp and x.deleted_at is null)
     or not exists (select 1 from public.campania_ciudad x where x.id = v_cc and x.ciudad_id = v_ciudad and x.deleted_at is null)
     or (select count(*) from public.producto p where p.id in (select pg_temp.lprod(g) from generate_series(1, 9) g) and p.deleted_at is null) < 9 then
    raise notice 'Falta la demo de Libertador San Martín (campaña, ciudad o catálogo): no se cambió nada.';
    return;
  end if;
  select x.coordinador_id into v_coord from public.campania x where x.id = v_camp;
  if v_coord is null then
    raise notice 'La campaña de LSM no tiene coordinador: no se cambió nada.';
    return;
  end if;

  -- Tablas de trabajo de la sesión (si se repite en la misma transacción, arrancan de cero).
  drop table if exists pg_temp.tl_col, pg_temp.tl_casa, pg_temp.tl_ped, pg_temp.tl_pit, pg_temp.tl_stk, pg_temp.tl_deu,
                       pg_temp.tl_casa_hecha, pg_temp.tl_dep;

  -- Los colportores y su perfil (probabilidades de cada resultado, días salteados, contado, cuotas que pagan, entrega en el acto).
  create temp table tl_col (k int primary key, email text, uid uuid, ins uuid, zona uuid, desde date, hasta date, abierta boolean,
                            pv float8, pe float8, pr float8, nmin int, nmax int, pskip float8, pcontado float8, ppaga float8, pinm float8,
                            arr int[]) on commit drop;
  insert into tl_col (k, email, zona, desde, hasta, abierta, pv, pe, pr, nmin, nmax, pskip, pcontado, ppaga, pinm, arr)
  values
    (2, 'colportor.demo@example.com',  'dede0000-0000-7000-8004-000000000002', date '2026-11-19', date '2026-11-29', false, .26, .20, .15, 4, 6, .12, .45, .75, .60, array[2,2,2,1,1,3,4,5,6,6,8,8]),
    (3, 'colportor2.demo@example.com', 'dede0000-0000-7000-8004-000000000003', date '2026-10-29', v_hoy,             true,  .28, .22, .14, 4, 7, .25, .50, .80, .55, array[2,2,2,1,3,6,6,8,8]),
    (4, 'colportor1.demo@example.com', 'dede0000-0000-7000-8004-000000000004', date '2026-11-12', v_hoy,             true,  .33, .22, .12, 5, 8, .10, .55, .90, .70, array[2,2,2,1,1,3,4,5,6,6,7,8,8]),
    (5, 'colportor3.demo@example.com', 'dede0000-0000-7000-8004-000000000002', date '2026-11-12', v_hoy,             true,  .18, .20, .25, 3, 6, .35, .35, .55, .60, array[2,2,2,1,3,4,6,7,8,8]);
  update tl_col t set uid = u.id, ins = cc.id
    from public.usuario u
    join public.campania_colportor cc on cc.usuario_id = u.id and cc.campania_id = v_camp and cc.deleted_at is null
   where lower(u.email) = t.email and u.deleted_at is null;
  delete from tl_col t where t.uid is null;                                                -- sin cuenta o sin inscripción viva en LSM
  delete from tl_col t where exists (select 1 from public.jornada j where j.id = pg_temp.lid(5, t.k * 1000000 + 1));  -- ya cargado
  -- La historia empieza después del alta en la campaña (los reportes del panel cuentan desde ahí).
  update tl_col t set desde = greatest(t.desde, public.hoy_montevideo(cc.created_at) + 1)
    from public.campania_colportor cc where cc.id = t.ins;
  select count(*) into v_n_col from tl_col;
  if v_n_col = 0 then
    raise notice 'La historia de LSM ya está cargada para todos los colportores que la necesitan (o no hay ninguno inscripto). No se cambió nada.';
    return;
  end if;

  -- Casas (calles reales de LSM, puntos sobre sus tramos de ruteo.tramo). n = número de la casa del colportor.
  create temp table tl_casa (k int, n int, calle text, numero text, tipo text, nesp int, lat float8, lon float8, primary key (k, n)) on commit drop;
  insert into tl_casa (k, n, calle, numero, tipo, nesp, lat, lon) values
    -- colportor.demo, Zona Centro
    (2, 1, 'Colombia', '180', 'CASA', 1, -32.076815, -60.460826),
    (2, 2, 'Joaquín Víctor González', '330', 'CASA', 1, -32.077162, -60.465494),
    (2, 3, 'Joaquín Víctor González', '410', 'NEGOCIO', 1, -32.076449, -60.466715),
    (2, 4, 'Rivadavia', '640', 'CASA', 1, -32.077582, -60.466141),
    (2, 5, 'Rivadavia', '455', 'EDIFICIO', 3, -32.077127, -60.464443),
    (2, 6, 'Rivadavia', '270', 'CASA', 1, -32.075864, -60.461312),
    (2, 7, 'Sarmiento', '365', 'CASA', 1, -32.075658, -60.465685),
    (2, 8, 'Uruguay', '515', 'CASA', 1, -32.076794, -60.461933),
    -- colportor2.demo, Zona UAP
    (3, 1, 'Castelli', '120', 'CASA', 1, -32.073246, -60.470985),
    (3, 2, 'Francisco Laprida', '85', 'CASA', 1, -32.073941, -60.469825),
    (3, 3, 'Luis Ernst', '560', 'CASA', 1, -32.072360, -60.472163),
    (3, 4, 'Marshall', '310', 'CASA', 1, -32.073764, -60.467791),
    (3, 5, 'Marshall', '95', 'EDIFICIO', 3, -32.072181, -60.466382),
    (3, 6, 'Sargento Cabral', '140', 'CASA', 1, -32.073600, -60.470395),
    (3, 7, 'Sarmiento', '1080', 'CASA', 1, -32.073813, -60.468769),
    (3, 8, 'Sarmiento', '1275', 'CASA', 1, -32.073260, -60.469686),
    (3, 9, 'Sarmiento', '1320', 'NEGOCIO', 1, -32.072916, -60.470261),
    (3, 10, 'Sarmiento', '1390', 'CASA', 1, -32.072571, -60.470837),
    (3, 11, 'Westphal', '75', 'CASA', 1, -32.072796, -60.471451),
    -- colportor1.demo, Zona Puiggari
    (4, 1, '1 de Mayo', '230', 'CASA', 1, -32.054277, -60.449546),
    (4, 2, '12 de Octubre', '145', 'CASA', 1, -32.054875, -60.450447),
    (4, 3, '3 de Febrero', '410', 'CASA', 1, -32.053281, -60.451195),
    (4, 4, 'Acceso Malvinas Argentinas', '1250', 'NEGOCIO', 1, -32.054053, -60.444716),
    (4, 5, 'Cornelio Saavedra', '75', 'CASA', 1, -32.056309, -60.450516),
    (4, 6, 'Feliciano', '690', 'CASA', 1, -32.057537, -60.448467),
    (4, 7, 'Francisco Ramírez', '180', 'CASA', 1, -32.052851, -60.445341),
    (4, 8, 'Independencia', '940', 'EDIFICIO', 2, -32.056711, -60.446371),
    (4, 9, 'Independencia', '860', 'CASA', 1, -32.055250, -60.447066),
    (4, 10, 'Los Alisos', '45', 'CASA', 1, -32.058223, -60.446520),
    (4, 11, 'Los Sauces', '30', 'CASA', 1, -32.056891, -60.445872),
    (4, 12, 'San Martín', '330', 'CASA', 1, -32.055344, -60.447906),
    (4, 13, 'Teresa de Calcuta', '320', 'CASA', 1, -32.055626, -60.450526),
    (4, 14, 'Victoria', '115', 'CASA', 1, -32.053344, -60.448244),
    (4, 15, 'Nuestra Señora de Fátima', '210', 'CASA', 1, -32.054132, -60.450394),
    (4, 16, 'Rosa Vidal', '40', 'CASA', 1, -32.051856, -60.444123),
    -- colportor3.demo, Zona Centro
    (5, 1, '25 de Mayo', '140', 'CASA', 1, -32.076171, -60.464233),
    (5, 2, '25 de Mayo', '255', 'CASA', 1, -32.075545, -60.463317),
    (5, 3, '9 de Julio', '312', 'CASA', 1, -32.075595, -60.462178),
    (5, 4, 'Alberto Williams', '88', 'CASA', 1, -32.077145, -60.467007),
    (5, 5, 'Bolivia', '470', 'CASA', 1, -32.078105, -60.461152),
    (5, 6, 'Bolivia', '395', 'NEGOCIO', 1, -32.077505, -60.462084),
    (5, 7, 'Brasil', '215', 'CASA', 1, -32.077526, -60.460977),
    (5, 8, 'Buenos Aires', '610', 'CASA', 1, -32.077551, -60.466813),
    (5, 9, 'Buenos Aires', '545', 'EDIFICIO', 3, -32.077196, -60.466172),
    (5, 10, 'Buenos Aires', '470', 'CASA', 1, -32.076678, -60.465155);

  -- Pedidos a la casa editora (sin AUTORIZADO: ver la cabecera) y sus renglones.
  create temp table tl_ped (k int, n int, fecha timestamptz, estado text, origen text, decidido timestamptz, recibido timestamptz, motivo text,
                            primary key (k, n)) on commit drop;
  insert into tl_ped values
    (2, 1, timestamptz '2026-11-24 10:00-03', 'DESPACHADO', 'COLPORTOR', timestamptz '2026-11-25 09:00-03', null, null),
    (2, 2, timestamptz '2026-11-29 19:00-03', 'PENDIENTE_AUTORIZACION', 'COLPORTOR', null, null, null),
    (3, 1, timestamptz '2026-11-10 11:00-03', 'RECHAZADO', 'COLPORTOR', timestamptz '2026-11-11 09:30-03', null, 'Primero regularizá el depósito pendiente de la semana anterior'),
    (3, 2, timestamptz '2026-11-20 10:00-03', 'DESPACHADO', 'COLPORTOR', timestamptz '2026-11-21 09:00-03', null, null),
    (3, 3, timestamptz '2026-11-28 18:30-03', 'PENDIENTE_AUTORIZACION', 'COLPORTOR', null, null, null),
    (4, 1, timestamptz '2026-11-11 13:00-03', 'RECIBIDO', 'COORDINADOR', timestamptz '2026-11-11 13:00-03', timestamptz '2026-11-11 17:00-03', null),
    (4, 2, timestamptz '2026-11-22 10:00-03', 'RECIBIDO', 'COLPORTOR', timestamptz '2026-11-22 15:00-03', timestamptz '2026-11-23 16:00-03', null),
    (4, 3, timestamptz '2026-11-29 20:00-03', 'PENDIENTE_AUTORIZACION', 'COLPORTOR', null, null, null),
    (5, 1, timestamptz '2026-11-11 13:30-03', 'RECIBIDO', 'COORDINADOR', timestamptz '2026-11-11 13:30-03', timestamptz '2026-11-11 17:30-03', null),
    (5, 2, timestamptz '2026-11-25 11:00-03', 'RECHAZADO', 'COLPORTOR', timestamptz '2026-11-26 09:00-03', null, 'Primero regularizá el depósito pendiente de la semana anterior'),
    (5, 3, timestamptz '2026-11-30 09:00-03', 'PENDIENTE_AUTORIZACION', 'COLPORTOR', null, null, null);
  create temp table tl_pit (k int, n int, prod int, cant int, primary key (k, n, prod)) on commit drop;
  insert into tl_pit values
    (2, 1, 1, 6), (2, 1, 2, 10), (2, 1, 3, 4),
    (2, 2, 4, 4), (2, 2, 5, 6),
    (3, 1, 1, 10), (3, 1, 3, 6),
    (3, 2, 1, 8), (3, 2, 3, 6), (3, 2, 4, 5), (3, 2, 5, 5),
    (3, 3, 2, 15), (3, 3, 7, 20),
    (4, 1, 1, 15), (4, 1, 2, 25), (4, 1, 3, 12), (4, 1, 4, 10), (4, 1, 5, 10), (4, 1, 6, 30), (4, 1, 7, 30), (4, 1, 8, 50),
    (4, 2, 1, 8), (4, 2, 2, 10), (4, 2, 3, 6),
    (4, 3, 4, 6), (4, 3, 5, 6), (4, 3, 6, 20),
    (5, 1, 1, 8), (5, 1, 2, 15), (5, 1, 3, 6), (5, 1, 4, 6), (5, 1, 5, 6), (5, 1, 6, 20), (5, 1, 7, 20), (5, 1, 8, 30),
    (5, 2, 1, 6), (5, 2, 3, 4),
    (5, 3, 2, 10), (5, 3, 6, 10);
  delete from tl_ped p where not exists (select 1 from tl_col t where t.k = p.k);
  delete from tl_pit i where not exists (select 1 from tl_col t where t.k = i.k);

  -- Lo que hay en el stock de cada uno, para no entregar lo que no tiene (lo que no alcanza queda pendiente).
  create temp table tl_stk (k int, prod int, disp int, primary key (k, prod)) on commit drop;
  insert into tl_stk (k, prod, disp)
  select t.k, g.p, coalesce((select s.cantidad_disponible from public.stock s
                              where s.usuario_id = t.uid and s.producto_id = pg_temp.lprod(g.p) and s.deleted_at is null), 0)
    from tl_col t cross join generate_series(1, 9) g(p);

  -- Movimientos de la deuda con la casa editora (para el historial «cuánto debía»).
  create temp table tl_deu (k int, cuando timestamptz, delta bigint) on commit drop;
  create temp table tl_casa_hecha (k int, n int, primary key (k, n)) on commit drop;
  create temp table tl_dep (k int, n int, fecha timestamptz, destino text, concepto text, estado text, monto bigint, motivo text) on commit drop;

  -- --------------------------------------------------------------------------------------------------
  -- 1. Pedidos y stock de lo recibido
  -- --------------------------------------------------------------------------------------------------
  insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, fecha_pedido, estado, monto_total, origen, excede_limite,
                                          monto_autorizado, decidido_por, decidido_en, motivo_rechazo)
  select pg_temp.lid(14, p.k * 100 + p.n), t.uid, case when p.decidido is not null then v_coord end, p.fecha, p.estado, m.monto, p.origen, false,
         case when p.estado in ('DESPACHADO', 'RECIBIDO') then m.monto end,
         case when p.decidido is not null then v_coord end, p.decidido, p.motivo
    from tl_ped p join tl_col t on t.k = p.k
    cross join lateral (select sum(i.cant::bigint * pr.precio_base_compra) as monto
                          from tl_pit i join public.producto pr on pr.id = pg_temp.lprod(i.prod)
                         where i.k = p.k and i.n = p.n) m
  on conflict do nothing;
  insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario, cantidad_recibida, colportor_id, cantidad_autorizada)
  select pg_temp.lid(15, (i.k * 100 + i.n) * 100 + i.prod), pg_temp.lid(14, i.k * 100 + i.n), pg_temp.lprod(i.prod), i.cant, pr.precio_base_compra,
         case when p.estado = 'RECIBIDO' then i.cant end, t.uid,
         case when p.estado in ('DESPACHADO', 'RECIBIDO') then i.cant end
    from tl_pit i join tl_ped p on p.k = i.k and p.n = i.n join tl_col t on t.k = i.k
    join public.producto pr on pr.id = pg_temp.lprod(i.prod)
  on conflict do nothing;

  -- La deuda: lo autorizado (despachado o recibido) la sube, como autorizar_pedido().
  for r in
    select t.k, t.uid, p.decidido, pe.monto_autorizado
      from tl_ped p join tl_col t on t.k = p.k
      join public.pedido_casa_editora pe on pe.id = pg_temp.lid(14, p.k * 100 + p.n)
     where p.estado in ('DESPACHADO', 'RECIBIDO')
     order by t.k, p.decidido
  loop
    perform public.mover_deuda_casa_editora(r.uid, r.monto_autorizado);
    insert into tl_deu values (r.k, r.decidido, r.monto_autorizado);
  end loop;

  -- Lo recibido entra al stock (fila de stock y movimiento de entrada, como la tanda base: no hay pieza del servidor para recibir).
  insert into public.stock as s (id, usuario_id, producto_id, cantidad_disponible, cantidad_reservada)
  select pg_temp.lid(16, i.k * 100 + i.prod), t.uid, pg_temp.lprod(i.prod), sum(i.cant), 0
    from tl_pit i join tl_ped p on p.k = i.k and p.n = i.n join tl_col t on t.k = i.k
   where p.estado = 'RECIBIDO'
   group by i.k, t.uid, i.prod
  on conflict (usuario_id, producto_id) do update
    set cantidad_disponible = case when s.deleted_at is null then s.cantidad_disponible else 0 end + excluded.cantidad_disponible,
        deleted_at = null;
  insert into public.movimiento_stock (id, usuario_id, producto_id, tipo, cantidad, fecha, pedido_id)
  select pg_temp.lid(17, (i.k * 100 + i.n) * 100 + i.prod), t.uid, pg_temp.lprod(i.prod), 'ENTRADA_PEDIDO', i.cant, p.recibido,
         pg_temp.lid(14, i.k * 100 + i.n)
    from tl_pit i join tl_ped p on p.k = i.k and p.n = i.n join tl_col t on t.k = i.k
   where p.estado = 'RECIBIDO'
  on conflict do nothing;
  update tl_stk s set disp = s.disp + x.cant
    from (select i.k, i.prod, sum(i.cant)::int cant from tl_pit i join tl_ped p on p.k = i.k and p.n = i.n
           where p.estado = 'RECIBIDO' group by i.k, i.prod) x
   where s.k = x.k and s.prod = x.prod;

  -- Ejemplares misioneros para regalar (ajuste de stock inicial, el mismo movimiento de la app: el disparador suma al stock).
  insert into public.movimiento_stock (id, usuario_id, producto_id, tipo, cantidad, fecha, motivo)
  select pg_temp.lid(17, t.k * 1000000 + 909), t.uid, pg_temp.lprod(9), 'AJUSTE_ENTRADA', case when t.k = 4 then 30 else 20 end,
         ((t.desde - 1)::timestamp + time '17:30') at time zone v_tz, 'STOCK_INICIAL'
    from tl_col t where t.k in (4, 5)
  on conflict do nothing;
  update tl_stk s set disp = s.disp + case when s.k = 4 then 30 else 20 end where s.k in (4, 5) and s.prod = 9;

  -- --------------------------------------------------------------------------------------------------
  -- 2. Jornadas, casas, visitas, ventas, cobros, entregas y agenda (día por día, de domingo a viernes: el sábado no se sale)
  -- --------------------------------------------------------------------------------------------------
  for c in select * from tl_col order by k loop
    v_dn := 0; v_seq := 0; v_jors := '{}'; v_porcobrar := 0;
    select count(*) into v_ncasas from tl_casa where k = c.k;
    select coalesce(cu.deuda_total, 0) into v_deuda0 from public.cuenta_colportor cu where cu.usuario_id = c.uid and cu.deleted_at is null;
    v_deuda0 := coalesce(v_deuda0, 0) - coalesce((select sum(delta) from tl_deu where k = c.k), 0);

    for d in
      select g::date as dia from generate_series(c.desde::timestamp, c.hasta::timestamp, interval '1 day') g
       where extract(dow from g) <> 6 order by 1
    loop
      if d.dia not in (c.desde, c.hasta) and pg_temp.lr('skip' || c.k || d.dia) < c.pskip then
        continue;
      end if;
      v_dn := v_dn + 1;
      v_abierta := c.abierta and d.dia = c.hasta;
      v_inicio := (d.dia + time '08:30' + make_interval(mins => floor(pg_temp.lr('ini' || c.k || d.dia) * 50)::int)) at time zone v_tz;
      v_nvis := c.nmin + floor(pg_temp.lr('nv' || c.k || d.dia) * (c.nmax - c.nmin + 1))::int;
      if v_abierta then v_nvis := least(v_nvis, 5); end if;
      v_res := '{}'; v_nven := 0;
      for i in 1 .. v_nvis loop
        v_x := pg_temp.lr('res' || c.k || d.dia || i);
        v_res := v_res || case when v_x < c.pv then 'VENTA' when v_x < c.pv + c.pe then 'ENTREVISTA'
                               when v_x < c.pv + c.pe + c.pr then 'RECHAZO' else 'NO_CONTESTO' end;
        if v_res[i] = 'VENTA' then v_nven := v_nven + 1; end if;
      end loop;
      v_fin := case when v_abierta then null else v_inicio + make_interval(mins => v_nvis * 35 + 25) end;
      v_jor := pg_temp.lid(5, c.k * 1000000 + v_dn);
      insert into public.jornada (id, colportor_id, inicio, fin, total_visitas, total_ventas, created_by)
      values (v_jor, c.uid, v_inicio, v_fin, v_nvis, v_nven, c.uid)
      on conflict do nothing;
      if v_fin is not null then v_jors := v_jors || v_jor; end if;

      v_off := floor(pg_temp.lr('off' || c.k || d.dia) * v_ncasas)::int;
      for i in 1 .. v_nvis loop
        v_casa := 1 + (v_off + i - 1) % v_ncasas;
        select * into h from tl_casa where k = c.k and n = v_casa;
        v_t := v_inicio + make_interval(mins => (i - 1) * 35 + floor(pg_temp.lr('tv' || c.k || d.dia || i) * 10)::int);
        v_vn := c.k * 1000000 + v_dn * 100 + i;

        -- La casa la registra el colportor la primera vez que pasa (con sus departamentos si es un edificio).
        if not exists (select 1 from tl_casa_hecha where k = c.k and n = v_casa) then
          insert into public.ubicacion (id, tipo, calle, numero, lat, lon, ciudad_id, created_by, created_at)
          values (pg_temp.lid(1, c.k * 1000 + v_casa), h.tipo, h.calle, h.numero, h.lat, h.lon, v_ciudad, c.uid, v_t - interval '2 minutes')
          on conflict do nothing;
          insert into public.espacio (id, ubicacion_id, numero_depto, piso, created_by, created_at)
          select pg_temp.lid(2, (c.k * 1000 + v_casa) * 10 + e), pg_temp.lid(1, c.k * 1000 + v_casa),
                 case when h.tipo = 'EDIFICIO' then (e * 100 + 1)::text end, case when h.tipo = 'EDIFICIO' then e::text end,
                 c.uid, v_t - interval '2 minutes'
            from generate_series(1, h.nesp) e
          on conflict do nothing;
          insert into tl_casa_hecha values (c.k, v_casa);
        end if;
        v_esp_n := (c.k * 1000 + v_casa) * 10 + 1 + floor(pg_temp.lr('es' || v_vn) * h.nesp)::int;
        v_esp := pg_temp.lid(2, v_esp_n);
        v_ep := null;
        if v_res[i] <> 'NO_CONTESTO' then
          v_ep := pg_temp.lid(3, v_esp_n);
          insert into public.espacio_persona (id, espacio_id, persona_id, created_by)
          values (v_ep, v_esp, pg_temp.lid(4, v_esp_n), c.uid)
          on conflict do nothing;
        end if;

        v_vis := pg_temp.lid(6, v_vn);
        insert into public.visita (id, espacio_persona_id, fecha, tipo_resultado, colportor_id, jornada_id, espacio_id,
                                   entrevista_entrada, entrevista_salida, created_by)
        values (v_vis, v_ep, v_t, v_res[i], c.uid, v_jor, v_esp,
                case when v_res[i] = 'ENTREVISTA' then v_t end,
                case when v_res[i] = 'ENTREVISTA' then v_t + make_interval(mins => 15 + floor(pg_temp.lr('ent' || v_vn) * 25)::int) end,
                c.uid)
        on conflict do nothing;

        -- Entrevista: la próxima cita (las de los últimos días caen hoy o en los próximos días).
        if v_res[i] = 'ENTREVISTA' and (d.dia >= v_hoy - 5 or pg_temp.lr('ae' || v_vn) < 0.55) then
          v_agenda_f := case when d.dia >= v_hoy - 5
                             then ((v_hoy + floor(pg_temp.lr('af' || v_vn) * 3)::int) + time '17:30') at time zone v_tz
                             else ((d.dia + 2 + floor(pg_temp.lr('af' || v_vn) * 6)::int) + time '17:30') at time zone v_tz end;
          insert into public.agenda (id, espacio_persona_id, tipo, fecha_programada, estado, colportor_id, espacio_id, created_at, created_by)
          values (pg_temp.lid(13, v_vn * 10), v_ep, 'ENTREVISTA', v_agenda_f,
                  case when v_agenda_f > v_ahora then 'PROGRAMADA' when pg_temp.lr('ac' || v_vn) < 0.6 then 'CUMPLIDA' else 'NO_CUMPLIDA' end,
                  c.uid, v_esp, v_t + interval '20 minutes', c.uid)
          on conflict do nothing;
        end if;

        -- Ejemplar misionero regalado en una entrevista o en un rechazo amable.
        if v_res[i] in ('ENTREVISTA', 'RECHAZO') and pg_temp.lr('mi' || v_vn) < 0.30
           and (select s.disp from tl_stk s where s.k = c.k and s.prod = 9) >= 1 then
          insert into public.visita_misionero (id, visita_id, producto_id, cantidad, colportor_id, created_by)
          values (pg_temp.lid(21, v_vn), v_vis, pg_temp.lprod(9), 1, c.uid, c.uid)
          on conflict do nothing;
          update tl_stk set disp = disp - 1 where k = c.k and prod = 9;
        end if;

        continue when v_res[i] <> 'VENTA';

        -- ---- La venta ----
        v_seq := v_seq + 1;
        v_venta := pg_temp.lid(7, v_vn);
        v_vfecha := v_t + interval '12 minutes';
        v_arr := c.arr;
        v_ni := 1 + (pg_temp.lr('ni' || v_vn) > 0.55)::int;
        v_p := array[v_arr[1 + floor(pg_temp.lr('p1' || v_vn) * array_length(v_arr, 1))::int]];
        if v_ni = 2 then
          v_p := v_p || v_arr[1 + floor(pg_temp.lr('p2' || v_vn) * array_length(v_arr, 1))::int];
          if v_p[2] = v_p[1] then v_p := v_p[1:1]; end if;
        end if;
        v_q := '{}'; v_pr := '{}'; v_suma := 0;
        for j in 1 .. array_length(v_p, 1) loop
          v_q := v_q || case when v_p[j] in (6, 7, 8) then 1 + floor(pg_temp.lr('q' || v_vn || j) * 3)::int else 1 end;
          v_pr := v_pr || pg_temp.lprecio(v_p[j], v_vfecha::date);
          v_suma := v_suma + v_q[j] * v_pr[j];
        end loop;
        v_total := v_suma; v_motivo := null;
        if c.k = 4 and v_seq = 5 then
          v_total := (floor(v_suma * 0.90 / 10000) * 10000)::int;
          v_motivo := 'Descuento acordado con el cliente';
        end if;
        insert into public.venta (id, espacio_persona_id, numero_talonario, monto_total, fecha, colportor_id, visita_id, motivo_monto_manual, created_by)
        values (v_venta, v_ep, 'LS' || c.k || '-' || lpad(v_seq::text, 4, '0'), v_total, v_vfecha, c.uid, v_vis, v_motivo, c.uid)
        on conflict do nothing;
        for j in 1 .. array_length(v_p, 1) loop
          insert into public.venta_item (id, venta_id, producto_id, cantidad, precio_unitario, subtotal, created_by)
          values (pg_temp.lid(8, v_vn * 10 + j), v_venta, pg_temp.lprod(v_p[j]), v_q[j], v_pr[j], v_q[j] * v_pr[j], c.uid)
          on conflict do nothing;
        end loop;

        -- Entregas: en el acto si hay stock; si no, queda para otro día (y se hace si ya pasó y hay stock, o queda pendiente con su cita).
        for j in 1 .. array_length(v_p, 1) loop
          if (select s.disp from tl_stk s where s.k = c.k and s.prod = v_p[j]) >= v_q[j] and pg_temp.lr('ei' || v_vn || j) < c.pinm then
            insert into public.entrega (id, venta_id, producto_id, cantidad, fecha_entrega, pendiente, created_by)
            values (pg_temp.lid(10, v_vn * 10 + j), v_venta, pg_temp.lprod(v_p[j]), v_q[j], v_vfecha + interval '10 minutes', false, c.uid)
            on conflict do nothing;
            update tl_stk set disp = disp - v_q[j] where k = c.k and prod = v_p[j];
          else
            v_prevista := ((v_vfecha::date + 3 + floor(pg_temp.lr('pv' || v_vn || j) * 5)::int) + time '17:00') at time zone v_tz;
            if v_prevista < v_ahora and pg_temp.lr('el' || v_vn || j) < 0.75
               and (select s.disp from tl_stk s where s.k = c.k and s.prod = v_p[j]) >= v_q[j] then
              insert into public.entrega (id, venta_id, producto_id, cantidad, fecha_entrega, pendiente, fecha_prevista, created_by)
              values (pg_temp.lid(10, v_vn * 10 + j), v_venta, pg_temp.lprod(v_p[j]), v_q[j], v_prevista, false, v_prevista, c.uid)
              on conflict do nothing;
              update tl_stk set disp = disp - v_q[j] where k = c.k and prod = v_p[j];
            else
              insert into public.entrega (id, venta_id, producto_id, cantidad, pendiente, fecha_prevista, created_by)
              values (pg_temp.lid(10, v_vn * 10 + j), v_venta, pg_temp.lprod(v_p[j]), v_q[j], true, v_prevista, c.uid)
              on conflict do nothing;
              insert into public.agenda (id, espacio_persona_id, tipo, fecha_programada, estado, colportor_id, espacio_id, venta_id, entrega_id, created_at, created_by)
              values (pg_temp.lid(11, v_vn * 10 + j), v_ep, 'ENTREGA', v_prevista, 'PROGRAMADA', c.uid, v_esp, v_venta,
                      pg_temp.lid(10, v_vn * 10 + j), v_vfecha + interval '5 minutes', c.uid)
              on conflict do nothing;
            end if;
          end if;
        end loop;

        -- Cobro: al contado (efectivo, tarjeta o transferencia) o en cuotas semanales (con o sin seña).
        v_impagas := '[]';
        if pg_temp.lr('pl' || v_vn) < c.pcontado then
          v_ncuotas := 1; v_sin_sena := false;
        else
          v_ncuotas := 2 + (pg_temp.lr('nc' || v_vn) > 0.6)::int;
          v_sin_sena := pg_temp.lr('ss' || v_vn) < 0.15;
        end if;
        v_cuota := (floor(v_total / v_ncuotas / 100) * 100)::int;
        for j in 1 .. v_ncuotas loop
          v_monto := case when j < v_ncuotas then v_cuota else v_total - v_cuota * (v_ncuotas - 1) end;
          continue when v_monto <= 0;
          v_dj := case when j = 1 and not v_sin_sena then v_vfecha + interval '5 minutes'
                       else ((v_vfecha::date + 7 * (j - case when v_sin_sena then 0 else 1 end)) + time '18:00') at time zone v_tz end;
          if v_dj <= v_ahora and ((j = 1 and not v_sin_sena) or pg_temp.lr('pg' || v_vn || j) < c.ppaga) then
            v_x := pg_temp.lr('md' || v_vn || j);
            v_medio := case when j = 1 and v_ncuotas = 1 then (case when v_x < 0.50 then 'EFECTIVO' when v_x < 0.80 then 'TARJETA' else 'TRANSFERENCIA' end)
                            when j = 1 then (case when v_x < 0.65 then 'EFECTIVO' when v_x < 0.85 then 'TARJETA' else 'TRANSFERENCIA' end)
                            else (case when v_x < 0.75 then 'EFECTIVO' else 'TRANSFERENCIA' end) end;
            v_ticket := null;
            if v_medio = 'TARJETA' then
              v_ticket := pg_temp.lid(12, v_vn * 10 + j);
              v_tk_estado := case when v_dj < timestamptz '2026-11-26 00:00-03' then 'VALIDADO' else 'PENDIENTE' end;
              insert into public.ticket (id, usuario_id, tipo, subido_en, revisado_por, revisado_en, monto, fecha, numero_autorizacion,
                                         tarjeta_tipo, tarjeta_marca, estado, campania_validadora_id, created_by)
              values (v_ticket, c.uid, 'COBRO_TARJETA', v_dj + interval '20 minutes',
                      case when v_tk_estado = 'VALIDADO' then v_coord end,
                      case when v_tk_estado = 'VALIDADO' then v_dj + interval '26 hours' end,
                      v_monto, v_dj, lpad((100000 + floor(pg_temp.lr('au' || v_vn || j) * 899999))::bigint::text, 6, '0'),
                      case when pg_temp.lr('tt' || v_vn || j) < 0.7 then 'CREDITO' else 'DEBITO' end,
                      (array['Visa', 'Mastercard', 'Naranja X', 'Cabal'])[1 + floor(pg_temp.lr('tm' || v_vn || j) * 4)::int],
                      v_tk_estado, case when v_tk_estado = 'VALIDADO' then v_camp end, c.uid)
              on conflict do nothing;
              if v_tk_estado = 'VALIDADO' then
                -- Lo que hace validar_ticket(): la tarjeta validada paga la deuda con la casa editora.
                perform public.acreditar_en_la_cuenta(c.uid, v_monto, true);
                insert into tl_deu values (c.k, v_dj + interval '26 hours', -v_monto);
              end if;
            end if;
            insert into public.cobranza (id, venta_id, monto, medio, fecha, tarjeta_tipo, tarjeta_marca, numero_aprobacion,
                                         referencia_transferencia, banco_origen, ticket_id, created_by)
            select pg_temp.lid(9, v_vn * 10 + j), v_venta, v_monto, v_medio, v_dj, tk.tarjeta_tipo, tk.tarjeta_marca, tk.numero_autorizacion,
                   case when v_medio = 'TRANSFERENCIA' then 'TR-' || lpad((100000 + floor(pg_temp.lr('tn' || v_vn || j) * 899999))::bigint::text, 6, '0') end,
                   case when v_medio = 'TRANSFERENCIA' then (array['Banco Nación', 'Banco de Entre Ríos', 'Banco Macro', 'Mercado Pago'])[1 + floor(pg_temp.lr('tb' || v_vn || j) * 4)::int] end,
                   v_ticket, c.uid
              from (select 1) x left join public.ticket tk on tk.id = v_ticket
            on conflict do nothing;
            if j > 1 or v_sin_sena then
              insert into public.agenda (id, espacio_persona_id, tipo, fecha_programada, estado, colportor_id, espacio_id, venta_id, monto_previsto, created_at, created_by)
              values (pg_temp.lid(13, v_vn * 10 + j), v_ep, 'COBRANZA', v_dj, 'CUMPLIDA', c.uid, v_esp, v_venta, v_monto, v_vfecha + interval '5 minutes', c.uid)
              on conflict do nothing;
            end if;
          else
            v_impagas := v_impagas || jsonb_build_object('j', j, 'monto', v_monto, 'fecha', v_dj);
          end if;
        end loop;
        -- Las cuotas que faltan: vencidas (la última semana sigue programada; antes, no cumplida) y las que vienen.
        for r in select (e ->> 'j')::int j, (e ->> 'monto')::int monto, (e ->> 'fecha')::timestamptz fecha from jsonb_array_elements(v_impagas) e loop
          insert into public.agenda (id, espacio_persona_id, tipo, fecha_programada, estado, colportor_id, espacio_id, venta_id, monto_previsto, created_at, created_by)
          values (pg_temp.lid(13, v_vn * 10 + r.j), v_ep, 'COBRANZA', r.fecha,
                  case when r.fecha >= v_ahora - interval '7 days' then 'PROGRAMADA' else 'NO_CUMPLIDA' end,
                  c.uid, v_esp, v_venta, r.monto, v_vfecha + interval '5 minutes', c.uid)
          on conflict do nothing;
          v_porcobrar := v_porcobrar + r.monto;
        end loop;
      end loop;  -- visitas
    end loop;  -- días

    -- Libros dañados (un ajuste de salida, como en la app): solo colportor1, si le queda.
    if c.k = 4 and (select s.disp from tl_stk s where s.k = 4 and s.prod = 5) >= 1 then
      insert into public.movimiento_stock (id, usuario_id, producto_id, tipo, cantidad, fecha, motivo)
      values (pg_temp.lid(17, 4 * 1000000 + 905), c.uid, pg_temp.lprod(5), 'AJUSTE_SALIDA', 1, timestamptz '2026-11-25 19:00-03', 'LIBROS_DANIADOS')
      on conflict do nothing;
      update tl_stk set disp = disp - 1 where k = 4 and prod = 5;
    end if;

    -- Acompañamientos del coordinador: la segunda y la sexta jornada cerrada de cada uno.
    if c.k in (2, 3, 4, 5) then
      insert into public.jornada_acompaniante (id, jornada_id, colportor_id, acompaniante_id, cargado_por, created_at)
      select pg_temp.lid(20, c.k * 100 + m), v_jors[m], c.uid, v_coord, v_coord, j.fin + interval '2 hours'
        from unnest(array[2, 6]) m join public.jornada j on j.id = v_jors[m]
       where m <= coalesce(array_length(v_jors, 1), 0)
      on conflict do nothing;
    end if;

    -- ------------------------------------------------------------------------------------------------
    -- 3. Depósitos y alquiler: lo cobrado en efectivo va al banco, a la oficina o se lo lleva el coordinador
    -- ------------------------------------------------------------------------------------------------
    insert into tl_dep (k, n, fecha, destino, concepto, estado, motivo)
    select c.k, x.n, x.fecha, x.destino, x.concepto, x.estado, x.motivo
      from (values
        (2, 1, timestamptz '2026-11-20 11:00-03', 'BANCO', 'ALQUILER', 'VALIDADO', null::text),
        (2, 2, timestamptz '2026-11-24 10:30-03', 'BANCO', 'CASA_EDITORA', 'VALIDADO', null),
        (2, 3, timestamptz '2026-11-28 18:00-03', 'RETIRO_COORDINADOR', 'CASA_EDITORA', 'PENDIENTE', null),
        (3, 1, timestamptz '2026-11-03 10:00-03', 'OFICINA', 'ALQUILER', 'VALIDADO', null),
        (3, 2, timestamptz '2026-11-09 10:30-03', 'BANCO', 'CASA_EDITORA', 'VALIDADO', null),
        (3, 3, timestamptz '2026-11-23 11:00-03', 'OFICINA', 'CASA_EDITORA', 'VALIDADO', null),
        (3, 4, timestamptz '2026-11-27 12:00-03', 'BANCO', 'ALQUILER', 'PENDIENTE', null),
        (3, 5, timestamptz '2026-11-30 11:00-03', 'OFICINA', 'CASA_EDITORA', 'PENDIENTE', null),
        (4, 1, timestamptz '2026-11-16 10:00-03', 'BANCO', 'ALQUILER', 'VALIDADO', null),
        (4, 2, timestamptz '2026-11-19 19:00-03', 'RETIRO_COORDINADOR', 'CASA_EDITORA', 'VALIDADO', null),
        (4, 3, timestamptz '2026-11-23 10:30-03', 'BANCO', 'CASA_EDITORA', 'VALIDADO', null),
        (4, 4, timestamptz '2026-11-30 10:00-03', 'BANCO', 'CASA_EDITORA', 'PENDIENTE', null),
        (5, 1, timestamptz '2026-11-23 11:30-03', 'BANCO', 'CASA_EDITORA', 'VALIDADO', null),
        (5, 2, timestamptz '2026-11-26 19:00-03', 'RETIRO_COORDINADOR', 'CASA_EDITORA', 'RECHAZADO', 'El efectivo no coincide con lo declarado: contalo de nuevo.'),
        (5, 3, timestamptz '2026-11-30 12:00-03', 'RETIRO_COORDINADOR', 'CASA_EDITORA', 'PENDIENTE', null)
      ) x(k, n, fecha, destino, concepto, estado, motivo)
     where x.k = c.k;
    -- Montos: el alquiler, lo de la campaña (entero, en parte o nada); lo de la casa editora, una parte del efectivo que tenía
    -- en mano ese día (lo cobrado de esta tanda menos lo ya depositado).
    v_dep_prev := 0;
    for r in select * from tl_dep where k = c.k order by fecha loop
      if r.concepto = 'ALQUILER' then
        v_x := case when c.k = 4 then 1.0 when c.k = 2 then 0.6667 when r.n = 1 then 0.5334 else 0.4666 end;
        update tl_dep set monto = (round((select x.alquiler_monto from public.campania x where x.id = v_camp) * v_x / 100000) * 100000)::bigint
         where k = r.k and n = r.n;
      else
        select coalesce(sum(cb.monto), 0) into v_cash
          from public.cobranza cb join public.venta v on v.id = cb.venta_id
         where v.colportor_id = c.uid and cb.medio = 'EFECTIVO' and cb.deleted_at is null and cb.anulado_at is null
           and cb.id::text like 'dede0000-0000-7000-8309-%' and cb.fecha <= r.fecha;
        update tl_dep set monto = (floor(greatest(v_cash - v_dep_prev, 0) * case when r.estado = 'RECHAZADO' then 0.4 else 0.6 end / 100000) * 100000)::bigint
         where k = r.k and n = r.n;
      end if;
      select monto into v_cash from tl_dep where k = r.k and n = r.n;
      if r.estado <> 'RECHAZADO' then v_dep_prev := v_dep_prev + coalesce(v_cash, 0); end if;
    end loop;
    delete from tl_dep where k = c.k and coalesce(monto, 0) < 100000;

    insert into public.ticket (id, usuario_id, tipo, subido_en, revisado_por, revisado_en, monto, fecha, estado, campania_validadora_id, created_by)
    select pg_temp.lid(18, dp.k * 100 + dp.n), c.uid, 'DEPOSITO', dp.fecha + interval '20 minutes',
           case when dp.estado = 'VALIDADO' then v_coord end, case when dp.estado = 'VALIDADO' then dp.fecha + interval '26 hours' end,
           dp.monto, dp.fecha, dp.estado, case when dp.estado = 'VALIDADO' then v_camp end, c.uid
      from tl_dep dp where dp.k = c.k and dp.destino <> 'RETIRO_COORDINADOR'
    on conflict do nothing;
    insert into public.deposito (id, colportor_id, monto, fecha, ticket_id, destino, concepto, campania_id, validado_en, validado_por,
                                 rechazado_en, rechazado_por, motivo_rechazo, created_by)
    select pg_temp.lid(19, dp.k * 100 + dp.n), c.uid, dp.monto, dp.fecha,
           case when dp.destino <> 'RETIRO_COORDINADOR' then pg_temp.lid(18, dp.k * 100 + dp.n) end,
           dp.destino, dp.concepto, v_camp,
           case when dp.estado = 'VALIDADO' then dp.fecha + interval '26 hours' end, case when dp.estado = 'VALIDADO' then v_coord end,
           case when dp.estado = 'RECHAZADO' then dp.fecha + interval '20 hours' end, case when dp.estado = 'RECHAZADO' then v_coord end,
           dp.motivo, c.uid
      from tl_dep dp where dp.k = c.k
    on conflict do nothing;
    -- Lo que hacen validar_ticket() y confirmar_retiro(): suma a «Depositado» y, si es de la casa editora, baja la deuda.
    for r in select * from tl_dep where k = c.k and estado = 'VALIDADO' order by fecha loop
      perform public.acreditar_en_la_cuenta(c.uid, r.monto, r.concepto = 'CASA_EDITORA');
      if r.concepto = 'CASA_EDITORA' then
        insert into tl_deu values (c.k, r.fecha + interval '26 hours', -r.monto);
      end if;
    end loop;

    -- ------------------------------------------------------------------------------------------------
    -- 4. La cuenta: «En mano» como la calcula el servidor y «Por cobrar» con el saldo de las ventas nuevas; y el historial de
    --    la deuda en sus fechas (lo que mi_deuda_con_la_casa_editora() muestra como «hace siete días»).
    -- ------------------------------------------------------------------------------------------------
    update public.cuenta_colportor cu
       set dinero_en_mano = public.efectivo_en_mano(c.uid),
           dinero_por_cobrar = coalesce(cu.dinero_por_cobrar, 0) + v_porcobrar,
           actualizado_en = now()
     where cu.usuario_id = c.uid and cu.deleted_at is null;
    insert into public.cuenta_deuda_historial (id, usuario_id, deuda, desde)
    select pg_temp.lid(22, c.k * 100 + x.rn), c.uid, v_deuda0 + x.acum, x.cuando
      from (select row_number() over (order by t.cuando) rn, t.cuando,
                   sum(t.delta) over (order by t.cuando rows between unbounded preceding and current row) acum
              from tl_deu t where t.k = c.k) x
    on conflict do nothing;
  end loop;  -- colportores

  -- --------------------------------------------------------------------------------------------------
  -- 5. Transferencias de stock entre colportor1 y colportor3 (una por autorizar, una rechazada)
  -- --------------------------------------------------------------------------------------------------
  if (select count(*) from tl_col where k in (4, 5)) = 2 then
    insert into public.transferencia_stock (id, origen_id, destino_id, coordinador_id, fecha_solicitud, estado, decidido_en, motivo_rechazo, solicitante_id)
    select pg_temp.lid(23, x.n), o.uid, de.uid, case when x.estado <> 'PENDIENTE_AUTORIZACION' then v_coord end, x.fecha, x.estado,
           x.decidido, x.motivo, so.uid
      from (values (1, 5, 4, 4, timestamptz '2026-11-29 18:00-03', 'PENDIENTE_AUTORIZACION', null::timestamptz, null::text),
                   (2, 4, 5, 5, timestamptz '2026-11-21 17:00-03', 'RECHAZADO', timestamptz '2026-11-22 09:00-03',
                    'Quien da necesita ese stock para sus visitas de la semana')) x(n, ko, kd, ks, fecha, estado, decidido, motivo)
      join tl_col o on o.k = x.ko join tl_col de on de.k = x.kd join tl_col so on so.k = x.ks
    on conflict do nothing;
    insert into public.transferencia_item (id, transferencia_id, producto_id, cantidad)
    values (pg_temp.lid(24, 1), pg_temp.lid(23, 1), pg_temp.lprod(1), 3),
           (pg_temp.lid(24, 2), pg_temp.lid(23, 2), pg_temp.lprod(3), 2)
    on conflict do nothing;
  end if;

  -- --------------------------------------------------------------------------------------------------
  -- 6. El color de cada casa nueva en el mapa (ADR-003): entrega pendiente, cobranza pendiente, entrevista agendada o la última visita
  -- --------------------------------------------------------------------------------------------------
  insert into public.house_status (ubicacion_id, lat, lon, tipo_ubicacion, color, prioridad)
  select u.id, u.lat, u.lon, u.tipo, f.color,
         case f.color when 'ENTREGA_Y_COBRANZA_PENDIENTE' then 1 when 'COBRANZA_PENDIENTE' then 2 when 'ENTREVISTA_PROGRAMADA' then 3
                      when 'VENTA_COMPLETA' then 4 when 'ENTREVISTA_SIN_VENTA' then 5 when 'SIN_CONTESTAR' then 6 else 7 end
    from public.ubicacion u
    cross join lateral (
      select case
        when exists (select 1 from public.entrega en join public.venta v on v.id = en.venta_id join public.espacio_persona ep on ep.id = v.espacio_persona_id
                      join public.espacio e on e.id = ep.espacio_id
                     where e.ubicacion_id = u.id and en.pendiente and en.deleted_at is null) then 'ENTREGA_Y_COBRANZA_PENDIENTE'
        when exists (select 1 from public.venta v join public.espacio_persona ep on ep.id = v.espacio_persona_id join public.espacio e on e.id = ep.espacio_id
                     where e.ubicacion_id = u.id and v.deleted_at is null
                       and v.monto_total > coalesce((select sum(cb.monto) from public.cobranza cb
                                                      where cb.venta_id = v.id and cb.deleted_at is null and cb.anulado_at is null), 0)) then 'COBRANZA_PENDIENTE'
        when exists (select 1 from public.agenda a join public.espacio e on e.id = a.espacio_id
                     where e.ubicacion_id = u.id and a.tipo = 'ENTREVISTA' and a.estado = 'PROGRAMADA' and a.deleted_at is null) then 'ENTREVISTA_PROGRAMADA'
        else (select case vi.tipo_resultado when 'VENTA' then 'VENTA_COMPLETA' when 'ENTREVISTA' then 'ENTREVISTA_SIN_VENTA'
                                            when 'NO_CONTESTO' then 'SIN_CONTESTAR' else 'RECHAZO' end
                from public.visita vi join public.espacio e on e.id = vi.espacio_id
               where e.ubicacion_id = u.id and vi.deleted_at is null order by vi.fecha desc, vi.id limit 1) end as color
    ) f
   where u.id::text like 'dede0000-0000-7000-8301-%' and u.deleted_at is null and f.color is not null
  on conflict do nothing;

  raise notice 'Historia de LSM cargada para: %.', (select string_agg(email, ', ' order by k) from tl_col);
end
$lsm$;

-- Resultado (solo lectura): lo que tiene cada colportor en LSM de esta tanda.
select u.email,
       (select count(*) from public.jornada j where j.colportor_id = u.id and j.id::text like 'dede0000-0000-7000-8305-%') as jornadas,
       (select count(*) from public.visita x where x.colportor_id = u.id and x.id::text like 'dede0000-0000-7000-8306-%') as visitas,
       (select count(*) from public.venta x where x.colportor_id = u.id and x.id::text like 'dede0000-0000-7000-8307-%') as ventas,
       (select count(*) from public.agenda x where x.colportor_id = u.id and x.id::text like 'dede0000-0000-7000-83%') as agenda,
       (select count(*) from public.deposito x where x.colportor_id = u.id and x.id::text like 'dede0000-0000-7000-8313-%') as depositos
  from public.usuario u
 where lower(u.email) in ('colportor.demo@example.com', 'colportor1.demo@example.com', 'colportor2.demo@example.com', 'colportor3.demo@example.com')
 order by u.email;
