-- Datos con el esquema de 0214 (los pedidos todavía no guardan cuándo se despachó ni se recibió, ni lo que no llegó, y
-- el teléfono no confirma lo recibido) para probar que 0216 solo suma: los pedidos y las líneas de antes quedan idénticos
-- (con su versión de sync y su xmin_w: ni se enteran los teléfonos), el recibido de antes no inventa movimientos ni
-- marcas, y la colportora puede confirmar lo recibido de un pedido que ya estaba despachado. Ver
-- scripts/db-test-migracion.sh.
--
-- Una colportora (b1) inscripta en la campaña del coordinador (c1), con un pedido despachado (dos líneas, una reducida), uno
-- ya recibido antes de la migración y uno autorizado. La foto de antes queda en prueba_0216_* de public: db-reset.sh la
-- borra con el resto.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
values
  ('01920000-0000-7000-8000-0000000216b1', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'migracion216-b1@example.com', 'x', now(), now(), now()),
  ('01920000-0000-7000-8000-0000000216c1', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'migracion216-c1@example.com', 'x', now(), now(), now());
insert into public.usuario_rol (usuario_id, rol_id)
select x.u::uuid, r.id
  from (values ('01920000-0000-7000-8000-0000000216b1', 'COLPORTOR'),
               ('01920000-0000-7000-8000-0000000216c1', 'COORDINADOR')) x(u, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  ('01920000-0000-7000-8000-0000000216e1', 'Campaña 216', 'VERANO', current_date - 10, current_date + 30,
   '01920000-0000-7000-8000-0000000216c1');
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  ('01920000-0000-7000-8000-0000000216e1', '01920000-0000-7000-8000-0000000216b1', now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  ('01920000-0000-7000-8000-0000000216a1', 'Libro uno 216', 'ESPIRITUALES', 1000),
  ('01920000-0000-7000-8000-0000000216a2', 'Libro dos 216', 'ESPIRITUALES', 500);

insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen, fecha_pedido) values
  ('01920000-0000-7000-8000-0000000216f1', '01920000-0000-7000-8000-0000000216b1', 'DESPACHADO', 8000, 5500, 'COLPORTOR', now() - interval '5 days'),
  ('01920000-0000-7000-8000-0000000216f2', '01920000-0000-7000-8000-0000000216b1', 'RECIBIDO', 2000, 2000, 'COLPORTOR', now() - interval '8 days'),
  ('01920000-0000-7000-8000-0000000216f3', '01920000-0000-7000-8000-0000000216b1', 'AUTORIZADO', 1000, 1000, 'COLPORTOR', now() - interval '1 day');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, cantidad_recibida, precio_unitario) values
  ('01920000-0000-7000-8000-0000000216c1', '01920000-0000-7000-8000-0000000216f1', '01920000-0000-7000-8000-0000000216a1', 5, 4, null, 1000),
  ('01920000-0000-7000-8000-0000000216c2', '01920000-0000-7000-8000-0000000216f1', '01920000-0000-7000-8000-0000000216a2', 3, null, null, 500),
  ('01920000-0000-7000-8000-0000000216c3', '01920000-0000-7000-8000-0000000216f2', '01920000-0000-7000-8000-0000000216a1', 2, null, 2, 1000),
  ('01920000-0000-7000-8000-0000000216c4', '01920000-0000-7000-8000-0000000216f3', '01920000-0000-7000-8000-0000000216a1', 1, null, null, 1000);
insert into public.cuenta_colportor (usuario_id, deuda_total, dinero_por_cobrar) values
  ('01920000-0000-7000-8000-0000000216b1', 8500, 0);
insert into public.stock (usuario_id, producto_id, cantidad_disponible) values
  ('01920000-0000-7000-8000-0000000216b1', '01920000-0000-7000-8000-0000000216a1', 7);

-- La foto de antes: las filas enteras y el registro de sync.
create table public.prueba_0216_pedido  as select * from public.pedido_casa_editora;
create table public.prueba_0216_item    as select * from public.pedido_item;
create table public.prueba_0216_entidad as select nombre, tabla::text as tabla, columna_pk, permite_push, columnas_servidor,
                                                  sigue_campanias, columna_duenio
                                             from sync.entidad;
create table public.prueba_0216_movimiento as select * from public.movimiento_stock;
