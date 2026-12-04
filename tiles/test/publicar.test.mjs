import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { ciudadesPublicables } from '../src/ambito.mjs';
import { validar } from '../src/catalogo.mjs';
import { RAIZ_ASSETS } from '../src/lib-mapa.mjs';
import { ampliarBbox } from '../src/margen.mjs';
import { estiloDePrueba } from './ayudas.mjs';
import {
  RUTA_CATALOGO,
  RUTA_ESTILO,
  listarArchivos,
  publicarCatalogoDeEstilo,
  publicarCiudades,
  publicarEstilo,
  serializarEstilo,
  versionDeEstilo,
} from '../src/publicar.mjs';
import { clienteStorage } from '../src/storage.mjs';

const AMBITO = '09990000-0000-7000-8003-000000000001';
const ESTILO_V = 'e'.repeat(64);
const MONTEVIDEO = { slug: 'montevideo', nombre: 'Montevideo', ciudad_id: AMBITO, bbox: [-56.433, -34.945, -55.948, -34.701] };
// Lo que se le pide al recorte de Montevideo: su rectángulo con margen (margen.mjs). El tamaño falso se mide contra eso.
const MONTEVIDEO_CORTADO = ampliarBbox(MONTEVIDEO.bbox);
const sha = (buf) => createHash('sha256').update(buf).digest('hex');

/**
 * Un bucket en memoria con la misma interfaz que clienteStorage(), y el orden de lo que se subió.
 * Como el real, anota cuándo se subió cada objeto: con la hora de `storage.reloj`, que el test mueve.
 */
function bucketFalso({ previo = {}, fechas = {} } = {}) {
  const objetos = new Map(Object.entries(previo));
  const subidas = [];
  const storage = {
    objetos,
    subidas,
    reloj: '2026-10-07T11:00:00Z',
    async subir(ruta, contenido, { contentType, cacheControl }) {
      objetos.set(ruta, Buffer.from(contenido));
      fechas[ruta] = storage.reloj;
      subidas.push({ ruta, contentType, cacheControl });
    },
    async bajarJson(ruta) {
      return objetos.has(ruta) ? JSON.parse(objetos.get(ruta).toString()) : null;
    },
    async existe(ruta) {
      return objetos.has(ruta);
    },
    async listar(prefijo) {
      return [...objetos.keys()]
        .filter((r) => r.startsWith(`${prefijo}/`))
        .map((ruta) => ({ ruta, actualizado_en: fechas[ruta] ?? '2026-10-07T11:00:00Z' }));
    },
    async borrar(rutas) {
      for (const r of rutas) objetos.delete(r);
    },
  };
  return storage;
}

/** Un recorte de mentira: escribe un archivo cuyo contenido y tamaño dependen del zoom, del área y de `semilla`. */
function recorteFalso({ bytesPorZoom = { 15: 10_000, 14: 4_000 }, semilla = 'a' } = {}) {
  const llamadas = [];
  return {
    llamadas,
    extraer: async ({ bbox, zoomMax, destino }) => {
      llamadas.push({ bbox, zoomMax });
      const [o, s, e, n] = MONTEVIDEO_CORTADO;
      const fraccion = ((bbox[2] - bbox[0]) * (bbox[3] - bbox[1])) / ((e - o) * (n - s));
      const tamano = Math.round(bytesPorZoom[zoomMax] * fraccion);
      const contenido = Buffer.alloc(tamano, `${semilla}${zoomMax}${bbox.join()}`);
      await writeFile(destino, contenido);
      return tamano;
    },
  };
}

async function conTmp(fn) {
  const tmp = await mkdtemp(join(tmpdir(), 'publicar-test-'));
  try {
    return await fn(tmp);
  } finally {
    await rm(tmp, { recursive: true, force: true });
  }
}

const AHORA = '2026-10-07T12:00:00Z';
const opciones = (storage, recorte, tmp, extra = {}) => ({
  storage,
  ciudades: [MONTEVIDEO],
  extraer: recorte.extraer,
  tmp,
  build: '20261006',
  estiloVersion: ESTILO_V,
  ahora: AHORA,
  limites: { maxBytes: 50_000 },
  ...extra,
});

test('publica una ciudad: sube el paquete y, recién después, el catálogo que lo describe', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const recorte = recorteFalso();
    const { catalogo } = await publicarCiudades(opciones(storage, recorte, tmp));

    const rutas = storage.subidas.map((s) => s.ruta);
    assert.equal(rutas.length, 2);
    assert.match(rutas[0], /^paquetes\/ciudad\/montevideo\.[0-9a-f]{12}\.pmtiles$/);
    assert.equal(rutas[1], RUTA_CATALOGO, 'el catálogo va último: nunca apunta a algo que no está');

    const [p] = catalogo.paquetes;
    assert.equal(p.id, 'ciudad-montevideo');
    assert.equal(p.nivel, 'ciudad');
    assert.equal(p.ambito_id, AMBITO, 'el catálogo lleva el id de public.ciudad: la app elige su paquete por él');
    assert.equal(catalogo.estilo.version, ESTILO_V, 'y la versión del estilo, como los paquetes');
    assert.equal(p.zoom_max, 15);
    assert.equal(p.tamano_bytes, 10_000);
    assert.equal(p.fuente_build, '20261006');
    assert.equal(p.partes[0].archivo, rutas[0]);
    assert.equal(p.partes[0].sha256, sha(storage.objetos.get(rutas[0])), 'el SHA-256 del catálogo es el del archivo subido');
    assert.equal(p.partes[0].tamano_bytes, storage.objetos.get(rutas[0]).length);
    assert.deepEqual(validar(catalogo), []);
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)), catalogo);

    assert.equal(storage.subidas[0].cacheControl, 'public, max-age=31536000, immutable');
    assert.equal(storage.subidas[1].cacheControl, 'public, max-age=60');
    assert.equal(storage.subidas[0].contentType, 'application/octet-stream');
    assert.equal(storage.subidas[1].contentType, 'application/json');
  }));

test('volver a publicar lo mismo no sube nada nuevo ni cambia la fecha del paquete', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    const antes = structuredClone(await storage.bajarJson(RUTA_CATALOGO));
    const cantidad = storage.subidas.length;

    const mensajes = [];
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, { ahora: '2026-10-08T12:00:00Z', log: (m) => mensajes.push(m) }),
    );
    assert.ok(mensajes.some((m) => m.includes('ciudad-montevideo: sin cambios')), 'lo dice: scripts y la prueba contra Storage lo esperan');
    assert.equal(storage.subidas.length, cantidad + 1, 'solo el catálogo (generado_en)');
    assert.equal(storage.subidas.at(-1).ruta, RUTA_CATALOGO);
    assert.deepEqual(catalogo.paquetes, antes.paquetes, 'el paquete queda idéntico: la app no ve una actualización');
  }));

test('con contenido nuevo el archivo nuevo convive con el viejo y la app ve una actualización', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'a' }), tmp));
    const { catalogo: v2, borrados } = await publicarCiudades(
      opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-10-08T12:00:00Z', build: '20261008' }),
    );

    assert.notEqual(v2.paquetes[0].version, v1.paquetes[0].version);
    assert.notEqual(v2.paquetes[0].partes[0].archivo, v1.paquetes[0].partes[0].archivo);
    assert.equal(v2.paquetes[0].fuente_build, '20261008');
    assert.equal(v2.paquetes[0].actualizado_en, '2026-10-08T12:00:00Z');
    assert.ok(storage.objetos.has(v1.paquetes[0].partes[0].archivo), 'el viejo sigue ahí: un teléfono puede estar bajándolo');
    assert.deepEqual(borrados, []);
    assert.deepEqual(v2.retirados, [{ archivo: v1.paquetes[0].partes[0].archivo, desde: '2026-10-08T12:00:00Z' }]);
  }));

