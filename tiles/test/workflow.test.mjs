import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

// El workflow «Mapas» (.github/workflows/tiles.yml) ofrece las opciones de `solo`; el publicador tiene que
// aceptarlas todas, y Uruguay entero no se publica desde Actions hasta el paso a Pro (backend-supabase#384, #328).
const WORKFLOW = readFileSync(fileURLToPath(new URL('../../.github/workflows/tiles.yml', import.meta.url)), 'utf8');
const CLI = readFileSync(fileURLToPath(new URL('../src/cli.mjs', import.meta.url)), 'utf8');

function opcionesDeSolo() {
  const bloque = WORKFLOW.match(/^ {6}solo:\n(?:^ {8}.*\n)+/m);
  assert.ok(bloque, 'el workflow tiene un input `solo`');
  const lista = bloque[0].match(/options: \[([^\]]*)\]/);
  assert.ok(lista, 'el input `solo` es de tipo choice con options');
  return lista[1].split(',').map((o) => o.trim());
}

test('el workflow Mapas ofrece los departamentos', () => {
  assert.ok(opcionesDeSolo().includes('departamentos'));
});

test('ninguna opción del workflow publica Uruguay', () => {
  assert.ok(!opcionesDeSolo().includes('uruguay'));
});

test('todas las opciones del workflow las acepta el publicador', () => {
  const aceptadas = CLI.match(/\[('todo'[^\]]*)\]\.includes\(solo\)/);
  assert.ok(aceptadas, 'el CLI valida --solo contra una lista');
  const lista = aceptadas[1].split(',').map((o) => o.trim().replaceAll("'", ''));
  for (const opcion of opcionesDeSolo()) assert.ok(lista.includes(opcion), `el CLI no acepta --solo ${opcion}`);
});
