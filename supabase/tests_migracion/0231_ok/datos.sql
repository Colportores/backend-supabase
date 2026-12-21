-- Datos con el esquema de 0230 para probar la 0231 (la beca del colportor baja con el pull): la migración no cambia ningún dato de
-- las inscripciones, solo toca las vivas (sube sync_version y updated_at) para que los teléfonos las vuelvan a bajar con las claves
-- nuevas. Una campaña de verano con la coordinadora Ceci y tres inscripciones:
--   Ana   con media beca (meta 2.640.000) y una compra a la CES de 1.000.000 -> le faltarán 6 libros
--   Beto  sin beca, sin compras
--   Dora  con baja en la campaña (deleted_at): no se toca, no vuelve a bajar
-- La foto de antes queda en public.prueba_0231_antes: db-reset.sh la borra con el resto.
-- Ver scripts/db-test-migracion.sh.

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
select ('01920000-0000-7000-8000-0000000231' || s)::uuid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'migracion231' || s || '@example.com', 'x', now(), now(), now()
  from unnest(array['c1', 'b1', 'b2', 'b3']) s;
insert into public.usuario_rol (usuario_id, rol_id)
select ('01920000-0000-7000-8000-0000000231' || x.s)::uuid, r.id
  from (values ('c1', 'COORDINADOR'), ('b1', 'COLPORTOR'), ('b2', 'COLPORTOR'), ('b3', 'COLPORTOR')) x(s, codigo)
  join public.rol r on r.codigo = x.codigo;
insert into public.campania (id, nombre, tipo, fecha_inicio, fecha_fin, coordinador_id) values
  ('01920000-0000-7000-8000-0000000231e1', 'Verano migracion 231', 'VERANO', public.hoy_montevideo() - 30, public.hoy_montevideo() + 30,
   '01920000-0000-7000-8000-0000000231c1');
insert into public.campania_colportor (id, campania_id, usuario_id, created_at, tipo_beca, meta_monto_ces) values
  ('01920000-0000-7000-8000-0000000231f1', '01920000-0000-7000-8000-0000000231e1', '01920000-0000-7000-8000-0000000231b1',
   now() - interval '40 days', 'MEDIA', 2640000),
  ('01920000-0000-7000-8000-0000000231f2', '01920000-0000-7000-8000-0000000231e1', '01920000-0000-7000-8000-0000000231b2',
   now() - interval '40 days', null, null),
  ('01920000-0000-7000-8000-0000000231f3', '01920000-0000-7000-8000-0000000231e1', '01920000-0000-7000-8000-0000000231b3',
   now() - interval '40 days', null, null);
update public.campania_colportor set deleted_at = now() - interval '1 day' where id = '01920000-0000-7000-8000-0000000231f3';

insert into public.producto (id, nombre, categoria, es_bonificable, precio_base_compra) values
  ('01920000-0000-7000-8000-000000023111', 'Bonif migracion 231', 'BONIFICABLES', true, 1000);
insert into public.pedido_casa_editora (id, colportor_id, coordinador_id, fecha_pedido, estado, origen) values
  ('01920000-0000-7000-8000-0000000231a1', '01920000-0000-7000-8000-0000000231b1', '01920000-0000-7000-8000-0000000231c1',
   now() - interval '5 days', 'RECIBIDO', 'COLPORTOR');
insert into public.pedido_item (id, pedido_id, producto_id, cantidad, precio_unitario) values
  ('01920000-0000-7000-8000-0000000231c2', '01920000-0000-7000-8000-0000000231a1', '01920000-0000-7000-8000-000000023111', 1000, 1000);

create table public.prueba_0231_antes as
  select cc.*, to_jsonb(cc) - 'xmin_w' as fila from public.campania_colportor cc
   where cc.campania_id = '01920000-0000-7000-8000-0000000231e1';
