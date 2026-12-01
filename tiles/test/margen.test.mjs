import assert from 'node:assert/strict';
import { test } from 'node:test';
import { MARGEN_TESELAS, ZOOM_GRILLA, ampliarBbox } from '../src/margen.mjs';
import { prepararPaquete } from '../src/publicar.mjs';

// Rectángulos reales de public.ciudad (proyecto de la demo, 30/11).
const LIBERTADOR_SAN_MARTIN = [-60.495, -32.095, -60.43, -32.04];
const ACHAR = [-56.186734, -32.410197, -56.173766, -32.398172];
const MONTEVIDEO = [-56.433, -34.945, -55.948, -34.701];

const ancho = ([o, , e]) => e - o;
const alto = ([, s, , n]) => n - s;
const contiene = (g, c) => g[0] <= c[0] && g[1] <= c[1] && g[2] >= c[2] && g[3] >= c[3];

/** Índice de tesela de un punto, para comprobar contra la grilla sin usar el código bajo prueba. */
const x = (lon, z) => Math.floor(((lon + 180) / 360) * 2 ** z);
const y = (lat, z) => {
  const r = (lat * Math.PI) / 180;
  return Math.floor(((1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2) * 2 ** z);
};

test('el rectángulo ampliado contiene al de la ciudad, con al menos una tesela z12 de margen por lado', () => {
  for (const ciudad of [LIBERTADOR_SAN_MARTIN, ACHAR, MONTEVIDEO]) {
    const [o, s, e, n] = ampliarBbox(ciudad);
    assert.ok(contiene([o, s, e, n], ciudad));
    // una tesela z12 mide 360/4096 ≈ 0,088° de ancho: de margen hay más que eso a cada lado.
    const tesela = 360 / 2 ** ZOOM_GRILLA;
    assert.ok(ciudad[0] - o > tesela - 1e-6 && e - ciudad[2] > tesela - 1e-6, 'margen este-oeste');
    assert.ok(ciudad[1] - s > 0.05 && n - ciudad[3] > 0.05, 'margen sur-norte');
  }
});

test('el borde cae en la grilla de teselas z12: el área cubierta es la misma en todo zoom >= 12', () => {
  const bbox = ampliarBbox(ACHAR);
  const [o, s, e, n] = bbox;
  // un pelo adentro de cada borde y un pelo afuera: la tesela cambia solo hacia afuera.
  const dentro = { x0: x(o, 12), x1: x(e, 12), y0: y(n, 12), y1: y(s, 12) };
  assert.equal(x(o - 1e-5, 12), dentro.x0 - 1);
  assert.equal(x(e + 1e-5, 12), dentro.x1 + 1);
  assert.equal(y(n + 1e-5, 12), dentro.y0 - 1);
  assert.equal(y(s - 1e-5, 12), dentro.y1 + 1);
  // y es un bloque entero: la tesela de la ciudad + 1 de margen por lado = 3 (4 si la ciudad cruza el límite de dos).
  assert.equal(dentro.x1 - dentro.x0 + 1, 3);
  assert.ok(dentro.y1 - dentro.y0 + 1 >= 3);
  // el mismo bloque a zoom 15 son 8 teselas por tesela z12.
  assert.equal(x(e, 15) - x(o, 15) + 1, 3 * 8);
});

test('una ciudad cuyo borde cae justo en el límite de una tesela no suma una tesela de más', () => {
  const tesela = 360 / 2 ** ZOOM_GRILLA;
  const oeste = -180 + 1000 * tesela;
  const [o, , e] = ampliarBbox([oeste, -32.4, oeste + tesela, -32.39]);
  // ocupa exactamente la tesela 1000: con margen 1 son las teselas 999 a 1001 (3 de ancho).
  assert.equal(Math.round((e - o) / tesela), 3);
});

test('sin margen (0) devuelve las teselas que tocan la ciudad, y con más margen crece de a una tesela', () => {
  const base = ampliarBbox(ACHAR, { margen: 0 });
  assert.ok(contiene(base, ACHAR));
  assert.ok(Math.abs(ancho(ampliarBbox(ACHAR, { margen: 2 })) - ancho(base) - 4 * (360 / 2 ** 12)) < 1e-4);
  assert.ok(alto(ampliarBbox(ACHAR, { margen: 1 })) > alto(base));
  assert.equal(MARGEN_TESELAS, 1);
});

test('no se sale del mapa del mundo', () => {
  const [o, s, e, n] = ampliarBbox([-179.99, -85, -179.9, -84.9]);
  assert.ok(o >= -180 && e <= 180 && s >= -85.0511288 && n <= 85.0511288);
  const [o2, , e2, n2] = ampliarBbox([179.9, 84.9, 179.99, 85]);
  assert.ok(o2 >= -180 && e2 <= 180 && n2 <= 85.0511288);
});

test('prepararPaquete corta una ciudad con margen, y un departamento tal cual', async () => {
  const pedidos = [];
  const extraer = async ({ bbox, zoomMax, destino }) => {
    pedidos.push({ bbox, zoomMax });
    const { writeFile } = await import('node:fs/promises');
    await writeFile(destino, Buffer.from(`${bbox.join()}@${zoomMax}`));
    return 1000;
  };
  const { mkdtemp, rm } = await import('node:fs/promises');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const tmp = await mkdtemp(join(tmpdir(), 'margen-test-'));
  try {
    const ciudad = await prepararPaquete({ nivel: 'ciudad', clave: 'achar', bbox: ACHAR, extraer, tmp });
    assert.deepEqual(pedidos[0].bbox, ampliarBbox(ACHAR));
    assert.deepEqual(ciudad.partes[0].bbox, ampliarBbox(ACHAR), 'la parte dice el rectángulo que de verdad cubre');

    pedidos.length = 0;
    await prepararPaquete({ nivel: 'departamento', clave: 'rivera', bbox: ACHAR, extraer, tmp });
    assert.deepEqual(pedidos[0].bbox, ACHAR, 'los departamentos no llevan margen: ya son enormes');
  } finally {
    await rm(tmp, { recursive: true, force: true });
  }
});
