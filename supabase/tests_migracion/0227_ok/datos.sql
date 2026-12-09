-- Datos con el esquema de 0226 para probar la 0227 (los libros de la beca se calculan al consultar): la migración no mueve datos, pero
-- relaja dos NOT NULL, siembra un parámetro y cambia dos RPC. Tiene que conservar lo de antes: la meta de libros cargada en meta_beca
-- (60 / 120), la copia en la inscripción (meta_libros 60 con tipo MEDIA y 3.000.000 de monto) y su versión de sync.
--   Ana  colportora con media beca asignada (meta_libros 60, meta_monto_ces 3000000), sin compras
--   Beto colportor sin beca
-- La foto de antes queda en public.prueba_0227_antes: db-reset.sh la borra con el resto.
-- Ver scripts/db-test-migracion.sh.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at, raw_user_meta_data)
values
  ('01920000-0000-7000-8000-0000000227a1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion227a1@example.com', 'x', now(), now(), now(), '{"nombre": "Coord", "apellido": "Mig"}'),
  ('01920000-0000-7000-8000-0000000227b1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion227b1@example.com', 'x', now(), now(), now(), '{"nombre": "Ana", "apellido": "Alfa"}'),
  ('01920000-0000-7000-8000-0000000227b2', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'migracion227b2@example.com', 'x', now(), now(), now(), '{"nombre": "Beto", "apellido": "Bravo"}');
insert into public.usuario_rol (usuario_id, rol_id)
select x.u::uuid, r.id
  from (values ('01920000-0000-7000-8000-0000000227a1', 'COORDINADOR'), ('01920000-0000-7000-8000-0000000227b1', 'COLPORTOR'),
               ('01920000-0000-7000-8000-0000000227b2', 'COLPORTOR')) x(u, codigo)
  join public.rol r on r.codigo = x.codigo;

insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  ('01920000-0000-7000-8000-0000000227e1', 'Verano m227', 'VERANO', public.hoy_montevideo() - 30, public.hoy_montevideo() + 30,
   '01920000-0000-7000-8000-0000000227a1');
insert into public.campania_colportor (campania_id, usuario_id, created_at) values
  ('01920000-0000-7000-8000-0000000227e1', '01920000-0000-7000-8000-0000000227b1', now() - interval '40 days'),
  ('01920000-0000-7000-8000-0000000227e1', '01920000-0000-7000-8000-0000000227b2', now() - interval '40 days');

insert into public.carrera (id, nombre) values ('01920000-0000-7000-8000-0000000227c1', 'Teología m227');
insert into public.meta_beca (id, carrera_id, tipo_campania, meta_media, meta_completa, meta_media_monto, meta_completa_monto) values
  ('01920000-0000-7000-8000-0000000227f1', '01920000-0000-7000-8000-0000000227c1', 'VERANO', 60, 120, 3000000, 6000000);

update public.campania_colportor set tipo_beca = 'MEDIA', meta_libros = 60, meta_monto_ces = 3000000
 where campania_id = '01920000-0000-7000-8000-0000000227e1' and usuario_id = '01920000-0000-7000-8000-0000000227b1';

create table public.prueba_0227_antes as
  select 'meta_beca'::text as tabla, id, to_jsonb(m) as fila from public.meta_beca m where id = '01920000-0000-7000-8000-0000000227f1'
  union all
  select 'campania_colportor', cc.id, to_jsonb(cc) from public.campania_colportor cc
   where cc.campania_id = '01920000-0000-7000-8000-0000000227e1';
