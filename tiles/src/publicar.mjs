// Orquesta la publicación en el bucket `mapas`. Todo lo que toca el mundo (Storage, el recorte, el
// disco) llega por parámetro, para probarlo sin red ni Docker (tiles/test/publicar.test.mjs).
//
// Orden, pensado para que el catálogo NUNCA apunte a algo que todavía no está:
//   1. el bucket existe y está como debe;
//   2. estilo, glyphs y sprites;
//   3. cada paquete, solo si no estaba ya publicado (el nombre lleva el SHA-256);
//   4. el catálogo, último;
//   5. recién ahí, borrar lo que el catálogo ya no menciona y pasó el período de gracia, que corre
//      desde que el archivo salió del catálogo (`retirados`), no desde que se subió.

import { createHash } from 'node:crypto';
import { readdir, readFile } from 'node:fs/promises';
import { join, posix, relative, sep } from 'node:path';
import { BUCKET, cacheControlDe, tipoDe } from './bucket.mjs';
import { avisosDeCiudades } from './ambito.mjs';
import {
  DIAS_DE_GRACIA,
  armarPaquete,
  fusionar,
  obsoletos,
  podarRetirados,
  retirarLoQueNadieReferencia,
  rutaArchivo,
  validar,
  versionDe,
} from './catalogo.mjs';
import { ampliarBbox } from './margen.mjs';
import { PROFUNDIDAD_MAX, planificar, seParte, topeDe } from './politica.mjs';
import { sha256DeArchivo } from './recorte.mjs';

export const RUTA_CATALOGO = 'catalogo.json';
export const RUTA_ESTILO = 'estilo/colportores.json';

/** Fecha ISO 8601 en UTC, sin milisegundos. */
export function ahoraIso(fecha = new Date()) {
  return fecha.toISOString().replace(/\.\d{3}Z$/, 'Z');
}

/** Todos los archivos de `raiz`, como [{ ruta: '<prefijo>/<relativa>', local }], en orden estable. */
export async function listarArchivos(raiz, prefijo) {
  const encontrados = [];
  async function recorrer(directorio) {
    const entradas = await readdir(directorio, { withFileTypes: true });
    entradas.sort((a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0));
    for (const entrada of entradas) {
      const local = join(directorio, entrada.name);
      if (entrada.isDirectory()) await recorrer(local);
      else encontrados.push({ ruta: posix.join(prefijo, relative(raiz, local).split(sep).join('/')), local });
    }
  }
  await recorrer(raiz);
  return encontrados;
}

async function subirArchivo(storage, ruta, contenido) {
  await storage.subir(ruta, contenido, { contentType: tipoDe(ruta), cacheControl: cacheControlDe(ruta) });
}

/** Los bytes con los que el estilo se sube al bucket. */
export const serializarEstilo = (estilo) => Buffer.from(`${JSON.stringify(estilo, null, 2)}\n`);

/** La versión del estilo en el catálogo: el SHA-256 de esos bytes (como la de los paquetes). */
export const versionDeEstilo = (contenido) => createHash('sha256').update(contenido).digest('hex');

/** Sube el estilo y sus glyphs y sprites; devuelve su `version`. `estilo` es el de lib-mapa (estiloDeLaLibreria). */
export async function publicarEstilo({ storage, estilo, raizAssets, log = () => {} }) {
  const archivos = [
    ...(await listarArchivos(join(raizAssets, 'glyphs'), 'estilo/glyphs')),
    ...(await listarArchivos(join(raizAssets, 'sprites'), 'estilo/sprites')),
  ];
  for (const { ruta, local } of archivos) await subirArchivo(storage, ruta, await readFile(local));
  log(`estilo: ${archivos.length} archivos de glyphs y sprites`);
  const contenido = serializarEstilo(estilo);
  await subirArchivo(storage, RUTA_ESTILO, contenido);
  const version = versionDeEstilo(contenido);
  log(`estilo: ${RUTA_ESTILO} (versión ${version.slice(0, 12)})`);
  return { version };
}

