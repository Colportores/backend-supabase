-- pgTAP · la cédula de la ficha acepta documentos con letras: pasaporte y DNI extranjeros (migración 0230,
-- backend-supabase#371; seguimientos front-colportores-mobile#871 y front-coordinadores-web#262).
--   1. cedula_normalizada(): sin puntos, guiones ni espacios y con las letras a-z de ASCII en mayúscula; no convierte
--      «ß» ni «ı» en letras ASCII.
--   2. El CHECK de la ficha: 5 a 20 letras A-Z o dígitos; el servidor no guarda minúsculas ni signos.
--   3. El registro con un documento con letras crea la ficha normalizada (formas «A9999999» y «AA99999»).
--   4. Lo que no cumple la forma frena el registro con CD005 y el aviso que dice qué hacer, sin repetir lo que llegó.
--   5. La cédula uruguaya de siempre (7 u 8 dígitos) sigue entrando igual.
begin;
select * from no_plan();

create or replace function pg_temp.u(p_sufijo text) returns uuid language sql immutable as $$
  select ('01920000-0000-7000-8000-0000000230' || p_sufijo)::uuid
$$;

create or replace function pg_temp.error_de(p_sql text) returns text language plpgsql as $$
begin
  execute p_sql;
  return 'ok';
exception when others then
  return sqlstate || '|' || sqlerrm;
end $$;

create or replace function pg_temp.registrar(p_sufijo text, p_meta jsonb) returns text language plpgsql as $$
begin
  insert into auth.users (id, instance_id, aud, role, email, encrypted_password, raw_user_meta_data,
                          created_at, updated_at)
  values (pg_temp.u(p_sufijo), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
          'cedula371-' || p_sufijo || '@example.com', 'x', p_meta, now(), now());
  return 'ok';
exception when others then
  return sqlstate || '|' || sqlerrm;
end $$;

create or replace function pg_temp.ficha(p_sufijo text) returns text language sql as $$
  select coalesce((select f.cedula from public.ficha_administrativa f where f.usuario_id = pg_temp.u(p_sufijo)),
                  '(sin ficha)')
$$;

create or replace function pg_temp.rechazo() returns text language sql immutable as $$
  select 'CD005|El documento no es válido: usá solo letras y números, de 5 a 20, con o sin puntos, guiones y espacios (por ejemplo 4.812.309-2 o AB12345). Revisalo y volvé a registrarte.'
$$;

-- ---------------------------------------------------------------------------
-- 1. La forma
-- ---------------------------------------------------------------------------
select is(public.cedula_normalizada('a-9999999'), 'A9999999', 'sube a mayúscula y saca el guion');
select is(public.cedula_normalizada(' aa 999.99 '), 'AA99999', 'saca espacios y puntos');
select is(public.cedula_normalizada('4.567.890-1'), '45678901', 'la cédula uruguaya queda como antes');
select is(public.cedula_normalizada('Ab12Cd'), 'AB12CD', 'mayúsculas y minúsculas mezcladas');
select is(public.cedula_normalizada('ß1234'), 'ß1234', 'una «ß» no se convierte en «SS»');
select is(public.cedula_normalizada('ı1234'), 'ı1234', 'una «ı» sin punto no se convierte en «I»');
select is(public.cedula_normalizada('ñ1234'), 'ñ1234', 'una «ñ» queda como está (y el CHECK la rechaza)');
select is(public.cedula_normalizada(null), null, 'null queda null');

-- ---------------------------------------------------------------------------
-- 2. El CHECK de la ficha
-- ---------------------------------------------------------------------------
select is(
  (select array_agg(c.conname::text order by c.conname)
     from pg_constraint c where c.conrelid = 'public.ficha_administrativa'::regclass and c.contype = 'c'),
  array['ficha_administrativa_cedula_alfanumerica'],
  'un solo CHECK de la cédula: 5 a 20 letras o dígitos');

select is(pg_temp.registrar('c0', '{"nombre":"Sin","apellido":"Ficha"}'), 'ok', 'una cuenta sin ficha');
select is(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                             values (pg_temp.u('c0'), 'a9999999') $$) like '23514|%', true,
          'el servidor no guarda minúsculas');
select is(left(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                                  values (pg_temp.u('c0'), 'AB-12345') $$), 5), '23514', 'ni un guion');
select is(left(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                                  values (pg_temp.u('c0'), 'AB 12345') $$), 5), '23514', 'ni un espacio');
select is(left(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                                  values (pg_temp.u('c0'), 'AB12') $$), 5), '23514', 'ni 4 caracteres');
select is(left(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                                  values (pg_temp.u('c0'), 'ÑAB123') $$), 5), '23514', 'ni una letra fuera de A-Z');
select is(left(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                                  values (pg_temp.u('c0'), E'AB12345\n') $$), 5), '23514', 'ni un salto de línea al final');
select is(left(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                                  values (pg_temp.u('c0'), 'ABCDEFGHIJ12345678901') $$), 5), '23514', 'ni 21 caracteres');
select is(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                             values (pg_temp.u('c0'), 'ABCDEFGHIJ1234567890') $$),
          'ok', 'sí 20 caracteres');
