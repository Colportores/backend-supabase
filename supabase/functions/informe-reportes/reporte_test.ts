import { assertEquals, assertExists } from "@std/assert";

import { colportorQueTrabaja, type Mundo, mundoVacio, rpcDe, uuid } from "./apoyo.ts";
import { type DatosDelReporte, leerDatos } from "./datos.ts";
import type { Granularidad } from "./calculo.ts";
import { armarReporte, type FilaDeTabla, type ReporteArmado, soloLasColumnas } from "./reporte.ts";

const HOY = "2026-10-21";
const RIVERA = uuid(10);
const ARTIGAS = uuid(11);

function mundo(): Mundo {
  const beto = colportorQueTrabaja(2, "Beto", "Álvarez", "2026-10-05", "2026-10-20");
  // La segunda semana (12 a 17/10) trabajó la mitad de las horas.
  for (let d = 12; d <= 17; d++) beto.horas![`2026-10-${d}`] = 3;
  return mundoVacio({
    colportores: [
      colportorQueTrabaja(1, "Ana", "Pérez", "2026-10-05", "2026-10-20"),
      beto,
      colportorQueTrabaja(3, "Carla", "Mora", "2026-10-05", "2026-10-20", {
        ciudadId: ARTIGAS,
        ciudadNombre: "Artigas",
      }),
    ],
    departamentos: { [RIVERA]: "Rivera", [ARTIGAS]: "Artigas" },
  });
}

async function datos(m: Mundo = mundo(), hoy = HOY, granularidad: Granularidad = "semana"): Promise<DatosDelReporte> {
  const resultado = await leerDatos(rpcDe(m).llamar, null, hoy, granularidad);
  assertExists(resultado);
  return resultado;
}

const filasDe = (r: ReporteArmado) =>
  r.tabla.filas.filter((f): f is Extract<FilaDeTabla, { tipo: "fila" }> => f.tipo === "fila");

Deno.test("reporte · todas las ciudades por semana: tarjetas, tendencia y totales de la campaña", async () => {
  const r = armarReporte(await datos(), { tipo: "todas" }, "semana");
  assertEquals(r.titulo, "Todas las ciudades");
  assertEquals(r.subtitulo, "3 colportores · S2 contra S1");
  assertEquals(r.periodo, "S2 contra S1");
  assertEquals(r.vistaElegida, null);
  assertEquals(r.tarjetas.map((t) => t.etiqueta), ["HORAS", "PRESENTACIONES", "VENTAS"]);

  const [horas, presentaciones, ventas] = r.tarjetas;
  // S2: Ana 36 + Carla 36 + Beto 18; S1: 3 × 36.
  assertEquals(horas.valor, "90");
  assertEquals(horas.tendencia, { sentido: "baja", texto: "17%" });
  assertEquals(horas.nota, "S2 · contra S1");
  assertEquals(horas.campania, "Campaña: 234");
  assertEquals(presentaciones.valor, "90");
  assertEquals(presentaciones.tendencia, { sentido: "igual", texto: "= 0%" });
  assertEquals(ventas.valor, "36");
  // Las ventas de la campaña llevan lo que sumaron en $U (150.000 centavos = $U 1.500 por colportor y día).
  assertEquals(ventas.campania, "Campaña: 84 · $U 63.000");

  // Un gráfico con una barra por semana; la que está en curso, marcada.
  assertEquals(horas.barras.map((b) => b.rotulo), ["S1", "S2", "S3"]);
  assertEquals(horas.barras.map((b) => b.enCurso), [false, false, true]);
  assertEquals(Math.max(...horas.barras.map((b) => b.proporcion)), 1);
});