async function subirCatalogo(storage, catalogo) {
  await storage.subir(RUTA_CATALOGO, Buffer.from(`${JSON.stringify(catalogo, null, 2)}\n`), {
    contentType: tipoDe(RUTA_CATALOGO),
    cacheControl: cacheControlDe(RUTA_CATALOGO),
  });
}

/** Dónde viven los archivos de los paquetes del catálogo (los de zona están en `zonas/` y no son del catálogo). */
const PREFIJOS_DE_PAQUETES = ['paquetes/ciudad', 'paquetes/departamento', 'paquetes/uruguay'];

/**
 * Los archivos de paquetes de TODOS los niveles del catálogo: [{ ruta, actualizado_en }]. El catálogo es uno solo
 * y su `retirados` mezcla los niveles; quien lo reescribe tiene que ver los archivos de todos, si no, `podarRetirados`
 * le saca a los otros niveles su fecha de retiro y la corrida siguiente de ese nivel los borra por la fecha de
 * subida, sin gracia (revisión del PR #319).
 */
async function listarPaquetes(storage) {
  return (await Promise.all(PREFIJOS_DE_PAQUETES.map((prefijo) => storage.listar(prefijo)))).flat();
}

/**
 * `publicar --solo estilo`: el estilo cambió, así que el catálogo también (su `estilo.version` es lo que
 * le dice a la app que hay un estilo nuevo, igual que `version` en los paquetes). No toca los paquetes.
 *
 * Sin catálogo previo (alguien lo borró) este catálogo sale sin paquetes ni `retirados`, y la corrida siguiente
 * (`--solo ciudades`, como en «Publicar a mano») lo tomaría por un catálogo previo y juzgaría los mapas que ya
 * estaban por su fecha de subida: borraría en el acto el que un teléfono puede estar bajando (backend-supabase#76).
 * Por eso acá también lo que hay en el bucket y el catálogo no nombra queda en `retirados` desde hoy.
 */
export async function publicarCatalogoDeEstilo({ storage, estiloVersion, ahora = ahoraIso(), dryRun = false, log = () => {} }) {
  const previo = await storage.bajarJson(RUTA_CATALOGO);
  const catalogo = fusionar(previo, previo?.paquetes ?? [], { ahora, estiloVersion });
  const errores = validar(catalogo, { exigirAmbito: !dryRun });
  if (errores.length > 0) throw new Error(`El catálogo no es válido:\n  ${errores.join('\n  ')}`);
  if (dryRun) {
    log(`[dry-run] catálogo con el estilo ${estiloVersion.slice(0, 12)}, no se sube`);
    return { catalogo };
  }
  let aSubir = catalogo;
  if (!previo) {
    aSubir = retirarLoQueNadieReferencia(catalogo, await listarPaquetes(storage), { ahora });
    if (aSubir.retirados.length > 0) {
      log(`aviso: el bucket no tenía catálogo: los ${aSubir.retirados.length} archivos de mapas que hay quedan retirados desde hoy, con su gracia de ${DIAS_DE_GRACIA} días`);
    }
  }
  await subirCatalogo(storage, aSubir);
  log(`catálogo publicado: estilo ${estiloVersion.slice(0, 12)}, ${aSubir.paquetes.length} paquetes`);
  return { catalogo: aSubir };
}

