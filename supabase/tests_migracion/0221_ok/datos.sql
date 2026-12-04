-- Datos con el esquema de 0220 (el pedido todavía no guarda una nota, y el teléfono solo confirma lo recibido de un pedido
-- DESPACHADO) para probar que 0221 solo suma: los pedidos y las líneas de antes quedan idénticos (con su versión de sync y su
-- xmin_w: ni se enteran los teléfonos) salvo la columna nueva, vacía; la colportora sigue viendo todos sus pedidos (la
-- política de lectura solo le esconde los borradores, que no había); confirma lo recibido de un pedido AUTORIZADO; y el
-- coordinador carga un pedido a su nombre. Ver scripts/db-test-migracion.sh.
--
-- Una colportora (b1) inscripta en la campaña del coordinador (c1), con cuatro pedidos: autorizado, despachado, por autorizar y
-- recibido. La foto de antes queda en prueba_0221_* de public: db-reset.sh la borra con el resto.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
values
  ('01920000-0000-7000-8000-0000000221b1', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'migracion221-b1@example.com', 'x', now(), now(), now()),
  ('01920000-0000-7000-8000-0000000221c1', '00000000-0000-0000-0000-000000000000',
   'authenticated', 'authenticated', 'migracion221-c1@example.com', 'x', now(), now(), now());
insert into public.usuario_rol (usuario_id, rol_id)
select x.u::uuid, r.id
  from (values ('01920000-0000-7000-8000-0000000221b1', 'COLPORTOR'),
               ('01920000-0000-7000-8000-0000000221c1', 'COORDINADOR')) x(u, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  ('01920000-0000-7000-8000-0000000221e1', 'Campaña 221', 'VERANO', current_date - 10, current_date + 30,
   '01920000-0000-7000-8000-0000000221c1');
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  ('01920000-0000-7000-8000-0000000221e1', '01920000-0000-7000-8000-0000000221b1', now() - interval '10 days');
insert into public.producto (id, nombre, categoria, precio_base_compra) values
  ('01920000-0000-7000-8000-0000000221a1', 'Libro uno 221', 'ESPIRITUALES', 1000),
  ('01920000-0000-7000-8000-0000000221a2', 'Libro dos 221', 'ESPIRITUALES', 500);

insert into public.pedido_casa_editora (id, colportor_id, estado, monto_total, monto_autorizado, origen, fecha_pedido) values
  ('01920000-0000-7000-8000-0000000221f1', '01920000-0000-7000-8000-0000000221b1', 'AUTORIZADO', 5500, 4500, 'COLPORTOR', now() - interval '3 days'),
  ('01920000-0000-7000-8000-0000000221f2', '01920000-0000-7000-8000-0000000221b1', 'DESPACHADO', 2000, 2000, 'COLPORTOR', now() - interval '5 days'),
  ('01920000-0000-7000-8000-0000000221f3', '01920000-0000-7000-8000-0000000221b1', 'PENDIENTE_AUTORIZACION', 1000, null, 'COLPORTOR', now() - interval '1 day'),
  ('01920000-0000-7000-8000-0000000221f4', '01920000-0000-7000-8000-0000000221b1', 'RECIBIDO', 1500, 1500, 'COLPORTOR', now() - interval '8 days');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, cantidad_autorizada, cantidad_recibida, precio_unitario) values
  ('01920000-0000-7000-8000-0000000221c1', '01920000-0000-7000-8000-0000000221f1', '01920000-0000-7000-8000-0000000221a1', 5, 4, null, 1000),
  ('01920000-0000-7000-8000-0000000221c2', '01920000-0000-7000-8000-0000000221f1', '01920000-0000-7000-8000-0000000221a2', 1, null, null, 500),
  ('01920000-0000-7000-8000-0000000221c3', '01920000-0000-7000-8000-0000000221f2', '01920000-0000-7000-8000-0000000221a1', 2, null, null, 1000),
  ('01920000-0000-7000-8000-0000000221c4', '01920000-0000-7000-8000-0000000221f3', '01920000-0000-7000-8000-0000000221a1', 1, null, null, 1000),
  ('01920000-0000-7000-8000-0000000221c5', '01920000-0000-7000-8000-0000000221f4', '01920000-0000-7000-8000-0000000221a2', 3, null, 3, 500);
insert into public.cuenta_colportor (usuario_id, deuda_total, dinero_por_cobrar) values
  ('01920000-0000-7000-8000-0000000221b1', 8000, 0);

-- La foto de antes: las filas enteras y el registro de sync.
create table public.prueba_0221_pedido  as select * from public.pedido_casa_editora;
create table public.prueba_0221_item    as select * from public.pedido_item;
create table public.prueba_0221_entidad as select nombre, tabla::text as tabla, columna_pk, permite_push, columnas_servidor,
                                                  sigue_campanias, columna_duenio
                                             from sync.entidad;