Deno.test("reporte · la tabla agrupa por ciudad cuando hay más de una y lista a cada colportor con su nombre", async () => {
  const r = armarReporte(await datos(), { tipo: "todas" }, "semana");
  assertEquals(r.tabla.primeraColumna, "COLPORTOR · S2");
  assertEquals(r.tabla.columnas.map((c) => c.encabezado), [
    "HORAS",
    "VISITAS",
    "CASAS",
    "PRESENTACIONES",
    "% RECHAZO",
    "% NO CONTESTA",
    "VENTAS",
    "BONIFICABLES",
    "MONTO",
  ]);
  assertEquals(r.tabla.filas.map((f) => (f.tipo === "grupo" ? `[${f.nombre}] ${f.detalle}` : f.nombre)), [
    "[Artigas] 1 colportor",
    "Carla Mora",
    "[Rivera] 2 colportores",
    "Beto Álvarez",
    "Ana Pérez",
  ]);
  const beto = filasDe(r).find((f) => f.nombre === "Beto Álvarez");
  // Beto trabajó la semana y no hay visitas suyas: 0 visitas y 0 casas, y los porcentajes sin casas sobre qué calcular: «—».
  assertEquals(beto?.celdas.map((c) => c.valor), ["18,0", "0", "0", "30", "—", "—", "12", "0", "$U 9.000"]);
  assertEquals(beto?.celdas[0].tendencia, { sentido: "baja", texto: "50%" });
  assertEquals(beto?.nota, null);
});

Deno.test("reporte · una ciudad: sin filas de grupo, con su departamento en el subtítulo", async () => {
  const r = armarReporte(await datos(), { tipo: "ciudad", ciudadId: RIVERA }, "semana");
  assertEquals(r.titulo, "Rivera");
  assertEquals(r.subtitulo, "Departamento Rivera · 2 colportores · S2 contra S1");
  assertEquals(r.tabla.filas.every((f) => f.tipo === "fila"), true);
  assertEquals(r.tarjetas[0].valor, "54");
});

Deno.test("reporte · un departamento", async () => {
  const r = armarReporte(await datos(), { tipo: "departamento", departamento: "Artigas" }, "semana");
  assertEquals(r.titulo, "Departamento Artigas");
  assertEquals(r.subtitulo, "Departamento Artigas · 1 colportor · S2 contra S1");
  assertEquals(filasDe(r).map((f) => f.nombre), ["Carla Mora"]);
});

Deno.test("reporte · un colportor: una fila por período, con un decimal y su ciudad", async () => {
  const r = armarReporte(await datos(), { tipo: "colportor", colportorId: uuid(101) }, "semana");
  assertEquals(r.titulo, "Ana Pérez");
  assertEquals(r.vistaElegida, "Ana Pérez (Rivera)");
  assertEquals(r.subtitulo, "Rivera · Departamento Rivera · S2 contra S1");
  assertEquals(r.tabla.primeraColumna, "SEMANA");
  assertEquals(
    r.tabla.descripcion,
    "Horas, visitas, casas, presentaciones, % de rechazo, % de no contesta, ventas, bonificables y monto de Ana Pérez por semana",
  );
  const filas = filasDe(r);
  assertEquals(filas.map((f) => f.nombre), ["S1 · 05/10", "S2 · 12/10", "S3 · 19/10"]);
  assertEquals(filas[0].celdas[0].valor, "36,0");
  assertEquals(filas[1].celdas[0].tendencia, { sentido: "igual", texto: "= 0%" });
  // La semana en curso se avisa y no lleva tendencia.
  assertEquals(filas[2].nota, "en curso");
  assertEquals(filas[2].celdas.every((c) => c.tendencia === null), true);
  assertEquals(filas[0].celdas[0].tendencia, null);
  assertEquals(r.tarjetas[0].valor, "36,0");
});

Deno.test("reporte · un ámbito que ya no existe vuelve a «todas las ciudades»", async () => {
  const d = await datos();
  for (
    const ambito of [
      { tipo: "ciudad", ciudadId: "no-existe" },
      { tipo: "colportor", colportorId: "no-existe" },
      { tipo: "departamento", departamento: "Salto" },
    ] as const
  ) {
    const r = armarReporte(d, ambito, "semana");
    assertEquals(r.titulo, "Todas las ciudades");
    assertEquals(r.vistaElegida, null);
    assertEquals(filasDe(r).length, 3);
  }
});

Deno.test("reporte · por día y por mes", async () => {
  const d = await datos(mundo(), "2026-11-10");
  const dia = armarReporte(d, { tipo: "todas" }, "dia");
  // Hoy es martes 10/11: el último día completo es ayer, el lunes 9.
  assertEquals(dia.periodo, "ayer contra el día anterior");
  assertEquals(dia.tarjetas[0].barras.length <= 14, true);

  const mes = armarReporte(d, { tipo: "todas" }, "mes");
  assertEquals(mes.periodo, "nov. a la fecha contra oct. a la misma fecha");
  assertEquals(mes.tarjetas[0].barras.map((b) => b.rotulo), ["Oct", "Nov"]);
});

