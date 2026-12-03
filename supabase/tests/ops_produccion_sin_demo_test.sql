-- pgTAP · supabase/chequeos/produccion-sin-demo.sql (backend-supabase#345): producción sin datos de la demo.
--   1. Una fila con el id de cada carga de la demo (5eed0000-…, dede0000-…, 09990000-…) hace fallar el chequeo (PD001) y el
--      mensaje nombra la tabla con su cantidad.
--   2. Un usuario @example.com (los de la demo) también.
--   3. Una fila sin marcas (un id común, un nombre normal) NO se señala.
--   4. Es solo lectura: no cambia ninguna fila.
-- Lo de que ninguna migración trae datos de la demo lo prueba CI aparte: corre este mismo archivo SQL sobre la base recién
-- migrada (ci.yml, «Ninguna migración carga datos de la demo») y scripts/check-deploy.sh busca las marcas en las migraciones.
-- El archivo del chequeo se lee con `cat`, tal como lo corre release.yml con el CLI (un solo DO, sin transacción propia).
begin;
select * from no_plan();

\set chequeo `cat supabase/chequeos/produccion-sin-demo.sql`

-- El mensaje que da el chequeo ('' si no encontró nada).
create or replace function pg_temp.mensaje(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return '';
exception when sqlstate 'PD001' then
  return sqlerrm;
end $$;

-- --- 3. Sin marcas: no se señala ----------------------------------------------------------------------------------
insert into public.pais (id, nombre, iso_code) values ('01920000-0000-7000-8000-000000000345', 'Pais de prueba 345', 'ZZ');
select ok(pg_temp.mensaje(:'chequeo') not like '%public.pais%', 'una fila sin marcas de la demo no se señala');

-- --- 1. Los tres prefijos de las cargas de la demo ----------------------------------------------------------------
insert into public.pais (id, nombre, iso_code) values ('5eed0000-0000-7000-8001-000000000345', 'Demo datos 345', 'ZA');
select ok(pg_temp.mensaje(:'chequeo') like '%PRODUCCION CON DATOS DE LA DEMO%public.pais (1 fila(s))%',
          'el prefijo 5eed0000 (demo-datos, volumen, listas) se señala, con la tabla y la cantidad');
insert into public.pais (id, nombre, iso_code) values ('dede0000-0000-7000-8001-000000000345', 'Demo LSM 345', 'ZB');
insert into public.pais (id, nombre, iso_code) values ('09990000-0000-7000-8001-000000000345', 'Seed ejemplo 345', 'ZC');
select ok(pg_temp.mensaje(:'chequeo') like '%public.pais (3 fila(s))%',
          'dede0000 (demo de Libertador San Martín) y 09990000 (seed de ejemplo) también');
select throws_ok(:'chequeo', 'PD001', null, 'el chequeo falla con el SQLSTATE PD001 (el despliegue queda en rojo)');

-- --- 2. Usuarios @example.com -----------------------------------------------------------------------------------
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, confirmed_at, created_at, updated_at)
values ('01920000-0000-7000-8000-000000000346', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
        'demo.nombre.apellido@example.com', 'x', now(), now(), now());
select ok(pg_temp.mensaje(:'chequeo') like '%auth.users (1 fila(s))%', 'un usuario @example.com (los de la demo) se señala');

-- --- 4. Solo lectura -------------------------------------------------------------------------------------------
create temp table antes as
select (select count(*) from public.pais) as paises, (select count(*) from auth.users) as usuarios;
select pg_temp.mensaje(:'chequeo');
select is((select count(*) from public.pais), (select paises from antes), 'no cambia public.pais');
select is((select count(*) from auth.users), (select usuarios from antes), 'no cambia auth.users');

select * from finish();
rollback;