test('republicar semanas después no borra en la misma corrida el mapa que acaba de dejar de ser el vigente', () =>
  conTmp(async (tmp) => {
    // HU-SYNC-010: un teléfono con la descarga pausada la retoma con un Range del archivo que bajaba.
    const storage = bucketFalso();
    storage.reloj = '2026-10-07T12:00:00Z';
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'a' }), tmp));
    const viejo = v1.paquetes[0].partes[0].archivo;

    // 30 días después sale un build nuevo: el viejo tiene un mes de subido, pero recién ahora deja de ser el vigente.
    const SALIO = '2026-11-06T12:00:00Z';
    storage.reloj = SALIO;
    const { catalogo: v2, borrados } = await publicarCiudades(
      opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: SALIO, build: '20261106' }),
    );
    assert.notEqual(v2.paquetes[0].partes[0].archivo, viejo);
    assert.deepEqual(borrados, [], 'no se borra en la misma corrida que publica el nuevo');
    assert.ok(storage.objetos.has(viejo), 'el viejo sigue ahí para el teléfono que lo está bajando');
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)).retirados, [{ archivo: viejo, desde: SALIO }]);
    assert.deepEqual(validar(v2), []);

    // Cuatro días después (otra publicación, sin cambios en los mapas): sigue, y su fecha de retiro no se mueve.
    storage.reloj = '2026-11-10T12:00:00Z';
    const r3 = await publicarCiudades(
      opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-11-10T12:00:00Z', build: '20261110' }),
    );
    assert.deepEqual(r3.borrados, []);
    assert.ok(storage.objetos.has(viejo));
    assert.deepEqual(r3.catalogo.retirados, [{ archivo: viejo, desde: SALIO }]);

    // Pasados 7 días desde que salió, ahora sí: se borra y el catálogo deja de recordarlo.
    storage.reloj = '2026-11-14T12:00:00Z';
    const r4 = await publicarCiudades(
      opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-11-14T12:00:00Z', build: '20261114' }),
    );
    assert.deepEqual(r4.borrados, [viejo]);
    assert.equal(storage.objetos.has(viejo), false);
    assert.ok(storage.objetos.has(v2.paquetes[0].partes[0].archivo), 'el vigente nunca se borra');
    assert.deepEqual(r4.catalogo.retirados, []);
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)).retirados, []);
  }));

test('si el borrado falla, el catálogo ya quedó publicado y la próxima corrida junta lo que quedó', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    storage.reloj = '2026-10-07T12:00:00Z';
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'a' }), tmp));
    const viejo = v1.paquetes[0].partes[0].archivo;

    // Sale el 12/10; el 20/10 ya pasaron sus 7 días y el borrado falla una vez.
    storage.reloj = '2026-10-12T12:00:00Z';
    await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-10-12T12:00:00Z' }));
    const borrarOriginal = storage.borrar;
    storage.borrar = async () => {
      throw new Error('Borrar objetos falló: 500');
    };
    storage.reloj = '2026-10-20T12:00:00Z';
    await assert.rejects(
      publicarCiudades(opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-10-20T12:00:00Z' })),
      /Borrar objetos falló/,
    );
    assert.ok(storage.objetos.has(viejo), 'no se borró');
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)).retirados, [], 'el catálogo ya no lo recuerda como retirado');

    storage.borrar = borrarOriginal;
    storage.reloj = '2026-10-21T12:00:00Z';
    const { borrados } = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-10-21T12:00:00Z' }));
    assert.deepEqual(borrados, [viejo], 'sin fecha de retiro, se junta por su fecha de subida (ya vieja)');
  }));

test('cambiar el nombre o el ámbito de una ciudad llega al catálogo aunque los mapas no cambien', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    assert.equal(v1.paquetes[0].ambito_id, AMBITO);
    const cantidad = storage.subidas.length;

    // Se recarga la ciudad en la base (otro id) y se la renombra: lo que dice public.ciudad manda.
    const mensajes = [];
    const { catalogo: v2 } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        ciudades: [{ ...MONTEVIDEO, ciudad_id: '09990000-0000-7000-8003-000000000002', nombre: 'Montevideo (capital)' }],
        ahora: '2026-10-08T12:00:00Z',
        build: '20261007',
        log: (m) => mensajes.push(m),
      }),
    );
    const [p] = v2.paquetes;
    assert.equal(p.ambito_id, '09990000-0000-7000-8003-000000000002');
    assert.equal(p.nombre, 'Montevideo (capital)');
    assert.equal(p.version, v1.paquetes[0].version, 'el mapa es el mismo: la app no ve una actualización');
    assert.equal(p.actualizado_en, v1.paquetes[0].actualizado_en);
    assert.equal(p.fuente_build, '20261006', 'el build es el del contenido, que no cambió');
    assert.deepEqual(p.partes, v1.paquetes[0].partes);
    assert.equal(storage.subidas.length, cantidad + 1, 'solo el catálogo');
    assert.ok(mensajes.some((m) => m.includes('datos del catálogo actualizados')));
    assert.ok(!mensajes.some((m) => m.includes('sin cambios')));
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)).paquetes[0].ambito_id, p.ambito_id);
    assert.deepEqual(validar(v2), []);
  }));

test('una ciudad sin ciudad_id (no está en public.ciudad) no se publica: ni un archivo ni el catálogo', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const recorte = recorteFalso();
    await assert.rejects(
      publicarCiudades(opciones(storage, recorte, tmp, { ciudades: [{ ...MONTEVIDEO, ciudad_id: undefined }] })),
      /Falta el ciudad_id.*montevideo.*No se subió nada/s,
    );
    assert.equal(storage.subidas.length, 0);
    assert.equal(recorte.llamadas.length, 0, 'ni siquiera recorta');
  }));

test('sin versión del estilo (ni en la corrida ni en el catálogo del bucket) no se publica nada', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await assert.rejects(
      publicarCiudades(opciones(storage, recorteFalso(), tmp, { estiloVersion: undefined })),
      /publicá el estilo primero/,
    );
    assert.equal(storage.subidas.length, 0);
  }));

test('publicar solo ciudades conserva la versión del estilo que ya figuraba en el catálogo', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, { estiloVersion: undefined, ahora: '2026-10-08T12:00:00Z' }),
    );
    assert.equal(catalogo.estilo.version, ESTILO_V);
    assert.deepEqual(validar(catalogo), []);
  }));

test('publicar solo el estilo actualiza el catálogo (estilo.version) y deja los paquetes como están', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    const cantidad = storage.subidas.length;

    const nueva = 'f'.repeat(64);
    const mensajes = [];
    const { catalogo } = await publicarCatalogoDeEstilo({
      storage,
      estiloVersion: nueva,
      ahora: '2026-10-09T12:00:00Z',
      log: (m) => mensajes.push(m),
    });
    assert.equal(catalogo.estilo.version, nueva);
    assert.deepEqual(catalogo.paquetes, v1.paquetes, 'los paquetes no se tocan');
    assert.equal(catalogo.generado_en, '2026-10-09T12:00:00Z');
    assert.equal(storage.subidas.length, cantidad + 1, 'solo se sube el catálogo');
    assert.equal(storage.subidas.at(-1).ruta, RUTA_CATALOGO);
    assert.equal(storage.subidas.at(-1).cacheControl, 'public, max-age=60');
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)), catalogo);
    assert.deepEqual(validar(catalogo), []);
  }));

test('publicar solo el estilo en un bucket sin catálogo crea uno sin paquetes y válido', () =>
  conTmp(async () => {
    const storage = bucketFalso();
    const { catalogo } = await publicarCatalogoDeEstilo({ storage, estiloVersion: ESTILO_V, ahora: AHORA });
    assert.deepEqual(catalogo.paquetes, []);
    assert.equal(catalogo.estilo.version, ESTILO_V);
    assert.deepEqual(validar(catalogo), []);
    assert.equal(storage.subidas.length, 1);
  }));

