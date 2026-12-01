import {
  type Agregadores,
  agregadoresDe,
  type Calendario,
  type Cifra,
  CIFRA_SIN_DATOS,
  cifrasDeVisitasEn,
  cifrasDeVisitasEnUnTramo,
  type ClaveDeColumna,
  type ColportorDelReporte,
  compararCon,
  crearCalendario,
  formatearCifra,
  formatearVisitas,
  type Granularidad,
  type Medida,
  type MedidaDeVisitas,
  type Periodo,
  periodosDe,
  type Tendencia,
  tendenciaDe,
  tendenciaDeVisitas,
  ultimoDatoAntesDe,
  valorDeVisitas,
} from "./calculo.ts";
import { ROTULO_DE_COLUMNA } from "./columnas.ts";
import type { CiudadDelReporte, DatosDelReporte } from "./datos.ts";
import { diaYMes, type Fecha } from "./fechas.ts";

/**
 * Todo lo que muestra la vista 32 para un ámbito y una agrupación, armado con los mismos nombres, textos y cuentas que
 * el panel (`armado.ts`, `ambito.ts` y `metricas.ts` de front-coordinadores-web): el informe dice lo mismo que la
 * pantalla. Nunca lleva datos de clientes: solo el nombre del colportor y totales.
 */

/** Qué mira el reporte: todas las ciudades, un departamento, una ciudad o un colportor. */
export type Ambito =
  | { tipo: "todas" }
  | { tipo: "departamento"; departamento: string }
  | { tipo: "ciudad"; ciudadId: string }
  | { tipo: "colportor"; colportorId: string };

export interface AmbitoResuelto {
  ciudades: CiudadDelReporte[];
  /** Si se eligió un colportor: él y su ciudad. */
  colportor: { colportor: ColportorDelReporte; ciudad: CiudadDelReporte } | null;
  colportores: ColportorDelReporte[];
  titulo: string;
}

export function pluralColportores(cantidad: number): string {
  return `${cantidad} ${cantidad === 1 ? "colportor" : "colportores"}`;
}

/** Un ámbito que ya no existe en los datos (la ciudad o el colportor desaparecieron) vuelve a «todas», como en el panel. */
export function resolverAmbito(datos: DatosDelReporte, ambito: Ambito): AmbitoResuelto {
  const todas = (): AmbitoResuelto => ({
    ciudades: datos.ciudades,
    colportor: null,
    colportores: datos.ciudades.flatMap((c) => c.colportores),
    titulo: "Todas las ciudades",
  });

  if (ambito.tipo === "departamento") {
    const ciudades = datos.ciudades.filter((c) => c.departamento === ambito.departamento);
    if (ciudades.length === 0) return todas();
    return {
      ciudades,
      colportor: null,
      colportores: ciudades.flatMap((c) => c.colportores),
      titulo: `Departamento ${ambito.departamento}`,
    };
  }

  if (ambito.tipo === "ciudad") {
    const ciudad = datos.ciudades.find((c) => c.id === ambito.ciudadId);
    if (!ciudad) return todas();
    return { ciudades: [ciudad], colportor: null, colportores: ciudad.colportores, titulo: ciudad.nombre };
  }

  if (ambito.tipo === "colportor") {
    for (const ciudad of datos.ciudades) {
      const colportor = ciudad.colportores.find((c) => c.id === ambito.colportorId);
      if (colportor) {
        return {
          ciudades: [ciudad],
          colportor: { colportor, ciudad },
          colportores: [colportor],
          titulo: colportor.nombre,
        };
      }
    }
  }

  return todas();
}

export interface BarraDeCifra {
  rotulo: string;
  /** Alto relativo (0 a 1) respecto de la barra más alta de la tarjeta. */
  proporcion: number;
  sinDatos: boolean;
  enCurso: boolean;
}

export interface TarjetaArmada {
  clave: Medida;
  etiqueta: string;
  valor: string;
  tendencia: Tendencia | null;
  nota: string;
  campania: string;
  barras: BarraDeCifra[];
}

export interface CeldaDeTabla {
  clave: ClaveDeColumna;
  valor: string;
  sinDatos: boolean;
  tendencia: Tendencia | null;
}

export type FilaDeTabla =
  | { tipo: "grupo"; nombre: string; detalle: string }
  | { tipo: "fila"; nombre: string; nota: string | null; celdas: CeldaDeTabla[] };

