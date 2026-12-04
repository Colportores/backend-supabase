-- Datos con el esquema de 0209 para probar la 0212 (cada coordinador guarda cómo ve Reportes): la migración crea una tabla y dos RPC
-- y NO mueve datos. Dos coordinadores (uno con una campaña), un ADMIN y un colportor; la foto de antes queda en
-- prueba_0212_usuario, prueba_0212_usuario_rol y prueba_0212_campania de public: db-reset.sh las borra con el resto.
-- Ver scripts/db-test-migracion.sh.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at, raw_user_meta_data)
values
  ('01920000-0000-7000-8000-0000000212b1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion212b1@example.com', 'x', now(), now(), now(), '{"nombre": "Marta", "apellido": "Pintos"}'),
  ('01920000-0000-7000-8000-0000000212b2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion212b2@example.com', 'x', now(), now(), now(), '{"nombre": "Jorge", "apellido": "Silva"}'),
  ('01920000-0000-7000-8000-0000000212b3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion212b3@example.com', 'x', now(), now(), now(), '{"nombre": "Ada", "apellido": "Admin"}'),
  ('01920000-0000-7000-8000-0000000212b4', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion212b4@example.com', 'x', now(), now(), now(), '{"nombre": "Juan", "apellido": "Perez"}');
insert into public.usuario_rol (usuario_id, rol_id)
select x.u::uuid, r.id
  from (values ('01920000-0000-7000-8000-0000000212b1', 'COORDINADOR'), ('01920000-0000-7000-8000-0000000212b2', 'COORDINADOR'),
               ('01920000-0000-7000-8000-0000000212b3', 'ADMIN'), ('01920000-0000-7000-8000-0000000212b4', 'COLPORTOR')) x(u, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  ('01920000-0000-7000-8000-0000000212e1', 'Verano 212', 'VERANO', public.hoy_montevideo() - 10, public.hoy_montevideo() + 30,
   '01920000-0000-7000-8000-0000000212b1');

-- La foto de antes: las filas enteras.
create table public.prueba_0212_usuario as select * from public.usuario;
create table public.prueba_0212_usuario_rol as select * from public.usuario_rol;
create table public.prueba_0212_campania as select * from public.campania;