Deno.test("reporte · quien dejó de mandar datos lo dice: «sin datos desde el…»", async () => {
  const m = mundo();
  m.colportores.push(colportorQueTrabaja(4, "Dani", "Núñez", "2026-10-05", "2026-10-14"));
  const r = armarReporte(await datos(m), { tipo: "todas" }, "dia");
  const dani = filasDe(r).find((f) => f.nombre === "Dani Núñez");
  assertEquals(dani?.nota, "sin datos desde el 14/10");
  assertEquals(dani?.celdas.map((c) => c.valor), ["—", "—", "—", "—", "—", "—", "—", "—", "—"]);
  assertEquals(dani?.celdas.every((c) => c.sinDatos && c.tendencia === null), true);
});

Deno.test("reporte · un inscripto sin ninguna jornada figura con guiones y «sin datos»", async () => {
  const m = mundo();
  m.colportores.push(
    colportorQueTrabaja(5, "Eva", "Rey", "2026-10-05", "2026-10-05", { horas: {}, ventas: {}, inscripto: true }),
  );
  const r = armarReporte(await datos(m), { tipo: "todas" }, "semana");
  const eva = filasDe(r).find((f) => f.nombre === "Eva Rey");
  assertEquals(eva?.nota, "sin datos");
  assertEquals(eva?.celdas[0].valor, "—");
});

Deno.test("reporte · un colportor sin datos en un período lo dice y recuerda cuándo fueron los últimos", async () => {
  const m = mundo();
  m.colportores.push(colportorQueTrabaja(6, "Fede", "Sosa", "2026-10-05", "2026-10-09"));
  const r = armarReporte(await datos(m), { tipo: "colportor", colportorId: uuid(106) }, "semana");
  const filas = filasDe(r);
  assertEquals(filas[1].nota, "sin datos · últimos datos el 09/10");
  assertEquals(filas[1].celdas[0].valor, "—");
});

Deno.test("reporte · todavía sin un período completo: lo dice, sin inventar cifras", async () => {
  const r = armarReporte(await datos(mundo(), "2026-10-07"), { tipo: "todas" }, "semana");
  assertEquals(r.periodo, "");
  assertEquals(r.tarjetas[0].valor, "—");
  assertEquals(r.tarjetas[0].nota, "Todavía no hay un período completo");
  assertEquals(r.tarjetas[0].tendencia, null);
  assertEquals(r.tabla.primeraColumna, "COLPORTOR");
});

Deno.test("reporte · sin colportores: tabla vacía y tarjetas «sin datos»", async () => {
  const r = armarReporte(await datos(mundoVacio()), { tipo: "todas" }, "semana");
  assertEquals(r.tabla.filas, []);
  assertEquals(r.subtitulo, "0 colportores · S2 contra S1");
  assertEquals(r.tarjetas[0].nota, "S2: sin datos");
});

Deno.test("reporte · 200 colportores en muchas semanas se arma rápido", async () => {
  const colportores = Array.from(
    { length: 200 },
    (_, i) => colportorQueTrabaja(i, `Nombre${i}`, `Apellido${String(i).padStart(3, "0")}`, "2026-08-03", "2026-10-20"),
  );
  const d = await datos(
    mundoVacio({
      colportores,
      campanias: [{ id: mundo().campanias[0].id, nombre: "C", fecha_inicio: "2026-08-03", fecha_fin: null }],
    }),
  );
  const t0 = performance.now();
  for (const g of ["dia", "semana", "mes"] as const) {
    assertEquals(filasDe(armarReporte(d, { tipo: "todas" }, g)).length, 200);
  }
  // Sobra: el límite de las Edge Functions es de unos 2 segundos de CPU en total.
  assertEquals(performance.now() - t0 < 1500, true);
});

