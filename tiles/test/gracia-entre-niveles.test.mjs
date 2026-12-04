// La gracia de 7 días de `retirados` entre niveles (revisión del PR #319): el catálogo es uno solo y su
// `retirados` mezcla ciudades, departamentos y todo Uruguay. Publicar un nivel no le puede sacar a otro la fecha
// de retiro (si no, la corrida siguiente de ese nivel lo juzga por su fecha de subida y lo borra en el acto),
// ni borrar archivos de otro nivel.
import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { RUTA_CATALOGO, publicarAmplios, publicarCiudades } from '../src/publicar.mjs';

const ESTILO_V = 'e'.repeat(64);
const MONTEVIDEO = { slug: 'montevideo', nombre: 'Montevideo', ciudad_id: '09990000-0000-7000-8003-000000000001', bbox: [-56.433, -34.945, -55.948, -34.701] };
const URUGUAY = { slug: 'uruguay', ambito_id: null, nombre: 'Uruguay', bbox: [-58.49, -35.78, -53.07, -30.08] };
const SALTO = { slug: 'salto', ambito_id: 'salto', nombre: 'Salto', bbox: [-58.08, -31.87, -56.01, -30.74] };

/** Storage de mentira que, como el real, anota cuándo se subió cada objeto (con `reloj`, que el test mueve). */
function bucketFalso() {
  const objetos = new Map();
  const fechas = new Map();
  const storage = {
    objetos,
    reloj: '2026-10-01T00:00:00Z',
    async subir(ruta, contenido) {
      objetos.set(ruta, Buffer.from(contenido));
      fechas.set(ruta, storage.reloj);
    },
    async bajarJson(ruta) {
      return objetos.has(ruta) ? JSON.parse(objetos.get(ruta).toString()) : null;
    },
    async existe(ruta) {
      return objetos.has(ruta);
    },
    async listar(prefijo) {
      return [...objetos.keys()].filter((r) => r.startsWith(`${prefijo}/`)).map((ruta) => ({ ruta, actualizado_en: fechas.get(ruta) }));
    },
    async borrar(rutas) {
      for (const r of rutas) {
        objetos.delete(r);
        fechas.delete(r);
      }
    },
  };
  return storage;
}

/** Un recorte cuyo contenido depende de `semilla`: otra semilla es otro mapa (otro SHA-256). */
const recorte = (semilla) => async ({ bbox, zoomMax, destino }) => {
  await writeFile(destino, Buffer.alloc(1000, `${semilla}${zoomMax}${bbox.join()}`));
  return 1000;
};

async function escenario(fn) {
  const tmp = await mkdtemp(join(tmpdir(), 'gracia-test-'));
  try {
    const storage = bucketFalso();
    const correr = async ({ nivel, semilla = 'a', ahora }) => {
      storage.reloj = ahora;
      const comun = { storage, extraer: recorte(semilla), tmp, build: '20261129', ahora, estiloVersion: ESTILO_V, limites: { maxBytes: 50_000 } };
      if (nivel === 'ciudad') return publicarCiudades({ ...comun, ciudades: [MONTEVIDEO] });
      return publicarAmplios({ ...comun, nivel, ambitos: [nivel === 'uruguay' ? URUGUAY : SALTO] });
    };
    const catalogo = () => storage.bajarJson(RUTA_CATALOGO);
    const archivoDe = async (id) => (await catalogo()).paquetes.find((p) => p.id === id).partes[0].archivo;
    return await fn({ storage, correr, catalogo, archivoDe });
  } finally {
    await rm(tmp, { recursive: true, force: true });
  }
}

test('uruguay v2 → ciudades sin cambios → uruguay sin cambios: el Uruguay viejo conserva su gracia de 7 días', () =>
  escenario(async ({ storage, correr, catalogo, archivoDe }) => {
    await correr({ nivel: 'uruguay', semilla: 'u1', ahora: '2026-10-01T00:00:00Z' });
    await correr({ nivel: 'ciudad', ahora: '2026-10-01T00:00:00Z' });
    const viejo = await archivoDe('uruguay-uruguay');

    await correr({ nivel: 'uruguay', semilla: 'u2', ahora: '2026-10-20T00:00:00Z' });
    assert.deepEqual((await catalogo()).retirados, [{ archivo: viejo, desde: '2026-10-20T00:00:00Z' }]);

    const { borrados: deCiudades } = await correr({ nivel: 'ciudad', ahora: '2026-10-21T00:00:00Z' });
    assert.deepEqual(deCiudades, []);
    assert.deepEqual((await catalogo()).retirados, [{ archivo: viejo, desde: '2026-10-20T00:00:00Z' }], 'las ciudades no le sacan la fecha');

    const { borrados } = await correr({ nivel: 'uruguay', semilla: 'u2', ahora: '2026-10-22T00:00:00Z' });
    assert.deepEqual(borrados, [], 'a los 2 días de retirado no se borra');
    assert.ok(storage.objetos.has(viejo));

    const { borrados: alFinal } = await correr({ nivel: 'uruguay', semilla: 'u2', ahora: '2026-10-27T00:00:01Z' });
    assert.deepEqual(alFinal, [viejo], 'pasados los 7 días desde el retiro, sí');
    assert.deepEqual((await catalogo()).retirados, []);
  }));