/**
 * Recorta una ciudad, un departamento o todo Uruguay con la política de tamaño y devuelve sus partes ya con SHA-256 y
 * ruta. Los archivos quedan en `tmp`. (Las zonas no pasan por acá: se cortan por su polígono, ver zonas.mjs.)
 *
 * Una ciudad se corta con margen (`ampliarBbox`, margen.mjs): su rectángulo de `public.ciudad` se alinea a la grilla
 * de teselas z12 y suma una tesela alrededor, para que el mapa no termine en una línea recta. El paquete del
 * catálogo sigue diciendo el rectángulo de la ciudad; el de cada parte es el recortado.
 *
 * @param {object} p
 * @param {string} p.nivel   'ciudad', 'departamento' o 'uruguay'
 * @param {string} p.clave   nombre del archivo: el slug de la ciudad, del departamento o 'uruguay'
 * @param {number[]} p.bbox
 * @param {(opts: {bbox:number[], zoomMax:number, destino:string}) => Promise<number>} p.extraer  devuelve bytes
 */
export async function prepararPaquete({ nivel, clave, bbox, extraer, tmp, log = () => {}, limites }) {
  const hechos = new Map();
  let n = 0;
  const medir = async (cuadro, zoomMax) => {
    const destino = join(tmp, `${nivel}-${clave}-${++n}.pmtiles`);
    const bytes = await extraer({ bbox: cuadro, zoomMax, destino });
    hechos.set(`${cuadro.join(',')}@${zoomMax}`, destino);
    log(`${nivel} ${clave}: zoom ${zoomMax}, ${cuadro.join(',')} → ${(bytes / 1e6).toFixed(1)} MB`);
    return bytes;
  };
  // El tope (50 MB) y si se parte salen del nivel (politica.mjs, «Límite Pro» del 30/11): un departamento va en un
  // archivo, una ciudad y todo Uruguay en uno o más. `limites.maxBytes` pisa el tope (los tests); `profundidadMax`,
  // los cortes de un nivel que se parte.
  const plan = await planificar(nivel === 'ciudad' ? ampliarBbox(bbox) : bbox, medir, {
    ...limites,
    maxBytes: limites?.maxBytes ?? topeDe(nivel),
    profundidadMax: seParte(nivel) ? (limites?.profundidadMax ?? PROFUNDIDAD_MAX) : 0,
  });

  const partes = [];
  for (const [i, parte] of plan.partes.entries()) {
    const local = hechos.get(`${parte.bbox.join(',')}@${parte.zoom_max}`);
    const sha256 = await sha256DeArchivo(local);
    const archivo = rutaArchivo({ nivel, clave, parte: i + 1, total: plan.partes.length, sha256 });
    partes.push({ archivo, tamano_bytes: parte.bytes, sha256, bbox: parte.bbox, local });
  }
  return { partes, zoomMax: plan.partes[0].zoom_max };
}

/**
 * Recorta, sube (si hace falta) y arma la entrada del catálogo de UN paquete (`id` = `<nivel>-<clave>`). Si el
 * mapa es el mismo que ya publicó el catálogo `previo`, no sube nada ni cambia su versión ni su fecha (la app no ve
 * una actualización); lo que dice el catálogo del paquete (nombre, ámbito, bbox) sale de la base o de la lista
 * fija y puede haber cambiado sin que cambien los tiles: se rearma la entrada con los datos de hoy.
 */
async function publicarUnPaquete({ storage, previo, nivel, clave, ambitoId, nombre, bbox, extraer, tmp, build, ahora, dryRun, log, limites }) {
  const { partes, zoomMax } = await prepararPaquete({ nivel, clave, bbox, extraer, tmp, log, limites });
  const publicables = partes.map(({ local, ...resto }) => resto);
  const id = `${nivel}-${clave}`;
  const anterior = previo?.paquetes.find((p) => p.id === id);

  if (anterior && anterior.version === versionDe(publicables) && anterior.zoom_max === zoomMax) {
    const rearmado = armarPaquete({
      nivel,
      clave,
      ambitoId,
      nombre,
      bbox,
      zoomMax,
      partes: publicables,
      build: anterior.fuente_build,
      ahora: anterior.actualizado_en,
    });
    if (JSON.stringify(rearmado) === JSON.stringify(anterior)) {
      log(`${id}: sin cambios (${anterior.version.slice(0, 12)})`);
      return anterior;
    }
    log(`${id}: mismo mapa (${anterior.version.slice(0, 12)}), datos del catálogo actualizados`);
    return rearmado;
  }

  for (const parte of partes) {
    if (dryRun) {
      log(`${id}: [dry-run] subiría ${parte.archivo}`);
    } else if (await storage.existe(parte.archivo)) {
      log(`${id}: ${parte.archivo} ya estaba`);
    } else {
      await subirArchivo(storage, parte.archivo, await readFile(parte.local));
      log(`${id}: subido ${parte.archivo}`);
    }
  }
  return armarPaquete({ nivel, clave, ambitoId, nombre, bbox, zoomMax, partes: publicables, build, ahora });
}