Deno.test("reporte · solo las columnas que se ven, en su orden (backend-supabase#325)", async () => {
  const r = armarReporte(await datos(), { tipo: "todas" }, "semana");
  const claves = (x: ReporteArmado) => x.tabla.columnas.map((c) => c.clave);
  const TODAS = [
    "horas",
    "visitas",
    "casas",
    "presentaciones",
    "porcentajeRechazo",
    "porcentajeNoContesta",
    "ventas",
    "bonificables",
    "monto",
  ];
  assertEquals(claves(r), TODAS);

  const sin = soloLasColumnas(r, null);
  assertEquals(sin, r);
  assertEquals(soloLasColumnas(r, []), r);

  const algunas = soloLasColumnas(r, ["monto", "horas"]);
  assertEquals(claves(algunas), ["monto", "horas"]);
  // La descripción de la tabla nombra solo las que quedan, en su orden.
  const TODOS_LOS_NOMBRES =
    "Horas, visitas, casas, presentaciones, % de rechazo, % de no contesta, ventas, bonificables y monto";
  assertEquals(r.tabla.descripcion.startsWith(`${TODOS_LOS_NOMBRES} `), true, r.tabla.descripcion);
  assertEquals(algunas.tabla.descripcion, r.tabla.descripcion.replace(TODOS_LOS_NOMBRES, "Monto y horas"));
  assertEquals(soloLasColumnas(r, ["ventas"]).tabla.descripcion.startsWith("Ventas por colportor"), true);
  for (const fila of filasDe(algunas)) assertEquals(fila.celdas.map((c) => c.clave), ["monto", "horas"]);
  // Los grupos (ciudades) y las tarjetas no cambian, y el original tampoco.
  assertEquals(algunas.tabla.filas.length, r.tabla.filas.length);
  assertEquals(algunas.tarjetas, r.tarjetas);
  assertEquals(claves(r), TODAS);
  // Las celdas son las mismas, solo reordenadas.
  const ana = filasDe(r).find((f) => f.nombre === "Ana Pérez")!;
  const anaAlgunas = filasDe(algunas).find((f) => f.nombre === "Ana Pérez")!;
  assertEquals(anaAlgunas.celdas[1], ana.celdas[0]);
  assertEquals(anaAlgunas.celdas[0], ana.celdas[8]);

  // Las cifras de casas ya se arman: se piden y salen, sin aviso.
  const deCasas = soloLasColumnas(r, ["casas", "ventas", "visitas", "porcentajeRechazo", "bonificables"]);
  assertEquals(claves(deCasas), ["casas", "ventas", "visitas", "porcentajeRechazo", "bonificables"]);
  assertEquals(deCasas.columnasSinArmar, undefined);

  // Una conocida que el informe todavía no arma se salta; si no queda ninguna, salen todas.
  const mezcla = soloLasColumnas(r, ["porCobrar", "ventas", "promedio"]);
  assertEquals(claves(mezcla), ["ventas"]);
  assertEquals(mezcla.columnasSinArmar, ["% POR COBRAR", "PROMEDIO"]);
  assertEquals(algunas.columnasSinArmar, undefined);
  const ninguna = soloLasColumnas(r, ["porCobrar", "diasTrabajados", "acompaniadas"]);
  assertEquals(claves(ninguna), TODAS);
  assertEquals(ninguna.columnasSinArmar, ["% POR COBRAR", "DÍAS TRABAJADOS", "ACOMPAÑAMIENTOS"]);
});

// --- las cifras de casas (backend-supabase#331, HU-REP-002) -----------------------------------------------------------
// Ana (Rivera): semana S1 (05/10) 24 visitas en 16 casas, 25 % rechazo y 12,5 % no contesta, 4 bonificables; S2 (12/10) 30 visitas
// en 20 casas, 15 % y 25 %, 8 bonificables. Beto no tiene visitas. Carla visitó 0 casas la S2. La RPC las da ya calculadas por semana.

function mundoConCasas(): Mundo {
  const m = mundo();
  m.colportores[0].casas = {
    semana: { "2026-10-05": [24, 16, 25, 12.5, 4], "2026-10-12": [30, 20, 15, 25, 8] },
    dia: { "2026-10-20": [10, 8, 12.5, 37.5, 2], "2026-10-19": [6, 5, 20, 20, 1] },
    mes: { "2026-10-01": [60, 40, 20, 22.5, 12] },
  };
  m.colportores[2].casas = { semana: { "2026-10-12": [0, 0, null, null, 0] } };
  return m;
}

