-- pgTAP · 0227 sobre los datos de antes: la meta de libros cargada en meta_beca y la copia de la inscripción quedan idénticas (con su
-- versión de sync), los dos libros de meta_beca pueden pasar a null, el parámetro del combo existe y las RPC de Becas leen lo de antes
-- con los libros calculados al consultar.
-- Ver scripts/db-test-migracion.sh y datos.sql.
begin;
select * from no_plan();

select is((select count(*)::int from public.meta_beca where id = '01920000-0000-7000-8000-0000000227f1'
            and to_jsonb(meta_beca) = (select fila from public.prueba_0227_antes where tabla = 'meta_beca')), 1,
          'meta_beca: la fila de antes quedó idéntica (60 / 120 libros, sus montos y su versión de sync)');
select is((select count(*)::int from public.campania_colportor cc join public.prueba_0227_antes a on a.id = cc.id
            where a.tabla = 'campania_colportor' and to_jsonb(cc) is distinct from a.fila), 0,
          'campania_colportor: ninguna inscripción cambió (meta_libros copiada y sync_version incluidas)');
select is((select meta_libros from public.campania_colportor where usuario_id = '01920000-0000-7000-8000-0000000227b1'), 60,
          'Ana conserva su meta_libros copiada: 60');
select is((select valor from public.parametro_global where clave = 'valor_combo_beca' and deleted_at is null), 264000,
          'el valor del combo quedó sembrado en 264000');

-- Ahora los libros de meta_beca pueden ir null.
update public.meta_beca set meta_media = null, meta_completa = null where id = '01920000-0000-7000-8000-0000000227f1';
select is((select meta_media is null and meta_completa is null from public.meta_beca where id = '01920000-0000-7000-8000-0000000227f1'), true,
          'meta_media y meta_completa aceptan null');

-- Las RPC de Becas leen lo de antes, con los libros al vuelo (3.000.000 ÷ 264.000 = 11,36 → 11).
select set_config('request.jwt.claims', json_build_object('sub', '01920000-0000-7000-8000-0000000227a1', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', '01920000-0000-7000-8000-0000000227a1', true);
select set_config('role', 'authenticated', true);
select results_eq($$select tipo_beca, meta_libros, meta_monto_ces, libros_faltantes, estado_beca
                      from public.becas_de_campania('01920000-0000-7000-8000-0000000227e1')
                     where usuario_id = '01920000-0000-7000-8000-0000000227b1'$$,
                  $$values ('MEDIA'::text, 11, 3000000::bigint, 11, 'EN_PROGRESO'::text)$$,
                  'Ana en Becas: meta 11 y faltan 11 libros, sin nada guardado');
select results_eq($$select tipo_beca, meta_libros, libros_faltantes
                      from public.becas_de_campania('01920000-0000-7000-8000-0000000227e1')
                     where usuario_id = '01920000-0000-7000-8000-0000000227b2'$$,
                  $$values (null::text, null::integer, null::integer)$$,
                  'Beto, sin beca: sin meta ni faltantes');
select results_eq($$select meta_media, meta_media_monto, meta_completa, meta_completa_monto
                      from public.carreras_de_beca('01920000-0000-7000-8000-0000000227e1')
                     where carrera_id = '01920000-0000-7000-8000-0000000227c1'$$,
                  $$values (11, 3000000::bigint, 23, 6000000::bigint)$$,
                  'el catálogo calcula los libros aunque meta_beca ya no los tenga');

select * from finish();
rollback;