/**
 * Qué se borra en esta corrida y el catálogo que se sube. Se decide con el catálogo FUSIONADO (el que se va a
 * publicar), no con el previo: un contenido retirado que esta corrida vuelve a hacer vigente no se borra.
 * Sin catálogo previo no se borra nada: lo que hay en el bucket sin figurar en el catálogo pasa a `retirados`
 * desde hoy (ver `retirarLoQueNadieReferencia`).
 *
 * `publicados` son los archivos de todos los niveles (`listarPaquetes`): así los retirados de los otros niveles
 * conservan su `desde`. Pero solo se borra lo del `nivel` que se publica: lo de los otros niveles lo borra su
 * propia corrida, cuando se cumple su gracia.
 */
function decidirBorrado({ previo, fusionado, publicados, nivel, ahora, log }) {
  if (!previo) {
    const catalogo = podarRetirados(retirarLoQueNadieReferencia(fusionado, publicados, { ahora }), { borrados: [], publicados });
    if (catalogo.retirados.length > 0) {
      log(`aviso: el bucket no tenía catálogo: esta corrida no borra nada y los ${catalogo.retirados.length} archivos que el catálogo no referencia quedan retirados desde hoy, con su gracia de ${DIAS_DE_GRACIA} días`);
    }
    return { borrar: [], catalogo };
  }
  const delNivel = publicados.filter((a) => a.ruta.startsWith(`paquetes/${nivel}/`));
  const borrar = obsoletos(delNivel, fusionado, { ahora });
  return { borrar, catalogo: podarRetirados(fusionado, { borrados: borrar, publicados }) };
}

/**
 * Publica las ciudades de `ciudades` (las de public.ciudad que tienen rectángulo, ver ambito.mjs:
 * `{ ciudad_id, slug, nombre, bbox }`) y deja el catálogo al día. `estiloVersion`: la versión del estilo
 * que se acaba de subir; si no viene, se conserva la del catálogo publicado (y si no hay, no se publica:
 * antes va el estilo). `dryRun`: hace todo menos escribir en el bucket.
 *
 * `ciudadesEnBase`: todas las filas de public.ciudad, **de todos los países** (opcional; `leerCiudades({ pais: null })`).
 * Con ellas se avisa de los paquetes que el catálogo ya tenía y esta corrida no publica (la ciudad se dio de
 * baja o perdió su rectángulo): se conservan, retirarlos es una decisión de producto. Y se detecta el choque
 * entre países: si una ciudad que se publica daría el mismo paquete (`ciudad-<slug>`) que el de OTRA ciudad
 * viva del catálogo (p. ej. un «San José» de otro país), se corta antes de subir nada. `avisar: false` apaga
 * solo los avisos (una corrida parcial, `--ciudad`, no los da); el choque se mira siempre.
 *
 * `quitarIds`: ids de paquete (`ciudad-<slug>`) que se sacan del catálogo a propósito (`--quitar`); sus archivos
 * quedan en `retirados` y se borran a los 7 días. Solo se puede quitar un paquete que el catálogo ya tiene y
 * que esta corrida no vuelve a publicar: se mira ANTES de subir nada.
 */