const valoresDe = (fila: { celdas: { clave: string; valor: string }[] } | undefined, ...claves: string[]) =>
  claves.map((c) => fila?.celdas.find((x) => x.clave === c)?.valor);

Deno.test("reporte · las cifras de casas salen del período que se compara, con su tendencia contra el anterior", async () => {
  const r = armarReporte(await datos(mundoConCasas()), { tipo: "todas" }, "semana");
  const ana = filasDe(r).find((f) => f.nombre === "Ana Pérez");
  const claves = ["visitas", "casas", "porcentajeRechazo", "porcentajeNoContesta", "bonificables"];
  assertEquals(valoresDe(ana, ...claves), ["30", "20", "15%", "25%", "8"]);
  const tendencia = (clave: string) => ana?.celdas.find((c) => c.clave === clave)?.tendencia;
  // Las cantidades, en porcentaje contra la semana anterior; los porcentajes, en puntos sobre los enteros que se ven (15 contra 25;
  // 25 contra 13: el 12,5 se ve 13).
  assertEquals(tendencia("visitas"), { sentido: "sube", texto: "25%" });
  assertEquals(tendencia("casas"), { sentido: "sube", texto: "25%" });
  assertEquals(tendencia("porcentajeRechazo"), { sentido: "baja", texto: "10 pts" });
  assertEquals(tendencia("porcentajeNoContesta"), { sentido: "sube", texto: "12 pts" });
  assertEquals(tendencia("bonificables"), { sentido: "sube", texto: "100%" });
});

Deno.test("reporte · sin casas visitadas los porcentajes dicen «—» (no un cero) y las cantidades 0", async () => {
  const r = armarReporte(await datos(mundoConCasas()), { tipo: "todas" }, "semana");
  const carla = filasDe(r).find((f) => f.nombre === "Carla Mora");
  assertEquals(valoresDe(carla, "visitas", "casas", "porcentajeRechazo", "porcentajeNoContesta", "bonificables"), [
    "0",
    "0",
    "—",
    "—",
    "0",
  ]);
  const celdas = carla!.celdas;
  assertEquals(celdas.find((c) => c.clave === "porcentajeRechazo")?.sinDatos, true);
  assertEquals(celdas.find((c) => c.clave === "casas")?.sinDatos, false);
  // Sin base (la semana anterior no tuvo casas ni visitas) o con la base en 0 no hay tendencia que inventar.
  for (const c of celdas.filter((x) => ["visitas", "casas", "porcentajeRechazo", "bonificables"].includes(x.clave))) {
    assertEquals(c.tendencia, null, c.clave);
  }
});

Deno.test("reporte · un colportor: las cifras de casas de cada semana, y la que está en curso no lleva tendencia", async () => {
  const r = armarReporte(await datos(mundoConCasas()), { tipo: "colportor", colportorId: uuid(101) }, "semana");
  const filas = filasDe(r);
  assertEquals(filas.map((f) => valoresDe(f, "visitas", "casas", "porcentajeRechazo", "porcentajeNoContesta")), [
    ["24", "16", "25%", "13%"],
    ["30", "20", "15%", "25%"],
    // S3 (en curso): trabajó y la RPC todavía no trae nada suyo: 0 y «—».
    ["0", "0", "—", "—"],
  ]);
  assertEquals(filas[0].celdas.find((c) => c.clave === "visitas")?.tendencia, null);
  assertEquals(filas[1].celdas.find((c) => c.clave === "porcentajeRechazo")?.tendencia, {
    sentido: "baja",
    texto: "10 pts",
  });
  assertEquals(filas[2].celdas.every((c) => c.tendencia === null), true);
});

