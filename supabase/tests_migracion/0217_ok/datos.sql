-- Datos con el esquema de 0216 (el pedido ya guarda lo que faltó y la decisión; la línea todavía no sabe lo que llegó tarde
-- ni lo que falta llegar) para probar que 0217 solo suma: los pedidos y las líneas de antes quedan idénticos (con su versión
-- de sync y su xmin_w: ni se enteran los teléfonos), las columnas nuevas quedan vacías, y la colportora confirma lo que llega
-- tarde de un pedido que ya estaba recibido con su decisión. Ver scripts/db-test-migracion.sh.
--
-- Una colportora (b1) inscripta en la campaña del coordinador (c1), con cuatro pedidos: uno recibido y descontado (de 3
-- libros llegó 1: faltaron 2 × 1500), uno recibido en espera (de 2 llegó 1), uno recibido sin decisión ni lo que faltó (un
-- pedido de antes de 0216) y uno despachado sin contar. La foto de antes queda en prueba_0217_* de public: db-reset.sh la
-- borra con el resto.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
values
  ('01920000-0000-7000-8000-0000000217b1', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'migracion217-b1@example.com', 'x', now(), now(), now()),
  ('01920000-0000-7000-8000-0000000217c1', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'migracion217-c1@example.com', 'x', now(), now(), now());
insert into public.usuario_rol (usuario_id, rol_id)
select x.u::uuid, r.id
  from (values ('01920000-0000-7000-8000-0000000217b1', 'COLPORTOR'),
               ('01920000-0000-7000-8000-0000000217c1', 'COORDINADOR')) x(u, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  ('01920000-0000-7000-8000-0000000217e1', 'Campaña 217', 'VERANO', current_date - 10, current_date + 30,
   '01920000-0000-7000-8000-0000000217c1');
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  ('01920000-0000-7000-8000-0000000217e1', '01920000-0000-7000-8000-0000000217b1', now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  ('01920000-0000-7000-8000-0000000217a1', 'Libro uno 217', 'ESPIRITUALES', 1500),
  ('01920000-0000-7000-8000-0000000217a2', 'Libro dos 217', 'ESPIRITUALES', 1000);

insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen, fecha_pedido,
                                        monto_faltante, faltante_decision, faltante_decidido_por, faltante_decidido_en,
                                        monto_descontado) values
  ('01920000-0000-7000-8000-0000000217f1', '01920000-0000-7000-8000-0000000217b1', 'RECIBIDO', 4500, 4500, 'COLPORTOR', now() - interval '8 days',
   3000, 'DESCONTAR', '01920000-0000-7000-8000-0000000217c1', now() - interval '3 days', 3000),
  ('01920000-0000-7000-8000-0000000217f2', '01920000-0000-7000-8000-0000000217b1', 'RECIBIDO', 2000, 2000, 'COLPORTOR', now() - interval '7 days',
   1000, 'ESPERAR', '01920000-0000-7000-8000-0000000217c1', now() - interval '3 days', null),
  ('01920000-0000-7000-8000-0000000217f3', '01920000-0000-7000-8000-0000000217b1', 'RECIBIDO', 1500, 1500, 'COLPORTOR', now() - interval '9 days',
   null, null, null, null, null),
  ('01920000-0000-7000-8000-0000000217f4', '01920000-0000-7000-8000-0000000217b1', 'DESPACHADO', 1500, 1500, 'COLPORTOR', now() - interval '2 days',
   null, null, null, null, null);
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, cantidad_recibida, precio_unitario) values
  ('01920000-0000-7000-8000-0000000217c1', '01920000-0000-7000-8000-0000000217f1', '01920000-0000-7000-8000-0000000217a1', 3, null, 1, 1500),
  ('01920000-0000-7000-8000-0000000217c2', '01920000-0000-7000-8000-0000000217f2', '01920000-0000-7000-8000-0000000217a2', 2, null, 1, 1000),
  ('01920000-0000-7000-8000-0000000217c3', '01920000-0000-7000-8000-0000000217f3', '01920000-0000-7000-8000-0000000217a1', 1, null, 1, 1500),
  ('01920000-0000-7000-8000-0000000217c4', '01920000-0000-7000-8000-0000000217f4', '01920000-0000-7000-8000-0000000217a1', 1, null, null, 1500);
-- La deuda: 1500 (lo que quedó del primero) + 2000 + 1500 + 1500.
insert into public.cuenta_colportor (usuario_id, deuda_total, dinero_por_cobrar) values
  ('01920000-0000-7000-8000-0000000217b1', 6500, 0);
insert into public.stock (usuario_id, producto_id, cantidad_disponible) values
  ('01920000-0000-7000-8000-0000000217b1', '01920000-0000-7000-8000-0000000217a1', 7);

-- La foto de antes: las filas enteras y el registro de sync.
create table public.prueba_0217_pedido  as select * from public.pedido_casa_editora;
create table public.prueba_0217_item    as select * from public.pedido_item;
create table public.prueba_0217_entidad as select nombre, tabla::text as tabla, columna_pk, permite_push, columnas_servidor,
                                                  sigue_campanias, columna_duenio
                                             from sync.entidad;
create table public.prueba_0217_movimiento as select * from public.movimiento_stock;
