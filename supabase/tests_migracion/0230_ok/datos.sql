-- Datos con el esquema de 0229 para probar la 0230 (la cédula acepta documentos con letras): la migración no mueve datos, solo cambia
-- la forma permitida (de 7 u 8 dígitos a 5 a 20 letras o dígitos). Tres cuentas con ficha, creadas por el registro como en producción:
--   Ana   cédula con puntos y guion  -> la ficha ya está en 8 dígitos
--   Beto  cédula con un cero adelante -> 8 dígitos con el cero
--   Carla cédula de 7 dígitos         -> 7 dígitos
-- La foto de antes queda en public.prueba_0230_antes: db-reset.sh la borra con el resto.
-- Ver scripts/db-test-migracion.sh.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at, raw_user_meta_data)
values
  ('01920000-0000-7000-8000-0000000230b1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion230b1@example.com', 'x', now(), now(), now(), '{"nombre": "Ana", "apellido": "Alfa", "cedula": "4.567.890-1"}'),
  ('01920000-0000-7000-8000-0000000230b2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion230b2@example.com', 'x', now(), now(), now(), '{"nombre": "Beto", "apellido": "Bravo", "cedula": "01234567"}'),
  ('01920000-0000-7000-8000-0000000230b3', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion230b3@example.com', 'x', now(), now(), now(), '{"nombre": "Carla", "apellido": "Cruz", "cedula": "1234567"}');

create table public.prueba_0230_antes as
  select f.*, to_jsonb(f) as fila from public.ficha_administrativa f
   where f.usuario_id in ('01920000-0000-7000-8000-0000000230b1', '01920000-0000-7000-8000-0000000230b2',
                          '01920000-0000-7000-8000-0000000230b3');
