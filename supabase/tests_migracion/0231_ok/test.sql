-- pgTAP · 0231 sobre los datos de antes: ninguna inscripción cambia de valor; las vivas suben su versión una vez (para que el teléfono
-- las vuelva a bajar) y la dada de baja queda como estaba; y el pull de Ana trae su beca calculada.
-- Ver scripts/db-test-migracion.sh y datos.sql.
begin;
select * from no_plan();

select is((select count(*)::int from public.prueba_0231_antes), 3, 'las tres inscripciones estaban');

-- Ningún valor cambia (se resta lo que el toque mueve a propósito: updated_at, sync_version y xmin_w).
select is((select count(*)::int
             from public.campania_colportor cc join public.prueba_0231_antes a using (id)
            where (to_jsonb(cc) - 'xmin_w' - 'updated_at' - 'sync_version') is distinct from (a.fila - 'updated_at' - 'sync_version')), 0,
          'ninguna inscripción cambió de valor (tipo, meta, fechas, baja)');
select is((select count(*)::int
             from public.campania_colportor cc join public.prueba_0231_antes a using (id)
            where cc.deleted_at is null and cc.sync_version = a.sync_version + 1), 2,
          'las dos vivas subieron su sync_version en 1 (el teléfono las vuelve a bajar)');
select is((select cc.sync_version from public.campania_colportor cc where cc.id = '01920000-0000-7000-8000-0000000231f3'),
          (select a.sync_version from public.prueba_0231_antes a where a.id = '01920000-0000-7000-8000-0000000231f3'),
          'la dada de baja no se tocó');

-- El pull de Ana trae la beca calculada con la fila (desde cero).
select set_config('request.jwt.claims', json_build_object('sub', '01920000-0000-7000-8000-0000000231b1', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', '01920000-0000-7000-8000-0000000231b1', true);
set local role authenticated;
select is((select (e ->> 'tipo_beca') || '|' || (e ->> 'meta_monto_ces') || '|' || (e ->> 'compra_ces') || '|' || (e ->> 'libros_faltantes')
                  || '|' || (e ->> 'libros_de_la_compra')
             from jsonb_array_elements(sync.pull(array['campania_colportor'], '{}'::jsonb, 100) -> 'rows' -> 'campania_colportor') e),
          'MEDIA|2640000|1000000|6|4', 'el pull de Ana trae tipo, meta, lo comprado (1.000.000), 6 libros que faltan y 4 que cubre la compra');
reset role;

select * from finish();
rollback;