delete from public.ficha_administrativa where usuario_id = pg_temp.u('c0');
select is(pg_temp.error_de($$ insert into public.ficha_administrativa (usuario_id, cedula)
                             values (pg_temp.u('c0'), 'AB123') $$),
          'ok', 'sí 5 caracteres');

-- ---------------------------------------------------------------------------
-- 3. El registro con un documento con letras
-- ---------------------------------------------------------------------------
select is(pg_temp.registrar('a1', '{"nombre":"Marta","apellido":"Gómez","cedula":"A9999999","terminos_version":"v1"}'),
          'ok', 'pasaporte con una letra y 7 dígitos: el registro se crea');
select is(pg_temp.ficha('a1'), 'A9999999', 'y la ficha guarda el documento');
select is((select version from public.consentimiento_terminos where usuario_id = pg_temp.u('a1')), 'v1',
          'el consentimiento se guarda igual');
select is(pg_temp.registrar('a2', '{"cedula":"AA99999"}'), 'ok', 'dos letras y 5 dígitos');
select is(pg_temp.ficha('a2'), 'AA99999', 'se guarda tal cual');
select is(pg_temp.registrar('a3', '{"cedula":"  aa-999.99  "}'), 'ok', 'en minúsculas, con espacios, guion y punto');
select is(pg_temp.ficha('a3'), 'AA99999', 'queda normalizado en mayúsculas y sin signos');
select is(pg_temp.registrar('a4', '{"cedula":"ab 123 45"}'), 'ok', 'espacios en el medio');
select is(pg_temp.ficha('a4'), 'AB12345', 'quedan 7 caracteres en mayúscula');
select is(pg_temp.registrar('a5', '{"cedula":"AB123"}'), 'ok', '5 caracteres, el mínimo');
select is(pg_temp.registrar('a6', '{"cedula":"ABCDEFGHIJ1234567890"}'), 'ok', '20 caracteres, el máximo');
select is(pg_temp.registrar('a7', '{"cedula":"ABCDEFGH"}'), 'ok', 'solo letras también entra (la regla no exige un dígito)');

-- ---------------------------------------------------------------------------
-- 4. Lo que no cumple la forma
-- ---------------------------------------------------------------------------
select is(pg_temp.registrar('e1', '{"cedula":"AB12"}'), pg_temp.rechazo(), '4 caracteres se rechaza');
select is(pg_temp.registrar('e2', '{"cedula":"ABCDEFGHIJ12345678901"}'), pg_temp.rechazo(), '21 caracteres se rechaza');
select is(pg_temp.registrar('e3', '{"cedula":"Ñandú123"}'), pg_temp.rechazo(), 'letras con tilde o ñ se rechazan');
select is(pg_temp.registrar('e4', '{"cedula":"straße12"}'), pg_temp.rechazo(), 'una «ß» se rechaza (no pasa a «SS»)');
select is(pg_temp.registrar('e5', '{"cedula":"AB/12345"}'), pg_temp.rechazo(), 'otro separador se rechaza');
select is(pg_temp.registrar('e6', '{"cedula":"AB12345; drop table usuario"}'), pg_temp.rechazo(), 'texto de más se rechaza');
select is(pg_temp.registrar('e7', '{"cedula":"..-"}'), pg_temp.rechazo(), 'solo puntuación se rechaza');
select is(pg_temp.registrar('e8', '{"cedula":"ＡＢ１２３４５"}'), pg_temp.rechazo(), 'letras y dígitos de ancho completo se rechazan');
select ok(position('SECRETO' in pg_temp.registrar('e9', '{"cedula":"SECRETO;"}')) = 0,
          'el aviso no repite lo que llegó (dato personal)');
select is((select count(*) from public.usuario where id in
            (select pg_temp.u(s) from unnest(array['e1','e2','e3','e4','e5','e6','e7','e8','e9']) s)),
          0::bigint, 'ningún registro rechazado dejó el perfil');
select is((select count(*) from auth.users where id in
            (select pg_temp.u(s) from unnest(array['e1','e2','e3','e4','e5','e6','e7','e8','e9']) s)),
          0::bigint, 'ni la cuenta');

-- ---------------------------------------------------------------------------
-- 5. La cédula uruguaya de siempre
-- ---------------------------------------------------------------------------
select is(pg_temp.registrar('b1', '{"cedula":"4.567.890-1"}'), 'ok', 'con puntos y guion');
select is(pg_temp.ficha('b1'), '45678901', 'queda en 8 dígitos');
select is(pg_temp.registrar('b2', '{"cedula":"01234567"}'), 'ok', 'con un cero adelante');
select is(pg_temp.ficha('b2'), '01234567', 'el cero se conserva');
select is(pg_temp.registrar('b3', '{"cedula":"   "}'), 'ok', 'en blanco: el registro se crea');
select is(pg_temp.ficha('b3'), '(sin ficha)', 'sin ficha');
select is(pg_temp.registrar('b4', '{"nombre":"Sin","apellido":"Clave"}'), 'ok', 'sin la clave: el registro se crea');
select is(pg_temp.ficha('b4'), '(sin ficha)', 'sin ficha');

select * from finish();
rollback;