export async function publicarCiudades({
  storage,
  ciudades,
  extraer,
  tmp,
  build,
  estiloVersion,
  ahora = ahoraIso(),
  dryRun = false,
  log = () => {},
  limites,
  ciudadesEnBase,
  avisar = true,
  quitarIds = [],
}) {
  // Todo lo que puede impedir publicar se mira ANTES de subir un solo archivo.
  const sinAmbito = ciudades.filter((c) => !c.ciudad_id);
  if (!dryRun && sinAmbito.length > 0) {
    throw new Error(
      `Falta el ciudad_id (public.ciudad) de ${sinAmbito.map((c) => c.slug).join(', ')}: un paquete de ciudad sin ambito_id no lo encuentra la app. No se subió nada.`,
    );
  }
  const previo = await storage.bajarJson(RUTA_CATALOGO);
  if (!estiloVersion && !previo?.estilo?.version) {
    throw new Error('El catálogo del bucket no tiene la versión del estilo: publicá el estilo primero (--solo estilo, o todo). No se subió nada.');
  }
  const aQuitar = [...new Set(quitarIds)];
  const deCiudad = (previo?.paquetes ?? []).filter((p) => p.nivel === 'ciudad').map((p) => p.id);
  const desconocidos = aQuitar.filter((id) => !deCiudad.includes(id));
  if (desconocidos.length > 0) {
    throw new Error(
      `El catálogo no tiene un paquete de ciudad ${desconocidos.map((id) => `«${id}»`).join(', ')} (los que tiene: ${deCiudad.join(', ') || 'ninguno'}). No se subió nada.`,
    );
  }
  const siguenPublicandose = aQuitar.filter((id) => ciudades.some((c) => `ciudad-${c.slug}` === id));
  if (siguenPublicandose.length > 0) {
    throw new Error(
      `${siguenPublicandose.join(', ')} se sigue publicando: su ciudad tiene rectángulo en public.ciudad. ` +
        'Para retirarla, primero dala de baja o sacale el rectángulo (docs/guia-carga-manual.md § 2). No se subió nada.',
    );
  }
  if (ciudadesEnBase) {
    const vivas = new Set(ciudadesEnBase.map((f) => f.id));
    const choques = ciudades.flatMap((c) => {
      const del = (previo?.paquetes ?? []).find((p) => p.nivel === 'ciudad' && p.id === `ciudad-${c.slug}` && p.ambito_id !== c.ciudad_id);
      // Si la dueña del paquete ya no está viva, el paquete es de la ciudad nueva (como un renombre): no hay choque.
      // Tampoco si la dueña se publica en esta misma corrida con otro slug (se renombró): su paquete viejo se
      // retira por `renombrados` y el nombre queda libre para la otra ciudad (o para el intercambio de nombres).
      const sePublicaConOtroSlug = del && ciudades.some((o) => o.ciudad_id === del.ambito_id);
      return del && !sePublicaConOtroSlug && vivas.has(del.ambito_id) ? [{ paquete: del, ciudad: c }] : [];
    });
    if (choques.length > 0) {
      throw new Error(
        choques
          .map(
            ({ paquete, ciudad }) =>
              `El paquete «${paquete.id}» del catálogo es de la ciudad ${paquete.ambito_id}, que sigue viva, y la ciudad ${ciudad.ciudad_id} («${ciudad.nombre}») daría el mismo paquete: una pisaría a la otra. ` +
              'Cambiá el nombre de una de las dos en public.ciudad para que el paquete sea distinto. ',
          )
          .join('') + 'No se subió nada.',
      );
    }
  }
  if (ciudadesEnBase && avisar) {
    // Las ciudades que se publican solo en parte (--ciudad) no se avisan: el aviso es de la corrida completa.
    // Los paquetes que esta corrida saca a propósito no se avisan: ya no están.
    const sinLosQuitados = previo && { ...previo, paquetes: previo.paquetes.filter((p) => !aQuitar.includes(p.id)) };
    for (const aviso of avisosDeCiudades(sinLosQuitados, ciudadesEnBase)) log(`aviso: ${aviso}`);
  }
  for (const id of aQuitar) log(`${id}: se saca del catálogo a pedido; sus archivos se borran a los ${DIAS_DE_GRACIA} días`);
  const nuevos = [];

  // Una ciudad que cambió de nombre cambia de slug, y su paquete de `id` nuevo reemplaza al viejo (el mismo
  // ambito_id no puede estar en dos paquetes: la app elegiría uno cualquiera).
  const renombrados = (previo?.paquetes ?? [])
    .filter((p) => p.nivel === 'ciudad' && ciudades.some((c) => c.ciudad_id === p.ambito_id && `ciudad-${c.slug}` !== p.id))
    .map((p) => p.id);
  const quitar = [...new Set([...renombrados, ...aQuitar])];

  for (const ciudad of ciudades) {
    nuevos.push(
      await publicarUnPaquete({
        storage,
        previo,
        nivel: 'ciudad',
        clave: ciudad.slug,
        ambitoId: ciudad.ciudad_id,
        nombre: ciudad.nombre,
        bbox: ciudad.bbox,
        extraer,
        tmp,
        build,
        ahora,
        dryRun,
        log,
        limites,
      }),
    );
  }

  const fusionado = fusionar(previo, nuevos, { quitar, ahora, estiloVersion });
  const erroresFusionado = validar(fusionado, { exigirAmbito: !dryRun });
  if (erroresFusionado.length > 0) throw new Error(`El catálogo no es válido:\n  ${erroresFusionado.join('\n  ')}`);

  if (dryRun) {
    log(`[dry-run] catálogo con ${fusionado.paquetes.length} paquetes, no se sube`);
    return { catalogo: fusionado, borrados: [] };
  }

  // Qué se puede borrar se decide ANTES de subir el catálogo, para que el catálogo que se publica ya
  // no recuerde como «retirado» lo que se va a borrar. Si el borrado falla, esos archivos quedan sin
  // fecha de retiro y la próxima corrida los junta por su fecha de subida (ya vieja).
  // Los archivos de todos los niveles del catálogo (para no perder la fecha de retiro de los otros), pero se borra
  // solo lo de `paquetes/ciudad`. Los paquetes de zona no están en el catálogo, viven en `zonas/` y los limpia zonas.mjs.
  const publicados = await listarPaquetes(storage);
  const { borrar, catalogo } = decidirBorrado({ previo, fusionado, publicados, nivel: 'ciudad', ahora, log });
  const errores = validar(catalogo);
  if (errores.length > 0) throw new Error(`El catálogo no es válido:\n  ${errores.join('\n  ')}`);

  await subirCatalogo(storage, catalogo);
  log(`catálogo publicado: ${catalogo.paquetes.map((p) => p.id).join(', ')}`);
  if (catalogo.retirados.length > 0) {
    log(`retirados, con su período de gracia de ${DIAS_DE_GRACIA} días: ${catalogo.retirados.map((r) => `${r.archivo} (desde ${r.desde})`).join(', ')}`);
  }

  await storage.borrar(borrar);
  if (borrar.length > 0) log(`borrados (más de ${DIAS_DE_GRACIA} días fuera del catálogo): ${borrar.join(', ')}`);
  return { catalogo, borrados: borrar };
}