test('con --dry-run el estilo no escribe el catálogo', () =>
  conTmp(async () => {
    const storage = bucketFalso();
    await publicarCatalogoDeEstilo({ storage, estiloVersion: ESTILO_V, ahora: AHORA, dryRun: true });
    assert.equal(storage.subidas.length, 0);
  }));

test('lo que nunca estuvo en un catálogo se borra pasados 7 días desde que se subió', () =>
  conTmp(async (tmp) => {
    // Una publicación cortada a la mitad dejó un archivo subido y sin figurar en el catálogo (que sí existe).
    const huerfano = 'paquetes/ciudad/montevideo.000000000000.pmtiles';
    const reciente = 'paquetes/ciudad/montevideo.111111111111.pmtiles';
    const fechas = {};
    const storage = bucketFalso({ fechas });
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ahora: '2026-09-19T12:00:00Z' }));
    storage.objetos.set(huerfano, Buffer.from('x'));
    storage.objetos.set(reciente, Buffer.from('y'));
    fechas[huerfano] = '2026-09-20T00:00:00Z';
    fechas[reciente] = '2026-10-05T00:00:00Z';
    const { borrados } = await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    assert.deepEqual(borrados, [huerfano]);
    assert.equal(storage.objetos.has(huerfano), false);
    assert.equal(storage.objetos.has(reciente), true);
  }));

test('sin catálogo previo (alguien lo borró) la corrida no borra nada: lo viejo queda retirado desde hoy y se borra a los 7 días (#76)', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    storage.reloj = '2026-10-07T12:00:00Z';
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'a' }), tmp));
    const viejo = v1.paquetes[0].partes[0].archivo;

    // Un mes después alguien borra catalogo.json a mano y sale un build nuevo: el viejo tiene un mes de subido,
    // pero nadie sabe desde cuándo dejó de ser el vigente y un teléfono puede estar bajándolo.
    storage.objetos.delete(RUTA_CATALOGO);
    const SALIO = '2026-11-06T12:00:00Z';
    storage.reloj = SALIO;
    const mensajes = [];
    const { catalogo: v2, borrados } = await publicarCiudades(
      opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: SALIO, build: '20261106', log: (m) => mensajes.push(m) }),
    );
    assert.notEqual(v2.paquetes[0].partes[0].archivo, viejo);
    assert.deepEqual(borrados, [], 'sin catálogo previo, esta corrida no borra nada');
    assert.ok(storage.objetos.has(viejo), 'el viejo sigue ahí para el teléfono que lo está bajando');
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)).retirados, [{ archivo: viejo, desde: SALIO }]);
    assert.ok(mensajes.some((m) => m.startsWith('aviso: el bucket no tenía catálogo')), 'y lo dice');
    assert.deepEqual(validar(v2), []);

    // La próxima corrida (menos de 7 días) tampoco lo borra: antes de este arreglo lo juzgaba por su fecha de subida.
    storage.reloj = '2026-11-08T12:00:00Z';
    const r3 = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-11-08T12:00:00Z' }));
    assert.deepEqual(r3.borrados, []);
    assert.ok(storage.objetos.has(viejo));

    // Pasados 7 días desde hoy-sin-catálogo, sí.
    storage.reloj = '2026-11-14T12:00:00Z';
    const r4 = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-11-14T12:00:00Z' }));
    assert.deepEqual(r4.borrados, [viejo]);
    assert.equal(storage.objetos.has(viejo), false);
  }));

test('sin catálogo previo, `--solo estilo` y después `--solo ciudades` (la guía de «Publicar a mano») no borran el mapa que ya estaba (#76)', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    storage.reloj = '2026-10-07T12:00:00Z';
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'a' }), tmp));
    const viejo = v1.paquetes[0].partes[0].archivo;
    storage.objetos.delete(RUTA_CATALOGO);

    // Un mes después: primero el estilo (sube un catálogo sin paquetes) y enseguida las ciudades con un mapa nuevo.
    const HOY = '2026-11-06T12:00:00Z';
    storage.reloj = HOY;
    const mensajes = [];
    const { catalogo: soloEstilo } = await publicarCatalogoDeEstilo({ storage, estiloVersion: ESTILO_V, ahora: HOY, log: (m) => mensajes.push(m) });
    assert.deepEqual(soloEstilo.paquetes, []);
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)).retirados, [{ archivo: viejo, desde: HOY }]);
    assert.ok(mensajes.some((m) => m.startsWith('aviso: el bucket no tenía catálogo')), 'y lo dice');

    const { catalogo: v2, borrados } = await publicarCiudades(
      opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: HOY, build: '20261106', estiloVersion: undefined }),
    );
    assert.notEqual(v2.paquetes[0].partes[0].archivo, viejo);
    assert.deepEqual(borrados, [], 'el mapa que ya estaba no se borra en el acto');
    assert.ok(storage.objetos.has(viejo));
    assert.deepEqual(v2.retirados, [{ archivo: viejo, desde: HOY }]);
  }));

test('`--solo estilo` con el catálogo presente no lista ni retira nada: solo cambia la versión del estilo', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    let listados = 0;
    const listar = storage.listar;
    storage.listar = async (p) => (listados++, listar(p));
    const { catalogo } = await publicarCatalogoDeEstilo({ storage, estiloVersion: 'f'.repeat(64), ahora: '2026-10-08T12:00:00Z' });
    assert.equal(listados, 0);
    assert.deepEqual(catalogo.retirados, []);
  }));

test('sin catálogo previo y sin nada más en el bucket no hay aviso ni retirados', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const mensajes = [];
    const { catalogo, borrados } = await publicarCiudades(opciones(storage, recorteFalso(), tmp, { log: (m) => mensajes.push(m) }));
    assert.deepEqual(borrados, []);
    assert.deepEqual(catalogo.retirados, []);
    assert.ok(!mensajes.some((m) => m.includes('no tenía catálogo')));
  }));

test('un contenido retirado hace 13 días que esta corrida vuelve a hacer vigente no se borra: se decide con el catálogo fusionado, no con el previo (#76)', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    storage.reloj = '2026-10-07T12:00:00Z';
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'a' }), tmp));
    const a = v1.paquetes[0].partes[0].archivo;

    // v2 reemplaza a v1: v1 queda retirado desde el 08/10.
    storage.reloj = '2026-10-08T12:00:00Z';
    await publicarCiudades(opciones(storage, recorteFalso({ semilla: 'b' }), tmp, { ahora: '2026-10-08T12:00:00Z' }));
    assert.deepEqual(JSON.parse(storage.objetos.get(RUTA_CATALOGO)).retirados.map((r) => r.archivo), [a]);

    // 13 días después se vuelve al mapa de v1 (mismo contenido, mismo archivo): ya pasó su gracia, pero es el vigente.
    storage.reloj = '2026-10-21T12:00:00Z';
    const { catalogo, borrados } = await publicarCiudades(
      opciones(storage, recorteFalso({ semilla: 'a' }), tmp, { ahora: '2026-10-21T12:00:00Z' }),
    );
    assert.equal(catalogo.paquetes[0].partes[0].archivo, a);
    assert.deepEqual(borrados, [], 'el vigente nunca se borra');
    assert.ok(storage.objetos.has(a), 'el catálogo no puede apuntar a un archivo borrado');
    assert.deepEqual(catalogo.retirados.map((r) => r.archivo).includes(a), false, 'y deja de figurar como retirado');
  }));

test('una ciudad que no entra se parte en dos archivos a zoom 15 (nunca baja a 14) y el catálogo lo dice', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    // A zoom 14 entraría entera: no se prueba (decisión del 09/11, «Zoom 14»: a 14 no vienen los números de puerta).
    const recorte = recorteFalso({ bytesPorZoom: { 15: 90_000, 14: 30_000 } });
    const { catalogo } = await publicarCiudades(opciones(storage, recorte, tmp));
    const [p] = catalogo.paquetes;
    assert.equal(p.partes.length, 2);
    assert.match(p.partes[0].archivo, /montevideo\.parte1de2\./);
    assert.match(p.partes[1].archivo, /montevideo\.parte2de2\./);
    assert.equal(p.zoom_max, 15);
    assert.ok(recorte.llamadas.every((l) => l.zoomMax === 15));
    assert.ok(p.partes.every((x) => x.tamano_bytes <= 50_000));
    assert.equal(p.tamano_bytes, p.partes[0].tamano_bytes + p.partes[1].tamano_bytes);
    assert.deepEqual(validar(catalogo), []);
  }));

