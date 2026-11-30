// El bucket `mapas` está definido en tres lados que tienen que decir lo mismo. Si uno cambia y los
// otros no, este test lo avisa en CI.
import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { BUCKET, cacheControlDe, tipoDe } from '../src/bucket.mjs';

const REPO = fileURLToPath(new URL('../..', import.meta.url));

const lista = (texto) => [...texto.matchAll(/'([^']+)'|"([^"]+)"/g)].map((m) => m[1] ?? m[2]);
const leer = async (...partes) => (await readFile(join(REPO, ...partes), 'utf8')).replaceAll('\r\n', '\n');

async function migracionesDelBucket() {
  const dir = join(REPO, 'supabase', 'migrations');
  const archivos = (await readdir(dir)).sort();
  const crea = archivos.find((f) => /_0029_bucket_mapas\.sql$/.test(f));
  assert.ok(crea, 'falta la migración 0029_bucket_mapas');
  const tope = archivos.find((f) => /_0210_el_bucket_mapas_acepta_archivos_de_hasta_2_gib\.sql$/.test(f));
  assert.ok(tope, 'falta la migración 0210 que le sube el tope al bucket mapas');
  return {
    crea: await leer('supabase', 'migrations', crea),
    tope: await leer('supabase', 'migrations', tope),
    // Las que vienen después de la 0029, sin comentarios: la última que toca el bucket es la que manda.
    posteriores: await Promise.all(
      archivos.filter((f) => f > crea).map(async (f) => ({ f, sql: (await leer('supabase', 'migrations', f)).replace(/--.*$/gm, '') })),
    ),
  };
}

test('la migración 0029 crea el bucket como dice bucket.mjs (público y con los mismos tipos de archivo)', async () => {
  const { crea } = await migracionesDelBucket();
  const insert = /insert into storage\.buckets[\s\S]*?on conflict/.exec(crea)?.[0];
  assert.ok(insert, 'no encuentro el insert en storage.buckets');
  assert.match(insert, /'mapas',\s*'mapas',\s*true,/, 'id, name y public = true');
  const mime = /array\[([\s\S]*?)\]/.exec(insert)[1].replace(/--.*$/gm, '');
  assert.deepEqual(lista(mime), [...BUCKET.allowed_mime_types]);
});

test('la última migración que toca el tope del bucket mapas (la 0210) lo deja como dice bucket.mjs: 2 GiB', async () => {
  const { tope, posteriores } = await migracionesDelBucket();
  const update = /update storage\.buckets\s+set file_size_limit = (\d+)[^;]*?where id = 'mapas'/.exec(tope.replace(/--.*$/gm, ''));
  assert.ok(update, 'la 0210 no cambia el file_size_limit del bucket mapas');
  assert.equal(Number(update[1]), BUCKET.file_size_limit);
  assert.equal(BUCKET.file_size_limit, 2 * 1024 ** 3);
  const tocan = posteriores.filter(({ sql }) => /storage\.buckets/.test(sql) && /'mapas'/.test(sql));
  assert.match(tocan.at(-1).f, /_0210_/, 'una migración posterior a la 0210 toca el bucket mapas: actualizá bucket.mjs y este test');
});

test('config.toml tiene el mismo bucket para el Supabase local', async () => {
  const toml = await leer('supabase', 'config.toml');
  const bloque = /^\[storage\.buckets\.mapas\]\n([\s\S]*?)(?=^\[|(?![\s\S]))/m.exec(toml)?.[1];
  assert.ok(bloque, 'falta [storage.buckets.mapas] en config.toml');
  assert.match(bloque, /^public = true$/m);
  assert.match(bloque, /^file_size_limit = "2GiB"$/m);
  const mime = /^allowed_mime_types = \[(.*)\]$/m.exec(bloque)[1];
  assert.deepEqual(lista(mime), [...BUCKET.allowed_mime_types]);
  // El límite global del Storage local no puede quedar por debajo del bucket: si no, rechaza el archivo grande.
  const global = /^\[storage\]\n([\s\S]*?)(?=^\[)/m.exec(toml)?.[1];
  assert.match(global ?? '', /^file_size_limit = "2GiB"$/m);
});

test('las migraciones del bucket no agregan políticas sobre storage.objects: solo escribe la clave de servicio', async () => {
  const { crea, tope } = await migracionesDelBucket();
  for (const sql of [crea, tope].map((t) => t.replace(/--.*$/gm, ''))) {
    assert.doesNotMatch(sql, /create policy/i);
    assert.doesNotMatch(sql, /\bgrant\b/i);
  }
});

test('los paquetes (de ciudad y de zona) se cachean un año; el catálogo y el estilo, un minuto', () => {
  const unAnio = 'public, max-age=31536000, immutable';
  assert.equal(cacheControlDe('paquetes/ciudad/montevideo.aaaaaaaaaaaa.pmtiles'), unAnio);
  assert.equal(cacheControlDe(`zonas/${'0123456789abcdef'.repeat(2)}.pmtiles`), unAnio, 'el nombre de una zona es nuevo en cada versión: nunca se reescribe');
  assert.equal(cacheControlDe('catalogo.json'), 'public, max-age=60');
  assert.equal(cacheControlDe('estilo/colportores.json'), 'public, max-age=60');
  assert.equal(cacheControlDe('estilo/glyphs/NotoSans-Regular/0-255.pbf'), 'public, max-age=86400');
  assert.equal(tipoDe(`zonas/${'0123456789abcdef'.repeat(2)}.pmtiles`), 'application/octet-stream');
});
