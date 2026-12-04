// Política de tamaño de un paquete. Funciones puras: no tocan disco ni red.
//
// Tope de archivo: 50 MB para todos los niveles, el del plan Free (backend-supabase#42). Decisión de Cristian del
// 30/11, «Límite Pro» (backend-supabase#68): el proyecto sigue en el plan gratis, así que el bucket `mapas` se queda en
// 50 MiB y:
//   - zona: un archivo (se corta por su polígono, zonas.mjs; si no entra, falla);
//   - ciudad: uno o más archivos (partida, ver abajo);
//   - departamento: **un archivo** (medidos el 30/11: entre 5,2 y 16 MB a zoom 15); si uno no entrara, falla en voz
//     alta en lugar de partirse;
//   - todo Uruguay (191 MB a zoom 15): **partido en archivos de 50 MB**, que la app baja y junta (una fuente por parte).
// Subir el bucket a 2 GiB y publicar Uruguay en un solo archivo es de backend-supabase#328, para cuando se pase a Pro:
// ese día cambian `MAX_BYTES_POR_NIVEL` y `SE_PARTE_POR_NIVEL`, no el formato del catálogo.
//
// Zoom (decisión de Cristian del 09/11, «Zoom 14»: «Siempre 15, partir en dos»; ADR-011 y ADR-019): los números de
// puerta de OSM solo vienen en las teselas de zoom 15, así que **nunca se baja el zoom máximo**.
//
//   1. Se recorta con el zoom máximo nativo de los tiles de Protomaps (15).
//   2. Si pasa del tope y el nivel se parte, se parte en dos por la mitad del lado más largo, y cada mitad que todavía
//      no entre se vuelve a partir: dos o más archivos, todos a zoom 15, que la app baja y junta (una fuente por parte).
//   3. Si después de PROFUNDIDAD_MAX cortes una parte sigue sin entrar, se falla en voz alta: es un seguro contra un
//      recorte que no achica (un `medir` roto), no un límite de diseño; ninguna ciudad real llega ahí.

/** 50 MB decimales: queda por debajo de los 50 MiB (52 428 800 bytes) que acepta el plan Free. */
export const MAX_BYTES = 50_000_000;

/** El tope de un archivo según el nivel del paquete: el del plan Free para todos (backend-supabase#328 lo sube con Pro). */
export const MAX_BYTES_POR_NIVEL = Object.freeze({
  zona: MAX_BYTES,
  ciudad: MAX_BYTES,
  departamento: MAX_BYTES,
  uruguay: MAX_BYTES,
});

/**
 * Si el mapa de un nivel puede salir en varios archivos («Límite Pro», 30/11): cada departamento sale en un archivo;
 * todo Uruguay, partido. Una zona tampoco se parte (zonas.mjs no pasa por `planificar`).
 */
export const SE_PARTE_POR_NIVEL = Object.freeze({
  zona: false,
  ciudad: true,
  departamento: false,
  uruguay: true,
});

/** El tope de un archivo de `nivel`; un nivel desconocido es un error de programación. */
export function topeDe(nivel) {
  const tope = MAX_BYTES_POR_NIVEL[nivel];
  if (tope === undefined) throw new Error(`Nivel sin tope de tamaño: ${JSON.stringify(nivel)}`);
  return tope;
}

/** Si un paquete de `nivel` se puede partir en varios archivos; un nivel desconocido es un error de programación. */
export function seParte(nivel) {
  const parte = SE_PARTE_POR_NIVEL[nivel];
  if (parte === undefined) throw new Error(`Nivel sin regla de partición: ${JSON.stringify(nivel)}`);
  return parte;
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
 * oeste a este o de sur a norte en cada corte), que juntas cubren `bbox` sin huecos. Con `profundidadMax: 0` no se
 * parte: o entra en un archivo, o falla.
 */
export async function planificar(bbox, medir, { maxBytes = MAX_BYTES, zoomMax = ZOOM_TOPE, profundidadMax = PROFUNDIDAD_MAX } = {}) {
  if (!Number.isFinite(maxBytes) || maxBytes <= 0) throw new Error(`maxBytes inválido: ${maxBytes}`);
  if (!Number.isInteger(profundidadMax) || profundidadMax < 0) throw new Error(`profundidadMax inválido: ${profundidadMax}`);

  const partes = [];
  const recorrer = async (cuadro, profundidad) => {
    const bytes = await medir(cuadro, zoomMax);
    if (bytes <= maxBytes) {
      partes.push({ bbox: cuadro, zoom_max: zoomMax, bytes });
      return;
    }
    if (profundidadMax === 0) {
      throw new Error(
        `No entra en un solo archivo de ${maxBytes} bytes a zoom ${zoomMax} (pesa ${bytes} bytes; bbox ${bbox.join(',')}) ` +
          'y este mapa no se parte: un departamento sale en un archivo (decisión del 30/11, «Límite Pro»). ' +
          'El tope más grande con Pro es de backend-supabase#328; si de verdad pesa eso, es una decisión de Cristian.',
      );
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