test('una ciudad que ni partida en dos entra se parte en más archivos, todos a zoom 15', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const recorte = recorteFalso({ bytesPorZoom: { 15: 180_000 } });
    const { catalogo } = await publicarCiudades(opciones(storage, recorte, tmp));
    const [p] = catalogo.paquetes;
    assert.equal(p.partes.length, 4);
    assert.deepEqual(
      p.partes.map((x) => x.archivo.match(/parte(\d)de4/)?.[1]),
      ['1', '2', '3', '4'],
    );
    assert.equal(p.zoom_max, 15);
    assert.ok(p.partes.every((x) => x.tamano_bytes <= 50_000));
    assert.equal(new Set(p.partes.map((x) => x.sha256)).size, 4, 'cada parte es un archivo distinto');
    assert.deepEqual(validar(catalogo), []);
  }));

test('si una ciudad no entra de ninguna manera, no se publica nada (ni siquiera el catálogo)', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    // 4 MB contra un tope de 50 kB: ni en 64 partes entra (62,5 kB cada una).
    const recorte = recorteFalso({ bytesPorZoom: { 15: 4_000_000 } });
    await assert.rejects(publicarCiudades(opciones(storage, recorte, tmp)), /No entra/);
    assert.equal(storage.subidas.length, 0);
  }));

test('con --dry-run recorta y mide, pero no escribe en el bucket', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const mensajes = [];
    const { catalogo } = await publicarCiudades(opciones(storage, recorteFalso(), tmp, { dryRun: true, log: (m) => mensajes.push(m) }));
    assert.equal(storage.subidas.length, 0);
    assert.equal(catalogo.paquetes.length, 1);
    assert.ok(mensajes.some((m) => m.includes('[dry-run]')));
  }));

test('los otros paquetes del catálogo (otra ciudad) no se pierden al republicar una ciudad', () =>
  conTmp(async (tmp) => {
    const salto = {
      id: 'ciudad-salto',
      nivel: 'ciudad',
      ambito_id: '09990000-0000-7000-8003-000000000009',
      nombre: 'Salto',
      zoom_min: 0,
      zoom_max: 15,
      tamano_bytes: 5,
      version: 'a'.repeat(64),
      partes: [{ archivo: 'paquetes/ciudad/salto.aaaaaaaaaaaa.pmtiles', tamano_bytes: 5, sha256: 'a'.repeat(64) }],
      fuente_build: '20261001',
      actualizado_en: '2026-10-01T00:00:00Z',
    };
    const previo = {
      version: 1,
      generado_en: '2026-10-01T00:00:00Z',
      estilo: { url: RUTA_ESTILO, fuente_de_tiles: 'protomaps' },
      paquetes: [salto],
    };
    const storage = bucketFalso({
      previo: {
        [RUTA_CATALOGO]: Buffer.from(JSON.stringify(previo)),
        'paquetes/ciudad/salto.aaaaaaaaaaaa.pmtiles': Buffer.from('zzzzz'),
      },
    });
    const { catalogo, borrados } = await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    assert.deepEqual(catalogo.paquetes.map((p) => p.id), ['ciudad-montevideo', 'ciudad-salto']);
    assert.deepEqual(borrados, []);
    assert.ok(storage.objetos.has('paquetes/ciudad/salto.aaaaaaaaaaaa.pmtiles'));
  }));

test('el catálogo no toca lo que hay en zonas/: los paquetes de zona no son suyos y nunca los lista ni los borra', () =>
  conTmp(async (tmp) => {
    const archivoDeZona = `zonas/${'0123456789abcdef'.repeat(2)}.pmtiles`;
    const storage = bucketFalso({ previo: { [archivoDeZona]: Buffer.from('zona') }, fechas: { [archivoDeZona]: '2026-01-01T00:00:00Z' } });
    const pedidos = [];
    const listarOriginal = storage.listar;
    storage.listar = async (prefijo) => {
      pedidos.push(prefijo);
      return listarOriginal(prefijo);
    };
    const { catalogo, borrados } = await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ahora: '2026-10-21T12:00:00Z' }));
    assert.deepEqual(pedidos, ['paquetes/ciudad', 'paquetes/departamento', 'paquetes/uruguay'], 'solo lista los paquetes del catálogo');
    assert.deepEqual(borrados, []);
    assert.ok(storage.objetos.has(archivoDeZona), 'aunque sea viejo (de enero) y ningún catálogo lo nombre');
    assert.ok(!JSON.stringify(catalogo).includes('zonas/'), 'y el catálogo público no lo menciona');
  }));

test('una ciudad que cambia de nombre cambia de paquete: el nuevo reemplaza al viejo (el mismo ámbito no va en dos) y el viejo se retira', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    const archivoViejo = v1.paquetes[0].partes[0].archivo;

    const { catalogo: v2 } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        ciudades: [{ ...MONTEVIDEO, slug: 'montevideo-capital', nombre: 'Montevideo Capital' }],
        ahora: '2026-10-08T12:00:00Z',
      }),
    );
    assert.deepEqual(v2.paquetes.map((p) => p.id), ['ciudad-montevideo-capital'], 'un solo paquete para ese ámbito');
    assert.equal(v2.paquetes[0].ambito_id, AMBITO);
    assert.notEqual(v2.paquetes[0].partes[0].archivo, archivoViejo, 'el archivo lleva el slug nuevo');
    assert.deepEqual(v2.retirados, [{ archivo: archivoViejo, desde: '2026-10-08T12:00:00Z' }], 'el archivo viejo queda retirado, con su gracia');
    assert.deepEqual(validar(v2), []);
  }));

test('una ciudad ya publicada que perdió su rectángulo o se dio de baja se conserva y se avisa: retirar un mapa es una decisión', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp));

    const mensajes = [];
    const { catalogo, borrados } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        ciudades: [],
        ciudadesEnBase: [{ id: AMBITO, nombre: 'Montevideo', bbox_oeste: null, bbox_sur: null, bbox_este: null, bbox_norte: null }],
        ahora: '2026-10-08T12:00:00Z',
        log: (m) => mensajes.push(m),
      }),
    );
    assert.deepEqual(catalogo.paquetes.map((p) => p.id), ['ciudad-montevideo'], 'el paquete sigue');
    assert.deepEqual(borrados, []);
    assert.ok(mensajes.some((m) => m.startsWith('aviso: ciudad-montevideo sigue en el catálogo') && m.includes('ya no tiene rectángulo')), mensajes.join('\n'));

    const otros = [];
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [], ciudadesEnBase: [], ahora: '2026-10-09T12:00:00Z', log: (m) => otros.push(m) }));
    assert.ok(otros.some((m) => m.includes('ya no está en public.ciudad o está dada de baja')), otros.join('\n'));
  }));

const SIN_RECTANGULO = [{ id: AMBITO, nombre: 'Montevideo', bbox_oeste: null, bbox_sur: null, bbox_este: null, bbox_norte: null }];