export interface ReporteArmado {
  titulo: string;
  subtitulo: string;
  /** El período que se mira y contra cuál se compara: «S7 contra S6». Vacío si todavía no hay un período completo. */
  periodo: string;
  /**
   * Los rótulos de las columnas pedidas con `columnas` que el informe todavía no arma (decisión del 30/11, backend-supabase#325):
   * el PDF lo dice al pie de la tabla. Ausente si no falta ninguna.
   */
  columnasSinArmar?: string[];
  /** Con un colportor elegido: la ciudad y el departamento en el filtro «Ver». */
  vistaElegida: string | null;
  tarjetas: TarjetaArmada[];
  tabla: {
    descripcion: string;
    primeraColumna: string;
    columnas: { clave: ClaveDeColumna; encabezado: string }[];
    filas: FilaDeTabla[];
  };
}

interface DefinicionDeCifra {
  clave: ClaveDeColumna;
  /** Encabezado de la columna de la tabla. */
  columna: string;
  /** Nombre en la tarjeta (en mayúsculas) y en la frase del gráfico; `null` si no tiene tarjeta (el monto va con las ventas). */
  tarjeta: { etiqueta: string } | null;
  /** Cómo se nombra en la descripción de la tabla. */
  nombre: string;
}

/**
 * Las cifras que la vista muestra, en el orden del diseño (vista 32 · K, el orden del embudo: visitas, casas, presentaciones,
 * ventas). Las de casas (backend-supabase#331) son columnas de la tabla, sin tarjeta.
 */
const CIFRAS: DefinicionDeCifra[] = [
  { clave: "horas", columna: "HORAS", tarjeta: { etiqueta: "HORAS" }, nombre: "horas" },
  { clave: "visitas", columna: "VISITAS", tarjeta: null, nombre: "visitas" },
  { clave: "casas", columna: "CASAS", tarjeta: null, nombre: "casas" },
  {
    clave: "presentaciones",
    columna: "PRESENTACIONES",
    tarjeta: { etiqueta: "PRESENTACIONES" },
    nombre: "presentaciones",
  },
  { clave: "porcentajeRechazo", columna: "% RECHAZO", tarjeta: null, nombre: "% de rechazo" },
  { clave: "porcentajeNoContesta", columna: "% NO CONTESTA", tarjeta: null, nombre: "% de no contesta" },
  { clave: "ventas", columna: "VENTAS", tarjeta: { etiqueta: "VENTAS" }, nombre: "ventas" },
  { clave: "bonificables", columna: "BONIFICABLES", tarjeta: null, nombre: "bonificables" },
  { clave: "monto", columna: "MONTO", tarjeta: null, nombre: "monto" },
];

const MEDIDAS_DE_VISITAS: readonly string[] = [
  "visitas",
  "casas",
  "porcentajeRechazo",
  "porcentajeNoContesta",
  "bonificables",
];

function esMedidaDeVisitas(clave: ClaveDeColumna): clave is MedidaDeVisitas {
  return MEDIDAS_DE_VISITAS.includes(clave);
}

/** Lo que se ve en la celda de una cifra de casas de un colportor en un período (el diseño: «—» sin visitas, no un cero). */
function celdaDeVisitas(
  colportor: ColportorDelReporte,
  granularidad: Granularidad,
  dias: string[],
  clave: MedidaDeVisitas,
): { valor: string; sinDatos: boolean } {
  const cifras = cifrasDeVisitasEn(colportor, granularidad, dias);
  return { valor: formatearVisitas(cifras, clave), sinDatos: valorDeVisitas(cifras, clave) === null };
}

/** La tendencia de una cifra de casas del período `diasActual` contra el `diasBase` (`null` si no hay período anterior). */
function tendenciaDeCelda(
  colportor: ColportorDelReporte,
  propios: Agregadores,
  granularidad: Granularidad,
  diasActual: string[],
  diasBase: string[] | null,
  clave: MedidaDeVisitas,
  baseParcial = false,
): Tendencia | null {
  if (baseParcial) {
    // El mes en curso se compara con el mes anterior hasta el mismo día: solo se arma lo que se suma por día (visitas y
    // bonificables, de las filas por día); las casas y los porcentajes no se pueden armar para ese tramo: sin tendencia.
    if (clave !== "visitas" && clave !== "bonificables") return null;
    if (diasBase === null) return null;
    return tendenciaDeVisitas(
      clave,
      { cifras: cifrasDeVisitasEn(colportor, granularidad, diasActual), horas: propios.horas(diasActual) },
      { cifras: cifrasDeVisitasEnUnTramo(colportor, diasBase), horas: propios.horas(diasBase) },
    );
  }
  return tendenciaDeVisitas(
    clave,
    { cifras: cifrasDeVisitasEn(colportor, granularidad, diasActual), horas: propios.horas(diasActual) },
    diasBase === null
      ? null
      : { cifras: cifrasDeVisitasEn(colportor, granularidad, diasBase), horas: propios.horas(diasBase) },
  );
}