/**
 * Publica los paquetes de un nivel amplio: los 19 departamentos (`nivel: 'departamento'`) o todo Uruguay
 * (`nivel: 'uruguay'`). Lo que se corta sale de la lista fija de `datos/uruguay-osm.json` (uruguay.mjs:
 * `departamentosPublicables` y `uruguayPublicable`), no de `public.ciudad`: «Lista fija con el publicador»
 * (decisión de Cristian del 23/10, «Área depto», backend-supabase#68).
 *
 * `ambitos`: `[{ slug, ambito_id, nombre, bbox }]`. El `ambito_id` del departamento es su nombre normalizado; el de
 * Uruguay no existe. Mismo orden y mismas garantías que `publicarCiudades`: se mira todo antes de subir, el
 * catálogo va último y los archivos que dejaron de estar en él se borran a los 7 días.
 *
 * `limites` (`planificar`): sin `maxBytes`, el tope es el del nivel, 50 MB por archivo (el del plan Free). Decisión
 * de Cristian del 30/11, «Límite Pro» (backend-supabase#68): cada departamento sale en un archivo (si no entra, falla
 * sin subir nada) y todo Uruguay sale partido en archivos de hasta 50 MB (`paquetes/uruguay/uruguay.parteNdeM.*`),
 * que la app baja y junta. Uruguay en un solo archivo, con el bucket a 2 GiB y el plan Pro, es de backend-supabase#328.
 */