test('--quitar saca una ciudad del catálogo a propósito: sus archivos quedan con su gracia de 7 días y no se avisa más', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    const archivo = v1.paquetes[0].partes[0].archivo;

    const mensajes = [];
    const { catalogo: v2, borrados } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        ciudades: [],
        ciudadesEnBase: SIN_RECTANGULO,
        quitarIds: ['ciudad-montevideo'],
        ahora: '2026-10-08T12:00:00Z',
        log: (m) => mensajes.push(m),
      }),
    );
    assert.deepEqual(v2.paquetes, [], 'el paquete ya no está en el catálogo');
    assert.deepEqual(v2.retirados, [{ archivo, desde: '2026-10-08T12:00:00Z' }], 'el archivo queda retirado, con su gracia');
    assert.deepEqual(borrados, []);
    assert.ok(storage.objetos.has(archivo), 'el archivo sigue en el bucket: los teléfonos que ya tenían el catálogo viejo lo pueden bajar');
    assert.deepEqual(validar(v2), []);
    assert.ok(mensajes.some((m) => m.startsWith('ciudad-montevideo: se saca del catálogo a pedido')), mensajes.join('\n'));
    assert.ok(!mensajes.some((m) => m.startsWith('aviso:')), `lo que se saca a propósito no se avisa:\n${mensajes.join('\n')}`);

    // A los 7 días, la corrida siguiente borra el archivo.
    const { borrados: despues } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, { ciudades: [], ciudadesEnBase: SIN_RECTANGULO, ahora: '2026-10-16T12:00:00Z' }),
    );
    assert.deepEqual(despues, [archivo]);
    assert.ok(!storage.objetos.has(archivo));
  }));

test('--quitar de un paquete que el catálogo no tiene, o de una ciudad que se sigue publicando, se rechaza antes de subir nada', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    const subidas = storage.subidas.length;
    const antes = storage.objetos.get(RUTA_CATALOGO).toString();

    await assert.rejects(
      publicarCiudades(opciones(storage, recorteFalso(), tmp, { quitarIds: ['ciudad-salto'] })),
      /no tiene un paquete de ciudad «ciudad-salto» \(los que tiene: ciudad-montevideo\)\. No se subió nada/,
    );
    await assert.rejects(
      publicarCiudades(opciones(storage, recorteFalso(), tmp, { quitarIds: ['ciudad-montevideo'] })),
      /ciudad-montevideo se sigue publicando: su ciudad tiene rectángulo en public\.ciudad.*No se subió nada/,
    );
    assert.equal(storage.subidas.length, subidas, 'no se subió ni un archivo');
    assert.equal(storage.objetos.get(RUTA_CATALOGO).toString(), antes, 'el catálogo quedó como estaba');
  }));

test('--quitar saca a una sola ciudad y deja a las demás; si se quita en el mismo pedido que se renombra otra, valen las dos cosas', () =>
  conTmp(async (tmp) => {
    const salto = { slug: 'salto', nombre: 'Salto', ciudad_id: '09990000-0000-7000-8003-000000000009', bbox: [-58.1, -31.5, -57.9, -31.3] };
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [MONTEVIDEO, salto] }));
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, { ciudades: [salto], quitarIds: ['ciudad-montevideo'], ahora: '2026-10-08T12:00:00Z' }),
    );
    assert.deepEqual(catalogo.paquetes.map((p) => p.id), ['ciudad-salto']);
    assert.equal(catalogo.retirados.length, 1, 'solo los archivos de la ciudad que se quitó');
    assert.match(catalogo.retirados[0].archivo, /ciudad-montevideo|montevideo/);
  }));

for (const [que, args, mensaje] of [
  ['sin --solo ciudades', ['publicar', '--solo', 'estilo', '--quitar', 'ciudad-montevideo'], /--quitar .* va con --solo ciudades/],
  ['con --solo zonas', ['publicar', '--solo', 'zonas', '--quitar', 'ciudad-montevideo'], /--quitar .* va con --solo ciudades/],
  ['junto con --ciudad', ['publicar', '--solo', 'ciudades', '--ciudad', 'salto', '--quitar', 'ciudad-montevideo'], /--quitar no se combina con --ciudad/],
]) {
  test(`el CLI rechaza --quitar ${que}, sin conectarse a nada`, async () => {
    const cli = fileURLToPath(new URL('../src/cli.mjs', import.meta.url));
    const { codigo, salida } = await new Promise((resolver) => {
      execFile(process.execPath, [cli, ...args], { env: { ...process.env, SUPABASE_URL: 'http://127.0.0.1:9', SUPABASE_SERVICE_ROLE_KEY: 'x' }, timeout: 20_000 }, (error, stdout, stderr) => {
        resolver({ codigo: error ? (error.code ?? 1) : 0, salida: `${stdout}\n${stderr}` });
      });
    });
    assert.equal(codigo, 1, salida);
    assert.match(salida, mensaje);
  });
}

test('publica el estilo con sus glyphs y sprites, cada uno con su tipo de contenido', () =>
  conTmp(async () => {
    const storage = bucketFalso();
    const { version } = await publicarEstilo({ storage, estilo: estiloDePrueba(), raizAssets: RAIZ_ASSETS });
    const porRuta = new Map(storage.subidas.map((s) => [s.ruta, s]));

    assert.equal(version, sha(storage.objetos.get(RUTA_ESTILO)), 'la versión es el SHA-256 del estilo subido');
    assert.equal(version, versionDeEstilo(serializarEstilo(estiloDePrueba())), 'y se puede calcular sin subir (simulacro)');

    assert.equal(porRuta.get('estilo/glyphs/NotoSans-Regular/0-255.pbf').contentType, 'application/x-protobuf');
    assert.equal(porRuta.get('estilo/glyphs/OFL.txt').contentType, 'text/plain');
    assert.equal(porRuta.get('estilo/sprites/grayscale.json').contentType, 'application/json');
    assert.equal(porRuta.get('estilo/sprites/grayscale@2x.png').contentType, 'image/png');
    assert.equal(porRuta.get(RUTA_ESTILO).cacheControl, 'public, max-age=60');
    assert.equal(storage.subidas.at(-1).ruta, RUTA_ESTILO, 'el estilo va después de sus glyphs y sprites');
    assert.equal(JSON.parse(storage.objetos.get(RUTA_ESTILO)).name, 'Colportores');
  }));

test('listarArchivos devuelve rutas con barras, ordenadas', async () => {
  const raiz = join(RAIZ_ASSETS, 'sprites');
  const archivos = await listarArchivos(raiz, 'estilo/sprites');
  assert.deepEqual(
    archivos.map((a) => a.ruta),
    ['estilo/sprites/grayscale.json', 'estilo/sprites/grayscale.png', 'estilo/sprites/grayscale@2x.json', 'estilo/sprites/grayscale@2x.png'],
  );
});

// ---- Más de un país en el catálogo (backend-supabase#217) ----

const SAN_JOSE_UY = '09990000-0000-7000-8003-0000000000a1';
const SAN_JOSE_AR = '09990000-0000-7000-8003-0000000000a2';
const SAN_JOSE_AR_PUBLICABLE = { slug: 'san-jose', nombre: 'San José', ciudad_id: SAN_JOSE_AR, bbox: [-60.1, -31.5, -59.9, -31.3] };
const fila = (id, nombre) => ({ id, nombre, bbox_oeste: -1, bbox_sur: -1, bbox_este: 1, bbox_norte: 1 });

test('el catálogo con ciudades de dos países conserva cada ambito_id, y publicar las de un país no avisa de las del otro', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const salto = { slug: 'salto', nombre: 'Salto', ciudad_id: '09990000-0000-7000-8003-000000000009', bbox: [-58.1, -31.5, -57.9, -31.3] };
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [MONTEVIDEO, salto] }));

    const mensajes = [];
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        ciudades: [SAN_JOSE_AR_PUBLICABLE],
        // public.ciudad entera: las de Uruguay (ya publicadas) y la de Argentina.
        ciudadesEnBase: [fila(AMBITO, 'Montevideo'), fila(salto.ciudad_id, 'Salto'), fila(SAN_JOSE_AR, 'San José')],
        ahora: '2026-10-08T12:00:00Z',
        log: (m) => mensajes.push(m),
      }),
    );
    assert.deepEqual(catalogo.paquetes.map((p) => [p.id, p.ambito_id]), [
      ['ciudad-montevideo', AMBITO],
      ['ciudad-salto', salto.ciudad_id],
      ['ciudad-san-jose', SAN_JOSE_AR],
    ]);
    assert.deepEqual(mensajes.filter((m) => m.startsWith('aviso:')), [], 'las de Uruguay siguen vivas en public.ciudad: nada que avisar');
  }));

