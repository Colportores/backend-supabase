import assert from 'node:assert/strict';
import { test } from 'node:test';
import { MAX_BYTES, PROFUNDIDAD_MAX, ZOOM_TOPE, partirBbox, planificar, seParte, topeDe } from '../src/politica.mjs';

const MONTEVIDEO = [-56.433, -34.945, -55.948, -34.701];

/** Un `medir` de mentira: el tamaño depende solo del zoom y de qué fracción del bbox original cubre. */
function medidorDe(bytesPorZoom, original = MONTEVIDEO) {
  const area = ([o, s, e, n]) => (e - o) * (n - s);
  const llamadas = [];
  const medir = async (bbox, zoom) => {
    llamadas.push({ bbox, zoom });
    return Math.round(bytesPorZoom[zoom] * (area(bbox) / area(original)));
  };
  return { medir, llamadas };
}

test('la ciudad que entra con el zoom máximo se publica con ese zoom, y se mide una sola vez', async () => {
  const { medir, llamadas } = medidorDe({ 15: 10_920_234, 14: 3_500_000 });
  const plan = await planificar(MONTEVIDEO, medir);
  assert.equal(plan.partes.length, 1);
  assert.equal(plan.partes[0].zoom_max, ZOOM_TOPE);
  assert.equal(plan.partes[0].bytes, 10_920_234);
  assert.equal(llamadas.length, 1);
});

test('si pasa del tope se parte en dos, a zoom 15 y sin probar zoom 14 (decisión del 09/11)', async () => {
  const { medir, llamadas } = medidorDe({ 15: 80_000_000, 14: 30_000_000 });
  const plan = await planificar(MONTEVIDEO, medir);
  assert.deepEqual(
    plan.partes.map((p) => [p.zoom_max, p.bytes]),
    [
      [15, 40_000_000],
      [15, 40_000_000],
    ],
  );
  assert.ok(llamadas.every((l) => l.zoom === ZOOM_TOPE), 'nunca se mide con otro zoom');
  assert.equal(llamadas.length, 3, 'entera y sus dos mitades');
});

test('exactamente 50 MB entra; un byte más, no', async () => {
  const justo = await planificar(MONTEVIDEO, async () => MAX_BYTES);
  assert.equal(justo.partes.length, 1);
  assert.equal(justo.partes[0].zoom_max, ZOOM_TOPE);
  const pasado = await planificar(MONTEVIDEO, async (bbox) => (bbox === MONTEVIDEO ? MAX_BYTES + 1 : 1000));
  assert.equal(pasado.partes.length, 2);
});

test('una mitad que todavía no entra se vuelve a partir: dos o más archivos, que cubren el bbox sin huecos', async () => {
  // 120 MB: las mitades pesan 60 (no entran) y los cuartos, 30.
  const { medir } = medidorDe({ 15: 120_000_000 });
  const plan = await planificar(MONTEVIDEO, medir);
  assert.equal(plan.partes.length, 4);
  assert.ok(plan.partes.every((p) => p.zoom_max === ZOOM_TOPE && p.bytes <= MAX_BYTES));
  const area = ([o, s, e, n]) => (e - o) * (n - s);
  const suma = plan.partes.reduce((t, p) => t + area(p.bbox), 0);
  assert.ok(Math.abs(suma - area(MONTEVIDEO)) < 1e-9, 'las partes suman el área del bbox');
  const union = plan.partes.reduce(
    (u, { bbox: b }) => [Math.min(u[0], b[0]), Math.min(u[1], b[1]), Math.max(u[2], b[2]), Math.max(u[3], b[3])],
    [Infinity, Infinity, -Infinity, -Infinity],
  );
  assert.deepEqual(union, MONTEVIDEO);
});

test('solo se vuelve a partir la mitad que no entra', async () => {
  // La mitad oeste pesa 70 MB y la este 10: la oeste se parte en dos (35 y 35), la este queda entera.
  const medir = async (bbox) => {
    const oeste = bbox[2] <= -56.19;
    const ancho = (bbox[2] - bbox[0]) / (MONTEVIDEO[2] - MONTEVIDEO[0]);
    if (bbox === MONTEVIDEO) return 80_000_000;
    return Math.round((oeste ? 140_000_000 : 20_000_000) * ancho * ((bbox[3] - bbox[1]) / (MONTEVIDEO[3] - MONTEVIDEO[1])));
  };
  const plan = await planificar(MONTEVIDEO, medir);
  assert.equal(plan.partes.length, 3);
  assert.deepEqual(
    plan.partes.map((p) => p.bytes),
    [35_000_000, 35_000_000, 10_000_000],
  );
});