Deno.test("reporte · por día y por mes las cifras de casas son las de ese día o ese mes, no una suma", async () => {
  const dia = armarReporte(await datos(mundoConCasas(), HOY, "dia"), { tipo: "todas" }, "dia");
  const anaDia = filasDe(dia).find((f) => f.nombre === "Ana Pérez");
  // Ayer (20/10): 10 visitas en 8 casas; el día anterior (19/10), 6 en 5 casas.
  assertEquals(valoresDe(anaDia, "visitas", "casas", "porcentajeRechazo", "bonificables"), ["10", "8", "13%", "2"]);
  assertEquals(anaDia?.celdas.find((c) => c.clave === "visitas")?.tendencia, { sentido: "sube", texto: "67%" });
  assertEquals(anaDia?.celdas.find((c) => c.clave === "porcentajeRechazo")?.tendencia, {
    sentido: "baja",
    texto: "7 pts",
  });

  const mes = armarReporte(await datos(mundoConCasas(), HOY, "mes"), { tipo: "todas" }, "mes");
  const anaMes = filasDe(mes).find((f) => f.nombre === "Ana Pérez");
  assertEquals(valoresDe(anaMes, "visitas", "casas", "porcentajeRechazo", "porcentajeNoContesta", "bonificables"), [
    "60",
    "40",
    "20%",
    "23%",
    "12",
  ]);
});

Deno.test("reporte · sin la lectura de casas de un período (quien no figura en la RPC) sus cifras dicen «—»", async () => {
  const m = mundoConCasas();
  // Fede vendió pero no trabajó (sin horas) y la RPC no trae nada suyo por semana: sin datos, no 0.
  m.colportores.push(colportorQueTrabaja(6, "Fede", "Sosa", "2026-10-05", "2026-10-20", { horas: {} }));
  const r = armarReporte(await datos(m), { tipo: "todas" }, "semana");
  const fede = filasDe(r).find((f) => f.nombre === "Fede Sosa");
  assertEquals(valoresDe(fede, "visitas", "casas", "porcentajeRechazo", "bonificables"), ["—", "—", "—", "—"]);
  const deCasas = ["visitas", "casas", "porcentajeRechazo", "porcentajeNoContesta", "bonificables"];
  assertEquals(
    fede?.celdas.filter((c) => deCasas.includes(c.clave)).every((c) => c.tendencia === null && c.sinDatos),
    true,
  );
});

Deno.test("reporte · con «Meses» y el mes en curso, visitas y bonificables se comparan contra el mes anterior «a la misma fecha», y las casas y los porcentajes sin tendencia", async () => {
  // Jueves 05/11: noviembre a la fecha (lun 2 a mié 4) contra octubre hasta el 5 (solo el lunes 5: la campaña empezó ese día).
  // Ana trabaja todos los días igual: 6 h, 2 ventas y 10 visitas (8 casas, 2 bonificables) por día.
  const ana = colportorQueTrabaja(1, "Ana", "Pérez", "2026-10-05", "2026-11-04");
  ana.casas = {
    dia: Object.fromEntries(
      Object.keys(ana.horas!).map((d) => [d, [10, 8, 10, 10, 2] as [number, number, number, number, number]]),
    ),
    // La RPC por mes devuelve meses enteros: octubre (24 días hábiles) y noviembre a la fecha (3).
    mes: { "2026-10-01": [240, 150, 10, 10, 48], "2026-11-01": [30, 24, 10, 10, 6] },
  };
  const r = armarReporte(
    await datos(mundoVacio({ colportores: [ana] }), "2026-11-05", "mes"),
    { tipo: "todas" },
    "mes",
  );
  assertEquals(r.periodo, "nov. a la fecha contra oct. a la misma fecha");
  const fila = filasDe(r)[0];
  const celda = (clave: string) => fila.celdas.find((c) => c.clave === clave)!;
  assertEquals(celda("visitas").valor, "30");
  assertEquals(celda("ventas").valor, "6");
  // Las que se suman por día tienen el mismo tramo que las ventas: 3 días contra 1.
  assertEquals(celda("ventas").tendencia, { sentido: "sube", texto: "200%" });
  assertEquals(celda("visitas").tendencia, celda("ventas").tendencia);
  assertEquals(celda("bonificables").tendencia, celda("ventas").tendencia);
  // Las casas y los porcentajes no se pueden armar para «octubre al 5»: sin tendencia, nunca contra el mes entero.
  for (const c of ["casas", "porcentajeRechazo", "porcentajeNoContesta"]) assertEquals(celda(c).tendencia, null, c);
  assertEquals(celda("casas").valor, "24");
});
