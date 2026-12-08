-- Datos con el esquema de 0222 para probar la 0223 (Reportes recuerda «ningún gráfico» y el promedio del grupo): la migración mueve
-- datos (los `graficos = []` de 0212, que querían decir «sin elegir», pasan a null) y agrega una columna. Cuatro coordinadores:
--   Marta  con columnas y graficos [] (nunca eligió gráficos)        -> graficos pasa a null, las columnas quedan
--   Jorge  con columnas y dos gráficos                               -> queda idéntico
--   Ada    con graficos [] y la fila dada de baja                    -> graficos pasa a null, la baja queda
--   Juan   sin fila                                                  -> sigue sin fila
-- La foto de antes queda en public.prueba_0223_preferencia: db-reset.sh la borra con el resto.
-- Ver scripts/db-test-migracion.sh.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at, raw_user_meta_data)
values
  ('01920000-0000-7000-8000-0000000223b1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion223b1@example.com', 'x', now(), now(), now(), '{"nombre": "Marta", "apellido": "Pintos"}'),
  ('01920000-0000-7000-8000-0000000223b2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion223b2@example.com', 'x', now(), now(), now(), '{"nombre": "Jorge", "apellido": "Silva"}'),
  ('01920000-0000-7000-8000-0000000223b3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion223b3@example.com', 'x', now(), now(), now(), '{"nombre": "Ada", "apellido": "Lopez"}'),
  ('01920000-0000-7000-8000-0000000223b4', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion223b4@example.com', 'x', now(), now(), now(), '{"nombre": "Juan", "apellido": "Perez"}');
insert into public.usuario_rol (usuario_id, rol_id)
select x.u::uuid, r.id
  from (values ('01920000-0000-7000-8000-0000000223b1'), ('01920000-0000-7000-8000-0000000223b2'),
               ('01920000-0000-7000-8000-0000000223b3'), ('01920000-0000-7000-8000-0000000223b4')) x(u)
  join public.rol r on r.codigo = 'COORDINADOR';

insert into public.preferencia_reportes_coordinador (usuario_id, columnas, graficos, deleted_at) values
  ('01920000-0000-7000-8000-0000000223b1', '["ventas","horas"]', '[]', null),
  ('01920000-0000-7000-8000-0000000223b2', '["monto"]',
   '[{"cifra":"horas","tipo":"cifra","periodo":"toda_la_campania"},{"cifra":"ventas","tipo":"barras","periodo":"ultimas_8"}]', null),
  ('01920000-0000-7000-8000-0000000223b3', '[]', '[]', now());

-- La foto de antes: las filas enteras.
create table public.prueba_0223_preferencia as select * from public.preferencia_reportes_coordinador;
