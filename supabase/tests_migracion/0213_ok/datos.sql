-- Datos con el esquema de 0212 (ciudad sin `bbox_aproximado`) para probar que 0213 le pone el cuadrado de 4 x 4 km a las
-- 11 ciudades que OpenStreetMap no delimita y NO toca ninguna otra. Ver scripts/db-test-migracion.sh.
--
-- Uruguay con las 11 ciudades sin límite en OSM (con los nombres de la lista, «Balnerario Solís» incluido), todas
-- origen OSM y sin rectángulo, más:
--   Montevideo, con su rectángulo (0031)                          -> intacta
--   Salto, sin rectángulo pero con límite en OSM                  -> intacta (el cuadrado es solo de las que la lista trae sin límite)
--   Pueblo Aparte, cargada a mano, no figura en la lista          -> intacta
--   Mal Abrigo de Chile, sin rectángulo                           -> intacta (otro país)
-- La foto de antes queda en prueba_0213_ciudad de public: db-reset.sh la borra con el resto.

insert into public.pais (id, nombre, iso_code) values
  ('01920000-0000-7000-8000-0000000213a1', 'Uruguay', 'UY'),
  ('01920000-0000-7000-8000-0000000213a2', 'Chile',   'CL');

insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro, origen) values
  ('01920000-0000-7000-8000-0000000213c1', 'Guazú-Virá',             'Canelones',  '01920000-0000-7000-8000-0000000213a1', -34.767704, -55.613668, 'OSM'),
  ('01920000-0000-7000-8000-0000000213c2', 'Estanzuela',             'Colonia',    '01920000-0000-7000-8000-0000000213a1', -34.328634, -57.72548,  'OSM'),
  ('01920000-0000-7000-8000-0000000213c3', 'Minas de Narancio',      'Colonia',    '01920000-0000-7000-8000-0000000213a1', -34.139471, -57.96903,  'OSM'),
  ('01920000-0000-7000-8000-0000000213c4', 'Balnerario Solís',       'Maldonado',  '01920000-0000-7000-8000-0000000213a1', -34.792373, -55.383716, 'OSM'),
  ('01920000-0000-7000-8000-0000000213c5', 'Hipódromo',              'Maldonado',  '01920000-0000-7000-8000-0000000213a1', -34.86152,  -54.944825, 'OSM'),
  ('01920000-0000-7000-8000-0000000213c6', 'Las Violetas',           'San José',   '01920000-0000-7000-8000-0000000213a1', -34.745258, -56.42246,  'OSM'),
  ('01920000-0000-7000-8000-0000000213c7', 'Mal Abrigo',             'San José',   '01920000-0000-7000-8000-0000000213a1', -34.146399, -56.952873, 'OSM'),
  ('01920000-0000-7000-8000-0000000213c8', 'Playa Linda',            'San José',   '01920000-0000-7000-8000-0000000213a1', -34.747941, -56.425807, 'OSM'),
  ('01920000-0000-7000-8000-0000000213c9', 'San Luis',               'San José',   '01920000-0000-7000-8000-0000000213a1', -34.729326, -56.460333, 'OSM'),
  ('01920000-0000-7000-8000-0000000213ca', 'Santa Maria',            'San José',   '01920000-0000-7000-8000-0000000213a1', -34.741391, -56.43729,  'OSM'),
  ('01920000-0000-7000-8000-0000000213cb', 'Las Toscas de Caraguatá', 'Tacuarembó', '01920000-0000-7000-8000-0000000213a1', -32.185046, -55.008905, 'OSM'),
  ('01920000-0000-7000-8000-0000000213d1', 'Salto',                  'Salto',      '01920000-0000-7000-8000-0000000213a1', -31.3833,   -57.9667,   'OSM'),
  ('01920000-0000-7000-8000-0000000213d2', 'Pueblo Aparte',          'Rivera',     '01920000-0000-7000-8000-0000000213a1', -30.9,      -55.54,     'MANUAL'),
  ('01920000-0000-7000-8000-0000000213d3', 'Mal Abrigo',             'San José',   '01920000-0000-7000-8000-0000000213a2', -34.146399, -56.952873, 'MANUAL');
insert into public.ciudad (id, nombre, departamento, pais_id, lat_centro, lon_centro, bbox_oeste, bbox_sur, bbox_este, bbox_norte, origen) values
  ('01920000-0000-7000-8000-0000000213d0', 'Montevideo', 'Montevideo', '01920000-0000-7000-8000-0000000213a1', -34.9011, -56.1645,
   -56.433, -34.945, -55.948, -34.701, 'OSM');

create table public.prueba_0213_ciudad as select * from public.ciudad;