test('dos ciudades vivas de países distintos con el mismo nombre no se pisan: el publicador corta antes de subir nada', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const sanJoseUy = { slug: 'san-jose', nombre: 'San José', ciudad_id: SAN_JOSE_UY, bbox: [-57.1, -34.4, -56.9, -34.2] };
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [sanJoseUy] }));
    const antes = new Map(storage.objetos);
    const subidasAntes = storage.subidas.length;

    const base = [fila(SAN_JOSE_UY, 'San José'), fila(SAN_JOSE_AR, 'San José')];
    for (const parcial of [false, true]) {
      await assert.rejects(
        publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [SAN_JOSE_AR_PUBLICABLE], ciudadesEnBase: base, avisar: !parcial })),
        (error) => {
          assert.match(error.message, new RegExp(`«ciudad-san-jose».*${SAN_JOSE_UY}.*sigue viva.*${SAN_JOSE_AR}.*«San José».*mismo paquete.*Cambiá el nombre de una de las dos.*No se subió nada\\.$`));
          return true;
        },
        parcial ? 'también con --ciudad (corrida parcial)' : 'corrida completa',
      );
    }
    assert.equal(storage.subidas.length, subidasAntes, 'ni un archivo ni el catálogo');
    assert.deepEqual([...storage.objetos.keys()], [...antes.keys()]);
    assert.equal(storage.objetos.get(RUTA_CATALOGO).toString(), antes.get(RUTA_CATALOGO).toString(), 'el paquete de Uruguay sigue intacto');
  }));

test('si la dueña del paquete ya no está viva, el mismo nombre de otro país no es un choque: reemplaza al paquete, como un renombre', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    const sanJoseUy = { slug: 'san-jose', nombre: 'San José', ciudad_id: SAN_JOSE_UY, bbox: [-57.1, -34.4, -56.9, -34.2] };
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [sanJoseUy] }));
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, { ciudades: [SAN_JOSE_AR_PUBLICABLE], ciudadesEnBase: [fila(SAN_JOSE_AR, 'San José')], ahora: '2026-10-08T12:00:00Z' }),
    );
    assert.deepEqual(catalogo.paquetes.map((p) => [p.id, p.ambito_id]), [['ciudad-san-jose', SAN_JOSE_AR]]);
  }));

test('republicar la propia ciudad (mismo id, mismo slug) no es un choque aunque haya otra homónima en otro país', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [SAN_JOSE_AR_PUBLICABLE] }));
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        ciudades: [SAN_JOSE_AR_PUBLICABLE],
        ciudadesEnBase: [fila(SAN_JOSE_UY, 'San José'), fila(SAN_JOSE_AR, 'San José')],
        ahora: '2026-10-08T12:00:00Z',
      }),
    );
    assert.deepEqual(catalogo.paquetes.map((p) => [p.id, p.ambito_id]), [['ciudad-san-jose', SAN_JOSE_AR]]);
  }));

// ---- El CLI y --pais ----

const CLI = fileURLToPath(new URL('../src/cli.mjs', import.meta.url));
const correrCli = (args, env = {}) =>
  new Promise((resolver) => {
    execFile(process.execPath, [CLI, ...args], { env: { ...process.env, SUPABASE_URL: 'http://127.0.0.1:9', SUPABASE_SERVICE_ROLE_KEY: 'x', ...env }, timeout: 30_000 }, (error, stdout, stderr) => {
      resolver({ codigo: error ? (error.code ?? 1) : 0, salida: `${stdout}\n${stderr}` });
    });
  });

for (const valor of ['A', 'ARG', '1R', '']) {
  test(`el CLI rechaza --pais ${JSON.stringify(valor)} nombrando el valor, antes de leer la base (no hay nada escuchando en la URL)`, async () => {
    const { codigo, salida } = await correrCli(['publicar', '--solo', 'ciudades', '--dry-run', '--pais', valor]);
    assert.equal(codigo, 1, salida);
    assert.ok(salida.includes(`llegó ${JSON.stringify(valor)}`), salida);
    assert.match(salida, /--pais tiene que ser un código de país de dos letras/);
    assert.doesNotMatch(salida, /ECONNREFUSED|public\.ciudad falló/, 'no llegó a conectarse');
  });
}

test('el CLI rechaza un --pais inválido aunque falten las variables de entorno (se valida primero)', async () => {
  const { codigo, salida } = await correrCli(['publicar', '--pais', 'ARG'], { SUPABASE_URL: '', SUPABASE_SERVICE_ROLE_KEY: '' });
  assert.equal(codigo, 1, salida);
  assert.match(salida, /llegó "ARG"/);
});

for (const solo of ['departamentos', 'uruguay']) {
  test(`el CLI rechaza --pais AR con --solo ${solo} (son del catálogo de Uruguay), sin conectarse a nada`, async () => {
    const { codigo, salida } = await correrCli(['publicar', '--solo', solo, '--dry-run', '--pais', 'ar']);
    assert.equal(codigo, 1, salida);
    assert.match(salida, new RegExp(`--pais AR no va con --solo ${solo}.*solo de UY`));
    assert.doesNotMatch(salida, /ECONNREFUSED/);
  });
}

/**
 * Un PostgREST de mentira que anota qué se pidió: contesta `ciudades(url)` para public.ciudad (por defecto, una
 * lista vacía) y [] para lo demás. El bucket tiene `catalogo` (o nada).
 */
async function servidorVacio({ ciudades = () => [], catalogo } = {}) {
  const pedidos = [];
  const servidor = createServer((req, res) => {
    pedidos.push(req.url);
    if (req.url.startsWith('/rest/v1/')) {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(req.url.startsWith('/rest/v1/ciudad?') ? ciudades(new URL(req.url, 'http://x').searchParams) : []));
    } else if (req.method === 'POST' && req.url.startsWith('/storage/v1/object/list/')) {
      // El listado del bucket: el catálogo con el eTag (MD5) de lo que sirve el GET de abajo, o nada (#271).
      const etag = catalogo && createHash('md5').update(JSON.stringify(catalogo)).digest('hex');
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(catalogo ? [{ id: 'cat', name: 'catalogo.json', metadata: { eTag: `"${etag}"` } }] : []));
    } else if (catalogo && req.url.includes('catalogo.json')) {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify(catalogo));
    } else {
      res.writeHead(404, { 'content-type': 'application/json' });
      res.end('{"error":"not_found"}');
    }
  });
  await new Promise((resolver) => servidor.listen(0, '127.0.0.1', resolver));
  return { url: `http://127.0.0.1:${servidor.address().port}`, pedidos, cerrar: () => servidor.close() };
}

test('el CLI con --pais AR pide a la base las ciudades de AR (y las de todos los países para avisar) y dice el país si no hay ninguna', async () => {
  const servidor = await servidorVacio();
  try {
    const { codigo, salida } = await correrCli(['publicar', '--solo', 'todo', '--dry-run', '--pais', 'ar'], { SUPABASE_URL: servidor.url });
    assert.equal(codigo, 0, salida);
    const ciudades = servidor.pedidos.filter((p) => p.startsWith('/rest/v1/ciudad?')).map((p) => new URL(p, 'http://x').searchParams);
    assert.equal(ciudades.length, 2);
    assert.equal(ciudades[0].get('pais.iso_code'), 'eq.AR');
    assert.equal(ciudades[1].get('pais.iso_code'), null, 'la segunda mira todos los países');
    assert.match(salida, /no hay ciudades de AR en public\.ciudad/);
    assert.doesNotMatch(salida, /no hay ciudades con rectángulo/);
  } finally {
    servidor.cerrar();
  }
});