test('si después de PROFUNDIDAD_MAX cortes una parte sigue sin entrar, falla en voz alta (un recorte que no achica)', async () => {
  await assert.rejects(planificar(MONTEVIDEO, async () => MAX_BYTES + 1), /No entra en 50000000 bytes ni partido 6 veces a zoom 15/);
  assert.equal(PROFUNDIDAD_MAX, 6);
});

test('con el plan Free el tope es 50 MB para todos los niveles («Límite Pro», 30/11; el de Pro es de #328)', () => {
  for (const nivel of ['zona', 'ciudad', 'departamento', 'uruguay']) assert.equal(topeDe(nivel), 50_000_000, nivel);
  assert.equal(MAX_BYTES, 50_000_000);
  assert.throws(() => topeDe('barrio'), /sin tope/);
});

test('un departamento y una zona van en un archivo; una ciudad y todo Uruguay se pueden partir («Límite Pro», 30/11)', () => {
  assert.equal(seParte('zona'), false);
  assert.equal(seParte('departamento'), false);
  assert.equal(seParte('ciudad'), true);
  assert.equal(seParte('uruguay'), true);
  assert.throws(() => seParte('barrio'), /sin regla de partición/);
});

test('todo Uruguay (191 MB a zoom 15) sale en partes de hasta 50 MB que juntas cubren el país, todas a zoom 15', async () => {
  const URUGUAY = [-58.44, -34.98, -53.07, -30.08];
  const { medir } = medidorDe({ 15: 191_000_000 }, URUGUAY);
  const { partes } = await planificar(URUGUAY, medir, { maxBytes: topeDe('uruguay') });
  assert.equal(partes.length, 4);
  assert.ok(partes.every((p) => p.bytes <= 50_000_000 && p.zoom_max === ZOOM_TOPE));
  const area = ([o, s, e, n]) => (e - o) * (n - s);
  const cubierto = partes.reduce((suma, p) => suma + area(p.bbox), 0);
  assert.ok(Math.abs(cubierto - area(URUGUAY)) < 1e-6, 'las partes cubren el rectángulo entero, sin huecos ni solapes');
});

test('con profundidadMax 0 no se parte: entra en un archivo o falla en voz alta, sin medir mitades', async () => {
  const { medir, llamadas } = medidorDe({ 15: 16_000_000 });
  assert.equal((await planificar(MONTEVIDEO, medir, { profundidadMax: 0 })).partes.length, 1);
  assert.equal(llamadas.length, 1);

  const grande = medidorDe({ 15: 60_000_000 });
  await assert.rejects(
    planificar(MONTEVIDEO, grande.medir, { profundidadMax: 0 }),
    /No entra en un solo archivo de 50000000 bytes a zoom 15 \(pesa 60000000 bytes.*backend-supabase#328/,
  );
  assert.equal(grande.llamadas.length, 1, 'no prueba mitades');
  await assert.rejects(planificar(MONTEVIDEO, grande.medir, { profundidadMax: -1 }), /profundidadMax inválido/);
});

test('partirBbox corta por el lado más largo, en metros y no en grados', () => {
  // Más ancho que alto: corta en longitud.
  const [oeste, este] = partirBbox([-57, -35, -55, -34.5]);
  assert.deepEqual(oeste, [-57, -35, -56, -34.5]);
  assert.deepEqual(este, [-56, -35, -55, -34.5]);
  // Más alto que ancho: corta en latitud.
  const [sur, norte] = partirBbox([-56, -36, -55.9, -34]);
  assert.deepEqual(sur, [-56, -36, -55.9, -35]);
  assert.deepEqual(norte, [-56, -35, -55.9, -34]);
  // 1° de longitud mide ~0,82 de 1° de latitud a esta latitud: un cuadrado en grados es más alto en metros que ancho.
  const [abajo, arriba] = partirBbox([-56, -35, -55, -34]);
  assert.deepEqual(abajo, [-56, -35, -55, -34.5]);
  assert.deepEqual(arriba, [-56, -34.5, -55, -34]);
});

test('un tope que no es un número positivo es un error de configuración', async () => {
  await assert.rejects(planificar(MONTEVIDEO, async () => 1, { maxBytes: 0 }), /maxBytes/);
  await assert.rejects(planificar(MONTEVIDEO, async () => 1, { maxBytes: Number.NaN }), /maxBytes/);
});
