-- pgTAP · 0212 sobre los datos de antes: la migración agrega una tabla y dos RPC y no toca ninguna fila existente (las personas, sus
-- roles y las campañas quedan idénticos, versión de sync incluida); la tabla nueva nace vacía, sin inventar una elección por
-- coordinador, y las RPC andan sobre esos datos (quien nunca guardó nada ve lo de todos).
-- Ver scripts/db-test-migracion.sh y datos.sql.
begin;
select * from no_plan();

select is((select count(*)::int from public.usuario u join public.prueba_0212_usuario s using (id) where to_jsonb(u) is distinct from to_jsonb(s)), 0,
          'las personas quedaron idénticas (versión de sync y updated_at incluidos)');
select is((select count(*)::int from public.usuario), (select count(*)::int from public.prueba_0212_usuario), 'y siguen todas');
select is((select count(*)::int from public.usuario_rol r join public.prueba_0212_usuario_rol s using (id) where to_jsonb(r) is distinct from to_jsonb(s)), 0,
          'los roles quedaron idénticos');
select is((select count(*)::int from public.usuario_rol), (select count(*)::int from public.prueba_0212_usuario_rol), 'y siguen todos');
select is((select count(*)::int from public.campania c join public.prueba_0212_campania s using (id) where to_jsonb(c) is distinct from to_jsonb(s)), 0,
          'las campañas quedaron idénticas');

select has_table('public', 'preferencia_reportes_coordinador', 'la tabla nueva existe');
select is((select count(*)::int from public.preferencia_reportes_coordinador), 0,
          'nace vacía: no se inventa una elección por coordinador (Reportes abre con lo de todos)');

-- Las RPC andan sobre esos datos: Marta nunca guardó nada y ve lo de todos; guarda y lo lee; Jorge sigue viendo lo de todos.
select set_config('request.jwt.claims', json_build_object('sub', '01920000-0000-7000-8000-0000000212b1', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', '01920000-0000-7000-8000-0000000212b1', true);
select set_config('role', 'authenticated', true);
select results_eq($$select columnas, graficos from public.preferencias_de_reporte()$$, $$values ('[]'::jsonb, '[]'::jsonb)$$,
                  'Marta, que nunca guardó nada, ve lo de todos');
select is((select columnas from public.guardar_preferencias_reporte('["ventas","horas"]', '[]')), '["ventas","horas"]'::jsonb, 'guarda lo suyo');
select is((select columnas from public.preferencias_de_reporte()), '["ventas","horas"]'::jsonb, 'y lo lee');
select set_config('request.jwt.claims', json_build_object('sub', '01920000-0000-7000-8000-0000000212b2', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', '01920000-0000-7000-8000-0000000212b2', true);
select results_eq($$select columnas, graficos from public.preferencias_de_reporte()$$, $$values ('[]'::jsonb, '[]'::jsonb)$$,
                  'Jorge sigue viendo lo de todos: lo de Marta es de Marta');

select * from finish();
rollback;