test('ciudades → uruguay → ciudades: la ciudad retirada conserva su gracia y uruguay no borra archivos de ciudad', () =>
  escenario(async ({ storage, correr, catalogo, archivoDe }) => {
    await correr({ nivel: 'ciudad', semilla: 'c1', ahora: '2026-10-01T00:00:00Z' });
    const viejo = await archivoDe('ciudad-montevideo');
    await correr({ nivel: 'ciudad', semilla: 'c2', ahora: '2026-11-01T00:00:00Z' });
    assert.deepEqual((await catalogo()).retirados, [{ archivo: viejo, desde: '2026-11-01T00:00:00Z' }]);

    await correr({ nivel: 'uruguay', ahora: '2026-11-02T00:00:00Z' });
    assert.deepEqual((await catalogo()).retirados, [{ archivo: viejo, desde: '2026-11-01T00:00:00Z' }], 'uruguay no le saca la fecha');

    const { borrados } = await correr({ nivel: 'ciudad', semilla: 'c2', ahora: '2026-11-03T00:00:00Z' });
    assert.deepEqual(borrados, []);
    assert.ok(storage.objetos.has(viejo));

    // Pasada la gracia, una corrida de OTRO nivel tampoco la borra: lo hace la de ciudades.
    const { borrados: deUruguay } = await correr({ nivel: 'uruguay', ahora: '2026-11-09T00:00:00Z' });
    assert.deepEqual(deUruguay, []);
    assert.deepEqual((await catalogo()).retirados, [{ archivo: viejo, desde: '2026-11-01T00:00:00Z' }]);
    const { borrados: deCiudades } = await correr({ nivel: 'ciudad', semilla: 'c2', ahora: '2026-11-09T00:00:00Z' });
    assert.deepEqual(deCiudades, [viejo]);
  }));

test('publicar departamentos no acorta la gracia de las ciudades retiradas el 30/11 (como en la demo): se borran recién el 07/12', () =>
  escenario(async ({ storage, correr, catalogo, archivoDe }) => {
    await correr({ nivel: 'ciudad', semilla: 'sin-margen', ahora: '2026-11-15T00:00:00Z' });
    const sinMargen = await archivoDe('ciudad-montevideo');
    const retiro = '2026-11-30T20:17:00Z';
    await correr({ nivel: 'ciudad', semilla: 'con-margen', ahora: retiro });

    await correr({ nivel: 'departamento', ahora: '2026-12-01T10:00:00Z' });
    await correr({ nivel: 'uruguay', ahora: '2026-12-01T11:00:00Z' });
    assert.deepEqual((await catalogo()).retirados, [{ archivo: sinMargen, desde: retiro }]);
    assert.deepEqual(
      (await catalogo()).paquetes.map((p) => p.id),
      ['ciudad-montevideo', 'departamento-salto', 'uruguay-uruguay'],
    );

    const { borrados: antes } = await correr({ nivel: 'ciudad', semilla: 'con-margen', ahora: '2026-12-07T20:16:00Z' });
    assert.deepEqual(antes, [], 'el 07/12 antes de cumplir los 7 días, no');
    assert.ok(storage.objetos.has(sinMargen));
    const { borrados: despues } = await correr({ nivel: 'ciudad', semilla: 'con-margen', ahora: '2026-12-07T20:18:00Z' });
    assert.deepEqual(despues, [sinMargen]);
  }));

test('sin catálogo previo, lo que hay de OTROS niveles también queda retirado desde hoy (no se borra en la corrida siguiente)', () =>
  escenario(async ({ storage, correr, catalogo, archivoDe }) => {
    await correr({ nivel: 'uruguay', ahora: '2026-10-01T00:00:00Z' });
    const uruguay = await archivoDe('uruguay-uruguay');
    storage.objetos.delete(RUTA_CATALOGO); // alguien lo borró

    await correr({ nivel: 'ciudad', ahora: '2026-11-01T00:00:00Z' });
    assert.deepEqual((await catalogo()).retirados, [{ archivo: uruguay, desde: '2026-11-01T00:00:00Z' }]);
    // La corrida siguiente de Uruguay, con otro mapa: el viejo no se juzga por su fecha de subida.
    const { borrados } = await correr({ nivel: 'uruguay', semilla: 'u2', ahora: '2026-11-02T00:00:00Z' });
    assert.deepEqual(borrados, []);
    assert.ok(storage.objetos.has(uruguay), 'subido hace un mes, pero retirado ayer');
  }));
