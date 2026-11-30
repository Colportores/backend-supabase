// Margen del recorte de una ciudad. Funciones puras: no tocan disco ni red.
//
// `pmtiles extract --bbox` copia solo las teselas que tocan el rectángulo: sin margen, fuera del rectángulo de la
// ciudad no hay nada y el mapa termina en una línea recta que, además, «salta» en cada zoom entero (en zoom bajo
// la tesela es grande y trae algo de alrededor; en zoom alto, solo el rectángulo). Para que no se vea:
//   1. se alinea el rectángulo a la grilla de teselas de `ZOOM_GRILLA` (12, ~10 km de lado): en todo zoom >= 12 el
//      área cubierta es exactamente la misma, así que el borde no se mueve al acercar;
//   2. y se agregan `MARGEN_TESELAS` teselas de esa grilla alrededor (~10 km), que es el contexto que ve el
//      colportor si se corre un poco más allá de su ciudad (rutas, pueblos vecinos) y lo que cubre las zonas que
//      se pasan del rectángulo.
// El rectángulo de la ciudad en el catálogo (`paquetes[].bbox`) no cambia: es el de `public.ciudad`.

export const ZOOM_GRILLA = 12;
export const MARGEN_TESELAS = 1;

const LAT_MAX = 85.0511287798066; // límite de la proyección Web Mercator
// Un cero de tolerancia: un borde que cae justo en el límite de una tesela no debe traer también la vecina.
const EPS = 1e-9;

const radianes = (grados) => (grados * Math.PI) / 180;

/** Índice de tesela (x, y) de (lon, lat) a `zoom` (esquema XYZ de los tiles de mapa). */
function teselaDe(lon, lat, zoom) {
  const n = 2 ** zoom;
  const x = Math.floor(((lon + 180) / 360) * n);
  const latRad = radianes(Math.min(Math.max(lat, -LAT_MAX), LAT_MAX));
  const y = Math.floor(((1 - Math.log(Math.tan(latRad) + 1 / Math.cos(latRad)) / Math.PI) / 2) * n);
  return { x: Math.min(Math.max(x, 0), n - 1), y: Math.min(Math.max(y, 0), n - 1) };
}

const lonDeBorde = (x, zoom) => (x / 2 ** zoom) * 360 - 180;
const latDeBorde = (y, zoom) => {
  const n = Math.PI - (2 * Math.PI * y) / 2 ** zoom;
  return (180 / Math.PI) * Math.atan(0.5 * (Math.exp(n) - Math.exp(-n)));
};

const redondear = (n) => Math.round(n * 1e6) / 1e6;

/**
 * Amplía `[oeste, sur, este, norte]` a las teselas de `zoom` que lo tocan, más `margen` teselas por lado.
 * Devuelve el rectángulo `[oeste, sur, este, norte]` de ese bloque de teselas, **un pelo hacia adentro** de su borde
 * (1e-6 grados, ~10 cm) para que `pmtiles extract` no sume una fila o columna más por tocar el límite.
 */
export function ampliarBbox([oeste, sur, este, norte], { zoom = ZOOM_GRILLA, margen = MARGEN_TESELAS } = {}) {
  const n = 2 ** zoom;
  const noroeste = teselaDe(oeste, norte, zoom);
  const sureste = teselaDe(este - EPS, sur + EPS, zoom);
  const x0 = Math.max(noroeste.x - margen, 0);
  const y0 = Math.max(noroeste.y - margen, 0);
  const x1 = Math.min(sureste.x + margen, n - 1);
  const y1 = Math.min(sureste.y + margen, n - 1);
  const ajuste = 1e-6;
  return [
    redondear(lonDeBorde(x0, zoom) + ajuste),
    redondear(latDeBorde(y1 + 1, zoom) + ajuste),
    redondear(lonDeBorde(x1 + 1, zoom) - ajuste),
    redondear(latDeBorde(y0, zoom) - ajuste),
  ];
}