test('el CLI sin --pais sigue pidiendo las ciudades de UY, como antes', async () => {
  const servidor = await servidorVacio();
  try {
    const { codigo, salida } = await correrCli(['publicar', '--solo', 'todo', '--dry-run'], { SUPABASE_URL: servidor.url });
    assert.equal(codigo, 0, salida);
    const primera = servidor.pedidos.find((p) => p.startsWith('/rest/v1/ciudad?'));
    assert.equal(new URL(primera, 'http://x').searchParams.get('pais.iso_code'), 'eq.UY');
    assert.match(salida, /no hay ciudades de UY en public\.ciudad/);
  } finally {
    servidor.cerrar();
  }
});

test('el CLI con --pais y --solo zonas lo avisa: el país solo elige ciudades', async () => {
  const servidor = await servidorVacio();
  try {
    const { codigo, salida } = await correrCli(['publicar', '--solo', 'zonas', '--dry-run', '--pais', 'AR'], { SUPABASE_URL: servidor.url });
    assert.equal(codigo, 0, salida);
    assert.match(salida, /aviso: --pais AR no cambia nada con --solo zonas/);
    assert.ok(!servidor.pedidos.some((p) => p.startsWith('/rest/v1/ciudad')), 'no lee ciudades');
  } finally {
    servidor.cerrar();
  }
});

const PAQUETE_DE_MONTEVIDEO = {
  id: 'ciudad-montevideo',
  nivel: 'ciudad',
  ambito_id: AMBITO,
  nombre: 'Montevideo',
  zoom_min: 0,
  zoom_max: 15,
  tamano_bytes: 5,
  version: 'a'.repeat(64),
  partes: [{ archivo: 'paquetes/ciudad/montevideo.aaaaaaaaaaaa.pmtiles', tamano_bytes: 5, sha256: 'a'.repeat(64) }],
  fuente_build: '20261001',
  actualizado_en: '2026-10-01T00:00:00Z',
};
const CATALOGO_CON_MONTEVIDEO = {
  version: 1,
  generado_en: '2026-10-01T00:00:00Z',
  estilo: { url: RUTA_ESTILO, fuente_de_tiles: 'protomaps' },
  paquetes: [PAQUETE_DE_MONTEVIDEO],
};

test('el CLI con --pais AR no avisa que el mapa de Montevideo sobra: mira public.ciudad entera, no solo el país elegido', async () => {
  const servidor = await servidorVacio({
    catalogo: CATALOGO_CON_MONTEVIDEO,
    ciudades: (q) => (q.get('pais.iso_code') === null ? [fila(AMBITO, 'Montevideo')] : []),
  });
  try {
    const { codigo, salida } = await correrCli(['publicar', '--solo', 'todo', '--dry-run', '--pais', 'AR'], { SUPABASE_URL: servidor.url });
    assert.equal(codigo, 0, salida);
    assert.match(salida, /no hay ciudades de AR en public\.ciudad/);
    assert.doesNotMatch(salida, /aviso: ciudad-montevideo/);
  } finally {
    servidor.cerrar();
  }
});

test('el CLI avisa del paquete cuya ciudad ya no está en public.ciudad en ningún país', async () => {
  const servidor = await servidorVacio({ catalogo: CATALOGO_CON_MONTEVIDEO });
  try {
    const { codigo, salida } = await correrCli(['publicar', '--solo', 'todo', '--dry-run', '--pais', 'AR'], { SUPABASE_URL: servidor.url });
    assert.equal(codigo, 0, salida);
    assert.match(salida, /aviso: ciudad-montevideo sigue en el catálogo.*ya no está en public\.ciudad/);
  } finally {
    servidor.cerrar();
  }
});

test('una corrida parcial (avisar: false) no da los avisos de la completa', () =>
  conTmp(async (tmp) => {
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp));
    const mensajes = [];
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [], ciudadesEnBase: [], avisar: false, ahora: '2026-10-08T12:00:00Z', log: (m) => mensajes.push(m) }));
    assert.deepEqual(mensajes.filter((m) => m.startsWith('aviso:')), []);
  }));

test('un renombre no es un choque: la ciudad que cambió de nombre se publica en la misma corrida y otra toma su nombre viejo', () =>
  conTmp(async (tmp) => {
    const A = '09990000-0000-7000-8003-0000000000b1';
    const C = '09990000-0000-7000-8003-0000000000b2';
    const storage = bucketFalso();
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [{ slug: 'rivera', nombre: 'Rivera', ciudad_id: A, bbox: [-55.6, -31.0, -55.4, -30.8] }] }));
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        // A pasó a llamarse «Tranqueras» y se creó C «Rivera».
        ciudades: [
          { slug: 'rivera', nombre: 'Rivera', ciudad_id: C, bbox: [-55.7, -31.1, -55.3, -30.7] },
          { slug: 'tranqueras', nombre: 'Tranqueras', ciudad_id: A, bbox: [-55.6, -31.0, -55.4, -30.8] },
        ],
        ciudadesEnBase: [fila(A, 'Tranqueras'), fila(C, 'Rivera')],
        ahora: '2026-10-08T12:00:00Z',
      }),
    );
    assert.deepEqual(catalogo.paquetes.map((p) => [p.id, p.ambito_id]).sort(), [['ciudad-rivera', C], ['ciudad-tranqueras', A]]);
  }));

test('dos ciudades del mismo nombre en distintos departamentos se publican las dos; la que ya estaba pasa a su paquete con departamento y el viejo se retira (#259)', () =>
  conTmp(async (tmp) => {
    const CANELONES = '09990000-0000-7000-8003-0000000000c1';
    const COLONIA = '09990000-0000-7000-8003-0000000000c2';
    const laPaz = (id, departamento, bbox) => ({
      id,
      nombre: 'La Paz',
      departamento,
      bbox_oeste: bbox[0],
      bbox_sur: bbox[1],
      bbox_este: bbox[2],
      bbox_norte: bbox[3],
    });
    const canelones = laPaz(CANELONES, 'Canelones', [-56.25, -34.78, -56.2, -34.74]);
    const colonia = laPaz(COLONIA, 'Colonia', [-57.35, -34.37, -57.31, -34.33]);
    const storage = bucketFalso();
    // Primero solo La Paz de Canelones tiene rectángulo: su paquete es el de siempre, sin departamento.
    const { publicables: antes } = ciudadesPublicables([canelones, { ...colonia, bbox_oeste: null }]);
    const { catalogo: v1 } = await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: antes }));
    assert.deepEqual(v1.paquetes.map((p) => p.id), ['ciudad-la-paz']);
    const archivoViejo = v1.paquetes[0].partes[0].archivo;

    // La de Colonia carga su rectángulo: antes el publicador se frenaba con «mismo paquete», ahora publica las dos.
    const { publicables: despues } = ciudadesPublicables([canelones, colonia]);
    const { catalogo: v2 } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, { ciudades: despues, ciudadesEnBase: [canelones, colonia], ahora: '2026-10-08T12:00:00Z' }),
    );
    assert.deepEqual(v2.paquetes.map((p) => [p.id, p.ambito_id, p.nombre]).sort(), [
      ['ciudad-la-paz-canelones', CANELONES, 'La Paz'],
      ['ciudad-la-paz-colonia', COLONIA, 'La Paz'],
    ]);
    assert.deepEqual(v2.retirados, [{ archivo: archivoViejo, desde: '2026-10-08T12:00:00Z' }], 'el archivo viejo queda retirado, con su gracia');
    assert.deepEqual(validar(v2), []);
  }));