export const ETIQUETA_DE_GRANULARIDAD: Record<Granularidad, string> = { dia: "Días", semana: "Semanas", mes: "Meses" };
const NOMBRE_DE_GRANULARIDAD: Record<Granularidad, string> = { dia: "día", semana: "semana", mes: "mes" };
const PRIMERA_COLUMNA_DEL_COLPORTOR: Record<Granularidad, string> = { dia: "DÍA", semana: "SEMANA", mes: "MES" };

function listarNombres(cifras: DefinicionDeCifra[]): string {
  const nombres = cifras.map((c) => c.nombre);
  if (nombres.length <= 1) return nombres.join("");
  return `${nombres.slice(0, -1).join(", ")} y ${nombres[nombres.length - 1]}`;
}

function capitalizar(texto: string): string {
  return texto.charAt(0).toUpperCase() + texto.slice(1);
}

export function textoSinDatosDesde(fecha: Fecha): string {
  return `sin datos desde el ${diaYMes(fecha)}`;
}

export function armarReporte(datos: DatosDelReporte, ambito: Ambito, granularidad: Granularidad): ReporteArmado {
  const resuelto = resolverAmbito(datos, ambito);
  const calendario = crearCalendario(datos.inicioCampania, datos.hoy, datos.finCampania);
  const elegido = resuelto.colportor;
  // Una cifra de varios colportores se muestra entera; la de uno solo, con un decimal.
  const esTotal = elegido === null;

  const periodos = periodosDe(granularidad, calendario);
  const agregadores = agregadoresDe(resuelto.colportores);
  const tarjetas = CIFRAS.flatMap((cifra) => {
    const tarjeta = esMedidaDeVisitas(cifra.clave)
      ? null
      : armarTarjeta(cifra, cifra.clave, agregadores, granularidad, calendario, periodos, esTotal);
    return tarjeta ? [tarjeta] : [];
  });

  // Qué período se compara no depende de la cifra: sale de los días y las semanas del calendario.
  const comparacion = compararCon(granularidad, agregadores.horas, calendario);
  const rotuloActual = comparacion?.rotulo ?? null;
  const frasePeriodo = comparacion ? [comparacion.rotulo, comparacion.contra].filter(Boolean).join(" ") : "";

  const unaCiudad = resuelto.ciudades.length === 1 ? resuelto.ciudades[0] : null;
  const ubicacion = elegido
    ? [elegido.ciudad.nombre, elegido.ciudad.departamento ? `Departamento ${elegido.ciudad.departamento}` : null]
      .filter(Boolean)
      .join(" · ")
    : [
      unaCiudad?.departamento ? `Departamento ${unaCiudad.departamento}` : null,
      pluralColportores(resuelto.colportores.length),
    ]
      .filter(Boolean)
      .join(" · ");

  const nombres = listarNombres(CIFRAS);
  let filas: FilaDeTabla[];
  let primeraColumna: string;
  let descripcion: string;

  if (elegido) {
    descripcion = `${capitalizar(nombres)} de ${elegido.colportor.nombre} por ${NOMBRE_DE_GRANULARIDAD[granularidad]}`;
    primeraColumna = PRIMERA_COLUMNA_DEL_COLPORTOR[granularidad];
    const propios = agregadoresDe([elegido.colportor]);
    // Las cifras de casas no se arman por día: van aparte (`celdaDeVisitas`).
    const cifrasDePeriodos = periodos.map((p) =>
      CIFRAS.map((c) => (esMedidaDeVisitas(c.clave) ? CIFRA_SIN_DATOS : propios[c.clave](p.dias)))
    );
    filas = periodos.map((p, i) => {
      const sinDatos = !propios.horas(p.dias).hayDatos;
      const ultimo = sinDatos ? ultimoDatoAntesDe(elegido.colportor, p.inicio) : null;
      return {
        tipo: "fila",
        nombre: granularidad === "semana" ? `${p.rotulo} · ${p.detalle}` : p.detalle,
        nota: sinDatos
          ? (ultimo ? `sin datos · últimos datos el ${diaYMes(ultimo)}` : "sin datos")
          : p.enCurso
          ? "en curso"
          : null,
        celdas: CIFRAS.map((c, k): CeldaDeTabla => {
          if (esMedidaDeVisitas(c.clave)) {
            const celda = celdaDeVisitas(elegido.colportor, granularidad, p.dias, c.clave);
            return {
              clave: c.clave,
              ...celda,
              tendencia: i > 0 && !p.enCurso
                ? tendenciaDeCelda(elegido.colportor, propios, granularidad, p.dias, periodos[i - 1].dias, c.clave)
                : null,
            };
          }
          const cifra = cifrasDePeriodos[i][k];
          return {
            clave: c.clave,
            valor: formatearCifra(cifra, false, c.clave),
            sinDatos: !cifra.hayDatos,
            // Cada fila compara con la anterior; la que está en curso no lleva tendencia.
            tendencia: i > 0 && !p.enCurso ? tendenciaDe(cifra, cifrasDePeriodos[i - 1][k]) : null,
          };
        }),
      };
    });
  } else {
    descripcion = `${capitalizar(nombres)} por colportor, ${NOMBRE_DE_GRANULARIDAD[granularidad]}`;
    primeraColumna = rotuloActual ? `COLPORTOR · ${rotuloActual.toUpperCase()}` : "COLPORTOR";
    filas = [];
    for (const ciudad of resuelto.ciudades) {
      if (resuelto.ciudades.length > 1) {
        filas.push({ tipo: "grupo", nombre: ciudad.nombre, detalle: pluralColportores(ciudad.colportores.length) });
      }
      for (const colportor of ciudad.colportores) {
        const propios = agregadoresDe([colportor]);
        const comparaciones = CIFRAS.map((c) =>
          esMedidaDeVisitas(c.clave) ? null : compararCon(granularidad, propios[c.clave], calendario)
        );
        const periodoActual = compararCon(granularidad, propios.horas, calendario);
        const horas = periodoActual?.actual ?? CIFRA_SIN_DATOS;
        filas.push({
          tipo: "fila",
          nombre: colportor.nombre,
          nota: horas.hayDatos
            ? null
            : colportor.sinDatosDesde
            ? textoSinDatosDesde(colportor.sinDatosDesde)
            : "sin datos",
          celdas: CIFRAS.map((c, k): CeldaDeTabla => {
            if (esMedidaDeVisitas(c.clave)) {
              // Sin un período completo no hay de dónde sacar la cifra: «—».
              if (!periodoActual) return { clave: c.clave, valor: "—", sinDatos: true, tendencia: null };
              return {
                clave: c.clave,
                ...celdaDeVisitas(colportor, granularidad, periodoActual.diasActual, c.clave),
                tendencia: tendenciaDeCelda(
                  colportor,
                  propios,
                  granularidad,
                  periodoActual.diasActual,
                  periodoActual.diasBase,
                  c.clave,
                  periodoActual.baseParcial,
                ),
              };
            }
            const propia = comparaciones[k];
            const actual = propia?.actual ?? CIFRA_SIN_DATOS;
            return {
              clave: c.clave,
              valor: formatearCifra(actual, false, c.clave),
              sinDatos: !actual.hayDatos,
              tendencia: propia ? tendenciaDe(propia.actual, propia.base) : null,
            };
          }),
        });
      }
    }
  }

  return {
    titulo: resuelto.titulo,
    subtitulo: [ubicacion, frasePeriodo].filter(Boolean).join(" · "),
    periodo: frasePeriodo,
    vistaElegida: elegido ? `${elegido.colportor.nombre} (${elegido.ciudad.nombre})` : null,
    tarjetas,
    tabla: {
      descripcion,
      primeraColumna,
      columnas: CIFRAS.map((c) => ({ clave: c.clave, encabezado: c.columna })),
      filas,
    },
  };
}

