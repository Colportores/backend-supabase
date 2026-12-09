-- pgTAP · 0230 sobre los datos de antes: las tres fichas (7 y 8 dígitos) quedan idénticas, con su fecha y su versión de sync; la tabla acepta
-- ahora un documento con letras y el registro crea la ficha de quien lo trae.
-- Ver scripts/db-test-migracion.sh y datos.sql.
begin;
select * from no_plan();

select is((select count(*)::int from public.prueba_0230_antes), 3, 'las tres fichas estaban');
select is((select count(*)::int from public.ficha_administrativa f join public.prueba_0230_antes a using (id)
            where to_jsonb(f) is distinct from a.fila), 0,
          'ninguna ficha cambió (cédula, fechas, sync_version y xmin_w incluidos)');
select is((select cedula from public.ficha_administrativa where usuario_id = '01920000-0000-7000-8000-0000000230b2'), '01234567',
          'el cero de adelante de Beto sigue');

-- La forma nueva.
select is((select count(*)::int from pg_constraint where conrelid = 'public.ficha_administrativa'::regclass
            and conname = 'ficha_administrativa_cedula_alfanumerica'), 1, 'el CHECK nuevo está');
select is((select count(*)::int from pg_constraint where conrelid = 'public.ficha_administrativa'::regclass
            and conname = 'ficha_administrativa_cedula_7_u_8_digitos'), 0, 'y el de 7 u 8 dígitos se fue');

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, raw_user_meta_data, created_at, updated_at)
values ('01920000-0000-7000-8000-0000000230d1', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
        'migracion230d1@example.com', 'x', '{"nombre": "Pablo", "apellido": "Peña", "cedula": "aa 999.99"}', now(), now());
select is((select cedula from public.ficha_administrativa where usuario_id = '01920000-0000-7000-8000-0000000230d1'), 'AA99999',
          'el registro de un documento con letras crea la ficha normalizada');

select * from finish();
rollback;
