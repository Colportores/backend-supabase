-- pgTAP · 0223 sobre los datos de antes: los `graficos = []` de 0212 (que querían decir «sin elegir») pasan a null y Reportes sigue
-- abriendo con los gráficos de todos; lo que tenía gráficos y las columnas quedan como estaban; el interruptor nace apagado; la
-- baja lógica y la cantidad de filas no se tocan; las RPC nuevas leen lo de antes.
-- Ver scripts/db-test-migracion.sh y datos.sql.
begin;
select * from no_plan();

select is((select count(*)::int from public.preferencia_reportes_coordinador), (select count(*)::int from public.prueba_0223_preferencia),
          'siguen todas las filas');
select is((select count(*)::int from public.preferencia_reportes_coordinador p join public.prueba_0223_preferencia s using (id)
            where p.usuario_id is distinct from s.usuario_id or p.columnas is distinct from s.columnas
               or p.deleted_at is distinct from s.deleted_at or p.created_at is distinct from s.created_at), 0,
          'el dueño, las columnas, la baja y la fecha de alta quedaron idénticos');
select is((select graficos from public.preferencia_reportes_coordinador where usuario_id = '01920000-0000-7000-8000-0000000223b1'), null::jsonb,
          'Marta tenía [] (sin elegir en 0212): pasa a null');
select is((select graficos from public.preferencia_reportes_coordinador where usuario_id = '01920000-0000-7000-8000-0000000223b3'), null::jsonb,
          'Ada, con la fila dada de baja, también');
select is((select graficos from public.preferencia_reportes_coordinador where usuario_id = '01920000-0000-7000-8000-0000000223b2'),
          (select graficos from public.prueba_0223_preferencia where usuario_id = '01920000-0000-7000-8000-0000000223b2'),
          'Jorge, con dos gráficos, queda idéntico');
select is((select count(*)::int from public.preferencia_reportes_coordinador where deleted_at is not null), 1, 'la baja de Ada sigue');
select is((select count(*)::int from public.preferencia_reportes_coordinador where mostrar_promedio_del_grupo), 0, 'el promedio nace apagado en todas');
select is((select count(*)::int from public.preferencia_reportes_coordinador where usuario_id = '01920000-0000-7000-8000-0000000223b4'), 0,
          'Juan, que no tenía fila, sigue sin fila: no se inventa una elección');

-- Las RPC leen lo de antes.
select set_config('request.jwt.claims', json_build_object('sub', '01920000-0000-7000-8000-0000000223b1', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', '01920000-0000-7000-8000-0000000223b1', true);
select set_config('role', 'authenticated', true);
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('["ventas","horas"]'::jsonb, null::jsonb, false)$$,
                  'Marta ve sus columnas, los gráficos de todos (no «ninguno») y el promedio apagado');
select is((select graficos from public.guardar_preferencias_reporte('["ventas","horas"]', '[]', true)), '[]'::jsonb, 'y ahora puede guardar «ningún gráfico»');
select set_config('request.jwt.claims', json_build_object('sub', '01920000-0000-7000-8000-0000000223b2', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', '01920000-0000-7000-8000-0000000223b2', true);
select is((select jsonb_array_length(graficos) from public.preferencias_de_reporte()), 2, 'Jorge sigue viendo sus dos gráficos');
select set_config('request.jwt.claims', json_build_object('sub', '01920000-0000-7000-8000-0000000223b4', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', '01920000-0000-7000-8000-0000000223b4', true);
select results_eq($$select columnas, graficos, mostrar_promedio_del_grupo from public.preferencias_de_reporte()$$,
                  $$values ('[]'::jsonb, null::jsonb, false)$$, 'Juan, que nunca guardó nada, ve lo de todos');

select * from finish();
rollback;