/** La tarjeta de una cifra, o nada si esa cifra no tiene tarjeta (el monto va dentro de la de ventas). */
function armarTarjeta(
  cifra: DefinicionDeCifra,
  clave: Medida,
  agregadores: Agregadores,
  granularidad: Granularidad,
  calendario: Calendario,
  periodos: Periodo[],
  esTotal: boolean,
): TarjetaArmada | null {
  if (!cifra.tarjeta) return null;
  const agregar = agregadores[clave];
  const comparacion = compararCon(granularidad, agregar, calendario);
  const cifrasDePeriodos: Cifra[] = periodos.map((p) => agregar(p.dias));

  const maximo = Math.max(1, ...cifrasDePeriodos.filter((c) => c.hayDatos).map((c) => c.valor));
  const barras: BarraDeCifra[] = periodos.map((p, i) => ({
    rotulo: p.rotulo,
    proporcion: cifrasDePeriodos[i].valor / maximo,
    sinDatos: !cifrasDePeriodos[i].hayDatos,
    enCurso: p.enCurso,
  }));

  const nota = !comparacion
    ? "Todavía no hay un período completo"
    : comparacion.actual.hayDatos
    ? [comparacion.rotulo, comparacion.contra].filter(Boolean).join(" · ")
    : `${comparacion.rotulo}: sin datos`;

  const deLaCampania = agregar(calendario.diasHabiles);
  // Las ventas de la campaña van con lo que sumaron en $U.
  const montoDeLaCampania = clave === "ventas" ? agregadores.monto(calendario.diasHabiles) : CIFRA_SIN_DATOS;
  const campania = [
    `Campaña: ${formatearCifra(deLaCampania, true, clave)}`,
    montoDeLaCampania.hayDatos ? formatearCifra(montoDeLaCampania, true, "monto") : null,
  ]
    .filter(Boolean)
    .join(" · ");

  return {
    clave,
    etiqueta: cifra.tarjeta.etiqueta,
    valor: comparacion ? formatearCifra(comparacion.actual, esTotal, clave) : "—",
    tendencia: comparacion ? tendenciaDe(comparacion.actual, comparacion.base) : null,
    nota,
    campania,
    barras,
  };
}