test('dos ciudades que se intercambian los nombres tampoco chocan: los dos paquetes pasan a su ambito_id nuevo', () =>
  conTmp(async (tmp) => {
    const A = '09990000-0000-7000-8003-0000000000b3';
    const B = '09990000-0000-7000-8003-0000000000b4';
    const storage = bucketFalso();
    const de = (slug, nombre, id) => ({ slug, nombre, ciudad_id: id, bbox: [-57.1, -34.4, -56.9, -34.2] });
    await publicarCiudades(opciones(storage, recorteFalso(), tmp, { ciudades: [de('san-jose', 'San José', A), de('libertad', 'Libertad', B)] }));
    const { catalogo } = await publicarCiudades(
      opciones(storage, recorteFalso(), tmp, {
        ciudades: [de('san-jose', 'San José', B), de('libertad', 'Libertad', A)],
        ciudadesEnBase: [fila(A, 'Libertad'), fila(B, 'San José')],
        ahora: '2026-10-08T12:00:00Z',
      }),
    );
    assert.deepEqual(catalogo.paquetes.map((p) => [p.id, p.ambito_id]).sort(), [['ciudad-libertad', A], ['ciudad-san-jose', B]]);
  }));

/**
 * El Storage de Supabase detrás de su CDN, para `clienteStorage` (#271): guarda los objetos con su eTag (MD5) y su
 * Cache-Control, y el CDN contesta los GET y HEAD (también los autenticados) con la copia que guardó hasta que vence su
 * `max-age`, aunque el pedido diga `no-cache`. El listado (POST) va a la base: siempre dice la verdad. El reloj lo
 * mueve `esperar`, que es lo que el cliente usa para esperar.
 */
function storageConCdn() {
  const objetos = new Map();
  const cdn = new Map();
  const estado = { reloj: 0, objetos };
  const ruta = (url, raiz) => decodeURIComponent(url.slice(url.indexOf(raiz) + raiz.length));
  const maxAge = (cacheControl) => Number(/max-age=(\d+)/.exec(cacheControl ?? '')?.[1] ?? 60) * 1000;
  const respuestaDe = (copia, metodo) =>
    copia.status === 200
      ? new Response(metodo === 'HEAD' ? null : copia.bytes, { status: 200, headers: { etag: `"${copia.etag}"` } })
      : new Response(metodo === 'HEAD' ? null : JSON.stringify({ error: 'not_found' }), { status: 400 });
  const fetchFn = async (url, { method, headers = {}, body } = {}) => {
    if (method === 'POST' && url.includes('/object/list/mapas')) {
      const { prefix, search = '' } = JSON.parse(body);
      const hijos = [...objetos.entries()]
        .filter(([r]) => (prefix ? r.startsWith(`${prefix}/`) : true) && !r.slice(prefix ? prefix.length + 1 : 0).includes('/'))
        .map(([r, o]) => ({ id: `id-${r}`, name: r.slice(prefix ? prefix.length + 1 : 0), updated_at: o.subido, metadata: { eTag: `"${o.etag}"` } }))
        .filter((o) => o.name.startsWith(search));
      return new Response(JSON.stringify(hijos), { status: 200 });
    }
    if (method === 'POST') {
      const r = ruta(url, '/object/mapas/');
      const bytes = Buffer.from(body);
      objetos.set(r, { bytes, etag: createHash('md5').update(bytes).digest('hex'), maxAge: maxAge(headers['cache-control']), subido: new Date(estado.reloj).toISOString() });
      return new Response('{}', { status: 200 });
    }
    if (method === 'DELETE') {
      for (const r of JSON.parse(body).prefixes) objetos.delete(r);
      return new Response('[]', { status: 200 });
    }
    // GET y HEAD por el endpoint autenticado: pasan por el CDN.
    const r = ruta(url, '/object/authenticated/mapas/');
    const clave = `${method} ${r}`;
    const guardada = cdn.get(clave);
    if (guardada && estado.reloj < guardada.hasta) return respuestaDe(guardada, method);
    const o = objetos.get(r);
    const copia = o ? { status: 200, bytes: o.bytes, etag: o.etag } : { status: 400 };
    cdn.set(clave, { ...copia, hasta: estado.reloj + (o?.maxAge ?? 60_000) });
    return respuestaDe(copia, method);
  };
  return { estado, fetchFn, esperar: async (ms) => (estado.reloj += ms) };
}

const MALDONADO = { slug: 'maldonado', nombre: 'Maldonado', ciudad_id: '09990000-0000-7000-8003-000000000002', bbox: [-55.0, -34.95, -54.9, -34.88] };
const SALTO = { slug: 'salto', nombre: 'Salto', ciudad_id: '09990000-0000-7000-8003-000000000003', bbox: [-58.0, -31.42, -57.9, -31.35] };
const catalogoDelBucket = (estado) => JSON.parse(estado.objetos.get(RUTA_CATALOGO).bytes.toString());

test('#271: dos publicar --ciudad seguidos (menos de 60 s) dejan las dos ciudades en el catálogo, aunque el CDN tenga el viejo', () =>
  conTmp(async (tmp) => {
    const { estado, fetchFn, esperar } = storageConCdn();
    const storage = clienteStorage({ url: 'https://proyecto.supabase.co', clave: 'CLAVE', fetchFn, esperaMs: 0, esperar });
    const publicar = (ciudad, ahora) =>
      publicarCiudades({ ...opciones(storage, recorteFalso(), tmp), ciudades: [ciudad], ahora, avisar: false });

    await publicar(MONTEVIDEO, '2026-11-11T09:00:00Z');
    estado.reloj += 3_600_000; // una hora después: el CDN ya no tiene nada vigente
    await publicar(MALDONADO, '2026-11-11T10:00:00Z'); // lee el catálogo con Montevideo y el CDN lo guarda 60 s
    const conMaldonado = catalogoDelBucket(estado).paquetes.map((p) => p.id);
    assert.deepEqual(conMaldonado, ['ciudad-maldonado', 'ciudad-montevideo']);

    const antes = estado.reloj;
    estado.reloj += 5_000; // la segunda corrida, a los pocos segundos
    const { catalogo } = await publicar(SALTO, '2026-11-11T10:00:05Z');

    assert.deepEqual(catalogo.paquetes.map((p) => p.id), ['ciudad-maldonado', 'ciudad-montevideo', 'ciudad-salto']);
    assert.deepEqual(catalogoDelBucket(estado).paquetes.map((p) => p.id), ['ciudad-maldonado', 'ciudad-montevideo', 'ciudad-salto']);
    assert.deepEqual(catalogoDelBucket(estado).retirados, [], 'nada salió del catálogo');
    assert.ok(estado.reloj - antes >= 60_000, 'esperó a que el CDN soltara el catálogo viejo');
  }));

test('#271: si el CDN no suelta el catálogo viejo, la segunda corrida falla antes de subir nada y el catálogo sigue con la primera ciudad', () =>
  conTmp(async (tmp) => {
    const { estado, fetchFn, esperar } = storageConCdn();
    const storage = clienteStorage({ url: 'https://proyecto.supabase.co', clave: 'CLAVE', fetchFn, esperaMs: 0, esperar });
    const publicar = (ciudad, ahora, cliente = storage) =>
      publicarCiudades({ ...opciones(cliente, recorteFalso(), tmp), ciudades: [ciudad], ahora, avisar: false });
    await publicar(MONTEVIDEO, '2026-11-11T09:00:00Z');
    estado.reloj += 3_600_000;
    await publicar(MALDONADO, '2026-11-11T10:00:00Z');
    const guardados = [...estado.objetos.keys()];

    // Un CDN que no vence en el tiempo que espera el cliente: una sola lectura, sin esperar.
    const impaciente = clienteStorage({ url: 'https://proyecto.supabase.co', clave: 'CLAVE', fetchFn, esperaMs: 0, esperar, intentosVigente: 1 });
    await assert.rejects(publicar(SALTO, '2026-11-11T10:00:05Z', impaciente), /copia vigente de catalogo\.json/);
    assert.deepEqual([...estado.objetos.keys()], guardados, 'no subió el paquete de Salto ni un catálogo sin Maldonado');
    assert.deepEqual(catalogoDelBucket(estado).paquetes.map((p) => p.id), ['ciudad-maldonado', 'ciudad-montevideo']);
  }));
