// Política de tamaño de un paquete. Funciones puras: no tocan disco ni red.
//
// Tope por nivel (decisión de Cristian del 23/10, «Tope Pro», backend-supabase#68): un archivo por mapa;
// zona y ciudad hasta 50 MB (el tope del plan Free, backend-supabase#42), departamento y todo Uruguay hasta 2 GB
// (con el plan Pro).
//
// Zoom (decisión de Cristian del 09/11, «Zoom 14»: «Siempre 15, partir en dos»; ADR-011 y ADR-019): los números de
// puerta de OSM solo vienen en las teselas de zoom 15, así que **nunca se baja el zoom máximo**.
//
//   1. Se recorta con el zoom máximo nativo de los tiles de Protomaps (15).
//   2. Si pasa del tope, se parte en dos por la mitad del lado más largo, y cada mitad que todavía no entre se vuelve
//      a partir: dos o más archivos, todos a zoom 15, que la app baja y junta (una fuente por parte).
//   3. Si después de PROFUNDIDAD_MAX cortes una parte sigue sin entrar, se falla en voz alta: es un seguro contra un
//      recorte que no achica (un `medir` roto), no un límite de diseño; ninguna ciudad real llega ahí.

/** 50 MB decimales: queda por debajo de los 50 MiB (52 428 800 bytes) que acepta el plan Free. Zona y ciudad. */
export const MAX_BYTES = 50_000_000;

/** 2 GB decimales: queda por debajo de los 2 GiB del `file_size_limit` del bucket con Pro. Departamento y Uruguay. */
export const MAX_BYTES_AMPLIO = 2_000_000_000;

/** El tope de un archivo según el nivel del paquete. */
export const MAX_BYTES_POR_NIVEL = Object.freeze({
  zona: MAX_BYTES,
  ciudad: MAX_BYTES,
  departamento: MAX_BYTES_AMPLIO,
  uruguay: MAX_BYTES_AMPLIO,
});

/** El tope de un archivo de `nivel`; un nivel desconocido es un error de programación. */
export function topeDe(nivel) {
  const tope = MAX_BYTES_POR_NIVEL[nivel];
  if (tope === undefined) throw new Error(`Nivel sin tope de tamaño: ${JSON.stringify(nivel)}`);
  return tope;
}

/** El máximo zoom con datos de los tiles de Protomaps (más allá, el cliente sobreescala). Nunca se baja. */
export const ZOOM_TOPE = 15;

/** Cuántas veces se puede partir una parte (2^6 = 64 archivos como mucho): un seguro, ver el encabezado. */
export const PROFUNDIDAD_MAX = 6;

/**
 * Parte un bbox [oeste, sur, este, norte] en dos por el lado más largo (en metros, no en grados:
 * un grado de longitud mide menos que uno de latitud lejos del ecuador).
 */
export function partirBbox([oeste, sur, este, norte]) {
  const latMedia = ((sur + norte) / 2) * (Math.PI / 180);
  const ancho = (este - oeste) * Math.cos(latMedia);
  const alto = norte - sur;
  if (ancho >= alto) {
    const medio = redondear((oeste + este) / 2);
    return [
      [oeste, sur, medio, norte],
      [medio, sur, este, norte],
    ];
  }
  const medio = redondear((sur + norte) / 2);
  return [
    [oeste, sur, este, medio],
    [oeste, medio, este, norte],
  ];
}

function redondear(n) {
  return Math.round(n * 1e6) / 1e6;
}

/**
 * Decide cómo recortar `bbox` para que cada archivo entre en `maxBytes`, siempre a zoom `zoomMax` (15).
 *
 * `medir(bbox, zoomMax)` recorta de verdad (o estima) y devuelve el tamaño en bytes. Se llama una vez por cada
 * rectángulo que se prueba. Devuelve `{ partes: [{ bbox, zoom_max, bytes }] }` con una o más partes, en orden (de
 * oeste a este o de sur a norte en cada corte), que juntas cubren `bbox` sin huecos.
 */
export async function planificar(bbox, medir, { maxBytes = MAX_BYTES, zoomMax = ZOOM_TOPE, profundidadMax = PROFUNDIDAD_MAX } = {}) {
  if (!Number.isFinite(maxBytes) || maxBytes <= 0) throw new Error(`maxBytes inválido: ${maxBytes}`);

  const partes = [];
  const recorrer = async (cuadro, profundidad) => {
    const bytes = await medir(cuadro, zoomMax);
    if (bytes <= maxBytes) {
      partes.push({ bbox: cuadro, zoom_max: zoomMax, bytes });
      return;
    }
    if (profundidad >= profundidadMax) {
      throw new Error(
        `No entra en ${maxBytes} bytes ni partido ${profundidadMax} veces a zoom ${zoomMax} ` +
          `(una parte, ${cuadro.join(',')}, pesa ${bytes} bytes; bbox completo ${bbox.join(',')}). ` +
          'El zoom no se baja (decisión del 09/11): revisá el recorte; si de verdad pesa eso, es una decisión de Cristian.',
      );
    }
    for (const mitad of partirBbox(cuadro)) await recorrer(mitad, profundidad + 1);
  };
  await recorrer(bbox, 0);
  return { partes };
}