/**
 * El reporte con solo las columnas que el panel tiene en pantalla, en su orden (backend-supabase#325, HU-REP-005: «el PDF sale
 * con las columnas que se ven»). El informe arma las nueve de la tabla (horas, visitas, casas, presentaciones, % de rechazo, % de
 * no contesta, ventas, bonificables y monto); una columna conocida que todavía no arma (% por cobrar, días trabajados, promedio,
 * acompañamientos) se salta sin error pero se nombra al pie. Si no queda ninguna, o no se pidió ninguna, salen todas: nunca una
 * tabla vacía. Las tarjetas no cambian.
 */
export function soloLasColumnas(reporte: ReporteArmado, columnas: readonly string[] | null): ReporteArmado {
  if (!columnas || columnas.length === 0) return reporte;
  const disponibles = new Map(reporte.tabla.columnas.map((c) => [c.clave as string, c]));
  const elegidas = columnas.flatMap((clave) => {
    const columna = disponibles.get(clave);
    return columna ? [columna] : [];
  });
  // Lo que se pidió y el informe todavía no arma: el PDF lo nombra, no lo calla.
  const sinArmar = columnas
    .filter((c) => !disponibles.has(c))
    .map((c) => ROTULO_DE_COLUMNA[c as keyof typeof ROTULO_DE_COLUMNA] ?? c);
  const aviso = sinArmar.length > 0 ? { columnasSinArmar: sinArmar } : {};
  if (elegidas.length === 0) return { ...reporte, ...aviso };
  const claves = elegidas.map((c) => c.clave);
  // La descripción (para quien lee el documento sin mirar la pantalla) nombra solo las cifras que quedan, en su orden.
  const todas = capitalizar(listarNombres(CIFRAS));
  const quedan = capitalizar(listarNombres(claves.flatMap((clave) => CIFRAS.filter((c) => c.clave === clave))));
  const descripcion = reporte.tabla.descripcion.startsWith(todas)
    ? quedan + reporte.tabla.descripcion.slice(todas.length)
    : reporte.tabla.descripcion;
  return {
    ...reporte,
    ...aviso,
    tabla: {
      ...reporte.tabla,
      descripcion,
      columnas: elegidas,
      filas: reporte.tabla.filas.map((fila) =>
        fila.tipo === "fila"
          ? { ...fila, celdas: claves.map((clave) => fila.celdas.find((c) => c.clave === clave)!) }
          : fila
      ),
    },
  };
}
