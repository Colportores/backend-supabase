-- pgTAP · 0213 sobre los datos de antes: las 11 ciudades sin límite en OSM reciben su cuadrado aproximado de 4 x 4 km,
-- marcado como aproximado, y ninguna otra ciudad cambia. Ver scripts/db-test-migracion.sh y datos.sql.
begin;
select * from no_plan();

select is((select count(*)::int from public.ciudad c join public.prueba_0213_ciudad s using (id)), 15,
          'las 15 ciudades de antes siguen: no se perdió ninguna');
select is((select count(*)::int from public.ciudad), 15, 'y no se creó ninguna');

select is((select count(*)::int from public.ciudad where bbox_aproximado), 11, 'las 11 ciudades sin límite quedaron aproximadas');
select is((select count(*)::int from public.ciudad c
            where c.id in (select id from public.prueba_0213_ciudad where bbox_oeste is null and origen = 'OSM'
                              and pais_id = '01920000-0000-7000-8000-0000000213a1'
                              and nombre not in ('Salto'))
              and c.bbox_aproximado and c.bbox_oeste is not null and c.bbox_sur is not null
              and c.bbox_este is not null and c.bbox_norte is not null), 11,
          'cada una con sus cuatro valores');
select is((select count(*)::int from public.ciudad c
            where c.bbox_aproximado
              and abs((c.bbox_norte - c.bbox_sur) * 111320 - 4000) < 2
              and abs((c.bbox_este - c.bbox_oeste) * 111320 * cos(radians(c.lat_centro)) - 4000) < 2
              and abs((c.bbox_oeste + c.bbox_este) / 2 - c.lon_centro) < 0.000002
              and abs((c.bbox_sur + c.bbox_norte) / 2 - c.lat_centro) < 0.000002), 11,
          'las 11 miden 4 x 4 km y están centradas');
select is((select (bbox_oeste, bbox_sur, bbox_este, bbox_norte)::text from public.ciudad where nombre = 'Mal Abrigo' and pais_id = '01920000-0000-7000-8000-0000000213a1'),
          '(-56.974582,-34.164365,-56.931164,-34.128433)', 'Mal Abrigo: valores exactos');
select is((select count(*)::int from public.ciudad c join public.prueba_0213_ciudad s using (id)
            where c.bbox_aproximado and c.sync_version > s.sync_version), 11, 'las 11 suben su sync_version: bajan al teléfono');

-- Nada más cambia: ni una columna (salvo la nueva), sync_version y updated_at incluidos.
select is((select count(*)::int from public.ciudad c join public.prueba_0213_ciudad s using (id)
            where not c.bbox_aproximado and (to_jsonb(c) - 'bbox_aproximado') is distinct from to_jsonb(s)), 0,
          'Montevideo, Salto, la manual y la de Chile quedaron idénticas');
select is((select count(*)::int from public.ciudad where not bbox_aproximado), 4, 'y son las cuatro que no tocaba: Montevideo, Salto, Pueblo Aparte y la de Chile');
select is((select bbox_oeste is null from public.ciudad where id = '01920000-0000-7000-8000-0000000213d1'), true, 'Salto sigue sin rectángulo (es de la carga, no del cuadrado)');
select is((select bbox_oeste is null from public.ciudad where id = '01920000-0000-7000-8000-0000000213d3'), true, 'la de Chile también');

select * from finish();
rollback;