export async function publicarAmplios({
  storage,
  nivel,
  ambitos,
  extraer,
  tmp,
  build,
  estiloVersion,
  ahora = ahoraIso(),
  dryRun = false,
  log = () => {},
  limites,
}) {
  if (nivel !== 'departamento' && nivel !== 'uruguay') throw new Error(`El nivel ${JSON.stringify(nivel)} no es amplio: usá departamento o uruguay. No se subió nada.`);
  if (nivel === 'uruguay' && ambitos.length !== 1) throw new Error('Hay un solo paquete de todo Uruguay. No se subió nada.');
  if (nivel === 'uruguay' && ambitos[0].ambito_id) throw new Error('El paquete de todo Uruguay no lleva ambito_id. No se subió nada.');
  const sinAmbito = nivel === 'departamento' ? ambitos.filter((a) => !a.ambito_id) : [];
  if (sinAmbito.length > 0) {
    throw new Error(`Falta el ambito_id de ${sinAmbito.map((a) => a.slug).join(', ')}: la app no encuentra un departamento sin él. No se subió nada.`);
  }
  const previo = await storage.bajarJson(RUTA_CATALOGO);
  if (!estiloVersion && !previo?.estilo?.version) {
    throw new Error('El catálogo del bucket no tiene la versión del estilo: publicá el estilo primero (--solo estilo, o todo). No se subió nada.');
  }

  const nuevos = [];
  for (const ambito of ambitos) {
    nuevos.push(
      await publicarUnPaquete({
        storage,
        previo,
        nivel,
        clave: ambito.slug,
        ambitoId: ambito.ambito_id,
        nombre: ambito.nombre,
        bbox: ambito.bbox,
        extraer,
        tmp,
        build,
        ahora,
        dryRun,
        log,
        limites,
      }),
    );
  }

  const maxBytes = limites?.maxBytes;
  const fusionado = fusionar(previo, nuevos, { ahora, estiloVersion });
  const erroresFusionado = validar(fusionado, { maxBytes });
  if (erroresFusionado.length > 0) throw new Error(`El catálogo no es válido:\n  ${erroresFusionado.join('\n  ')}`);

  if (dryRun) {
    log(`[dry-run] catálogo con ${fusionado.paquetes.length} paquetes, no se sube`);
    return { catalogo: fusionado, borrados: [] };
  }

  const publicados = await listarPaquetes(storage);
  const { borrar, catalogo } = decidirBorrado({ previo, fusionado, publicados, nivel, ahora, log });
  const errores = validar(catalogo, { maxBytes });
  if (errores.length > 0) throw new Error(`El catálogo no es válido:\n  ${errores.join('\n  ')}`);

  await subirCatalogo(storage, catalogo);
  log(`catálogo publicado: ${catalogo.paquetes.map((p) => p.id).join(', ')}`);
  await storage.borrar(borrar);
  if (borrar.length > 0) log(`borrados (más de ${DIAS_DE_GRACIA} días fuera del catálogo): ${borrar.join(', ')}`);
  return { catalogo, borrados: borrar };
}

export { BUCKET };
