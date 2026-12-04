import { assertEquals } from "@std/assert";

import {
  agregadoresDe,
  CIFRA_SIN_DATOS,
  cifrasDeVisitasEn,
  claveDelPeriodoEnLaRpc,
  type ColportorDelReporte,
  compararCon,
  crearCalendario,
  formatearCifra,
  formatearDecimal,
  formatearEntero,
  formatearVisitas,
  periodosDe,
  sumarCifras,
  tendenciaDe,
  tendenciaDeVisitas,
  ultimoDatoAntesDe,
  valorDeVisitas,
} from "./calculo.ts";
import { diasEntre, esDiaIso, hoyEnMontevideo, lunesDe, sumarDias } from "./fechas.ts";

function colportor(horasPorDia: Record<string, number>, id = "c1"): ColportorDelReporte {
  return { id, nombre: `Colportor ${id}`, horasPorDia, ventasPorDia: {}, sinDatosDesde: null };
}

Deno.test("fechas · las cuentas son de calendario, sin zona horaria", () => {
  assertEquals(sumarDias("2026-10-31", 1), "2026-11-01");
  assertEquals(diasEntre("2026-10-05", "2026-10-21"), 16);
  assertEquals(lunesDe("2026-10-21"), "2026-10-19");
  assertEquals(lunesDe("2026-10-25"), "2026-10-19");
  assertEquals(esDiaIso("2026-02-30"), false);
  assertEquals(esDiaIso("2026-10-21"), true);
  assertEquals(esDiaIso("21/10/2026"), false);
});

Deno.test("fechas · a las 22:00 de Montevideo sigue siendo el mismo día aunque en UTC ya sea el siguiente", () => {
  // 2026-10-22T01:00Z = 2026-10-21 22:00 en Montevideo (UTC-3).
  assertEquals(hoyEnMontevideo(new Date("2026-10-22T01:00:00Z")), "2026-10-21");
  assertEquals(hoyEnMontevideo(new Date("2026-10-22T03:00:00Z")), "2026-10-22");
});

Deno.test("calendario · no cuenta los domingos y corta en el fin de la campaña", () => {
  const abierto = crearCalendario("2026-10-05", "2026-10-21");
  assertEquals(abierto.diasHabiles.length, 6 + 6 + 3);
  assertEquals(abierto.diasHabiles.includes("2026-10-11"), false);
  const terminado = crearCalendario("2026-10-05", "2026-11-10", "2026-10-17");
  assertEquals(terminado.diasHabiles.at(-1), "2026-10-17");
});

Deno.test("períodos · días: los últimos 14, con hoy en curso", () => {
  const periodos = periodosDe("dia", crearCalendario("2026-10-05", "2026-10-21"));
  assertEquals(periodos.length, 14);
  assertEquals(periodos.at(-1)?.inicio, "2026-10-21");
  assertEquals(periodos.at(-1)?.enCurso, true);
  assertEquals(periodos.at(-1)?.detalle, "mié 21/10");
  assertEquals(periodos.filter((p) => p.enCurso).length, 1);
});

Deno.test("períodos · semanas S1, S2… y solo la última en curso", () => {
  const periodos = periodosDe("semana", crearCalendario("2026-10-05", "2026-10-21"));
  assertEquals(periodos.map((p) => p.rotulo), ["S1", "S2", "S3"]);
  assertEquals(periodos.map((p) => p.enCurso), [false, false, true]);
  assertEquals(periodos[2].dias, ["2026-10-19", "2026-10-20", "2026-10-21"]);
  assertEquals(periodos[0].detalle, "05/10");
});

Deno.test("períodos · una campaña que arranca a mitad de semana cuenta la semana desde su lunes", () => {
  // Arranca un miércoles: esa semana es S1 aunque tenga 4 días.
  const periodos = periodosDe("semana", crearCalendario("2026-10-07", "2026-10-21"));
  assertEquals(periodos.map((p) => p.rotulo), ["S1", "S2", "S3"]);
  assertEquals(periodos[0].dias.length, 4);
});

Deno.test("períodos · meses con rótulo corto", () => {
  const periodos = periodosDe("mes", crearCalendario("2026-10-05", "2026-11-10"));
  assertEquals(periodos.map((p) => p.rotulo), ["Oct", "Nov"]);
  assertEquals(periodos.map((p) => p.detalle), ["octubre", "noviembre"]);
  assertEquals(periodos.map((p) => p.enCurso), [false, true]);
});

Deno.test("comparación · días: ayer contra el día anterior; el lunes se mira el sábado", () => {
  const agregar = agregadoresDe([colportor({ "2026-10-19": 4, "2026-10-20": 6 })]).horas;
  const c = compararCon("dia", agregar, crearCalendario("2026-10-05", "2026-10-21"));
  assertEquals(c?.rotulo, "ayer");
  assertEquals(c?.contra, "contra el día anterior");
  assertEquals(c?.actual, { valor: 6, hayDatos: true });
  assertEquals(c?.base, { valor: 4, hayDatos: true });

  const lunes = compararCon("dia", agregar, crearCalendario("2026-10-05", "2026-10-19"));
  assertEquals(lunes?.rotulo, "ayer"); // el sábado 17: el domingo no se trabaja
  assertEquals(lunes?.actual.hayDatos, false);
});

Deno.test("comparación · semanas: la última completa contra la anterior", () => {
  const agregar = agregadoresDe([colportor({ "2026-10-06": 10, "2026-10-13": 12, "2026-10-20": 3 })]).horas;
  const c = compararCon("semana", agregar, crearCalendario("2026-10-05", "2026-10-21"));
  assertEquals(c?.rotulo, "S2");
  assertEquals(c?.contra, "contra S1");
  assertEquals(c?.actual.valor, 12);
  assertEquals(c?.base?.valor, 10);
});

Deno.test("comparación · sin período completo no hay comparación", () => {
  const agregar = agregadoresDe([colportor({})]).horas;
  // La primera semana todavía está en curso y no hay día completo.
  assertEquals(compararCon("semana", agregar, crearCalendario("2026-10-19", "2026-10-21")), null);
  assertEquals(compararCon("dia", agregar, crearCalendario("2026-10-21", "2026-10-21")), null);
  // Una sola semana completa: se muestra, pero sin contra qué compararla.
  const unaSola = compararCon("semana", agregar, crearCalendario("2026-10-12", "2026-10-21"));
  assertEquals(unaSola?.rotulo, "S1");
  assertEquals(unaSola?.contra, "");
  assertEquals(unaSola?.base, null);
});

Deno.test("comparación · el mes en curso se compara con el mismo tramo del anterior", () => {
  const horas = { "2026-10-06": 5, "2026-10-09": 5, "2026-10-20": 50, "2026-11-04": 8, "2026-11-09": 9 };
  const agregar = agregadoresDe([colportor(horas)]).horas;
  const c = compararCon("mes", agregar, crearCalendario("2026-10-05", "2026-11-10"));
  assertEquals(c?.rotulo, "nov. a la fecha");
  assertEquals(c?.contra, "contra oct. a la misma fecha");
  assertEquals(c?.actual.valor, 17);
  // Octubre del 1 al 10 (el día de hoy): el 20 de octubre no entra.
  assertEquals(c?.base?.valor, 10);
});

Deno.test("comparación · un mes terminado se compara entero y sin «a la fecha»", () => {
  const horas = { "2026-09-10": 7, "2026-10-06": 5, "2026-10-20": 50 };
  const agregar = agregadoresDe([colportor(horas)]).horas;
  const c = compararCon("mes", agregar, crearCalendario("2026-09-01", "2026-11-10", "2026-10-31"));
  assertEquals(c?.rotulo, "oct.");
  assertEquals(c?.contra, "contra sep.");
  assertEquals(c?.actual.valor, 55);
  assertEquals(c?.base?.valor, 7);
});

Deno.test("tendencia · sube, baja, igual y sin contra qué comparar", () => {
  const cifra = (valor: number) => ({ valor, hayDatos: true });
  assertEquals(tendenciaDe(cifra(110), cifra(100)), { sentido: "sube", texto: "10%" });
  assertEquals(tendenciaDe(cifra(92), cifra(100)), { sentido: "baja", texto: "8%" });
  assertEquals(tendenciaDe(cifra(100), cifra(100)), { sentido: "igual", texto: "= 0%" });
  assertEquals(tendenciaDe(cifra(100), cifra(0)), null);
  assertEquals(tendenciaDe(cifra(100), null), null);
  assertEquals(tendenciaDe(CIFRA_SIN_DATOS, cifra(100)), null);
  assertEquals(tendenciaDe(cifra(100), CIFRA_SIN_DATOS), null);
});

Deno.test("cifras · sin datos no es cero", () => {
  assertEquals(sumarCifras([CIFRA_SIN_DATOS, CIFRA_SIN_DATOS]), CIFRA_SIN_DATOS);
  assertEquals(sumarCifras([CIFRA_SIN_DATOS, { valor: 0, hayDatos: true }]), { valor: 0, hayDatos: true });
  assertEquals(formatearCifra(CIFRA_SIN_DATOS, true, "horas"), "—");
  assertEquals(formatearCifra({ valor: 0, hayDatos: true }, true, "ventas"), "0");
});

Deno.test("cifras · formato de miles con punto, decimales con coma y $U", () => {
  assertEquals(formatearEntero(1450), "1.450");
  assertEquals(formatearEntero(1234567.6), "1.234.568");
  assertEquals(formatearDecimal(27.44), "27,4");
  assertEquals(formatearCifra({ valor: 27.44, hayDatos: true }, false, "horas"), "27,4");
  assertEquals(formatearCifra({ valor: 274.4, hayDatos: true }, true, "horas"), "274");
  assertEquals(formatearCifra({ valor: 12500, hayDatos: true }, true, "monto"), "$U 12.500");
});

Deno.test("agregadores · varios colportores suman día por día y un día sin datos de todos sigue sin datos", () => {
  const a = colportor({ "2026-10-20": 4 }, "a");
  const b = colportor({ "2026-10-20": 3, "2026-10-19": 2 }, "b");
  const { horas } = agregadoresDe([a, b]);
  assertEquals(horas(["2026-10-20"]), { valor: 7, hayDatos: true });
  assertEquals(horas(["2026-10-19"]), { valor: 2, hayDatos: true });
  assertEquals(horas(["2026-10-17"]), CIFRA_SIN_DATOS);
});

Deno.test("último dato anterior a un día", () => {
  const c = colportor({ "2026-10-06": 1, "2026-10-13": 1, "2026-10-20": 1 });
  assertEquals(ultimoDatoAntesDe(c, "2026-10-20"), "2026-10-13");
  assertEquals(ultimoDatoAntesDe(c, "2026-10-06"), null);
});

// --- las cifras de casas (backend-supabase#331) -------------------------------------------------------------------------------

Deno.test("calculo · la clave de un período es la que usa la RPC: el día, el lunes o el día 1", () => {
  assertEquals(claveDelPeriodoEnLaRpc("dia", "2026-10-21"), "2026-10-21");
  assertEquals(claveDelPeriodoEnLaRpc("semana", "2026-10-21"), "2026-10-19");
  assertEquals(claveDelPeriodoEnLaRpc("semana", "2026-10-25"), "2026-10-19");
  assertEquals(claveDelPeriodoEnLaRpc("mes", "2026-10-21"), "2026-10-01");
});

const CERO = { visitas: 0, casas: 0, porcentajeRechazo: null, porcentajeNoContesta: null, bonificables: 0 };
const DE_LA_S2 = { visitas: 30, casas: 20, porcentajeRechazo: 15, porcentajeNoContesta: 25, bonificables: 8 };

Deno.test("calculo · las cifras de casas de un período: la fila de la RPC, ceros si trabajó y no visitó, sin datos si ni trabajó", () => {
  const dias = ["2026-10-12", "2026-10-13", "2026-10-14"];
  const trabajo = { ...colportor({ "2026-10-13": 6 }), visitasPorPeriodo: { "2026-10-12": DE_LA_S2 } };
  assertEquals(cifrasDeVisitasEn(trabajo, "semana", dias), DE_LA_S2);
  // Sin fila y con horas: trabajó y no visitó ninguna casa → ceros (no «sin datos»), con los porcentajes sin calcular.
  assertEquals(cifrasDeVisitasEn(colportor({ "2026-10-13": 6 }), "semana", dias), CERO);
  // Sin fila y sin horas, o con una fila en cero que existe solo para comparar de un período en el que no trabajó: sin datos.
  assertEquals(cifrasDeVisitasEn(colportor({}), "semana", dias), null);
  const soloComparacion = { ...colportor({}), visitasPorPeriodo: { "2026-10-12": CERO } };
  assertEquals(cifrasDeVisitasEn(soloComparacion, "semana", dias), null);
  // Visitó sin cerrar jornada: sus visitas cuentan.
  const sinJornada = { ...colportor({}), visitasPorPeriodo: { "2026-10-12": DE_LA_S2 } };
  assertEquals(cifrasDeVisitasEn(sinJornada, "semana", dias), DE_LA_S2);
  assertEquals(cifrasDeVisitasEn(trabajo, "semana", []), null);
  // El mes se busca por su día 1 aunque el período empiece más tarde (la campaña arrancó el 05).
  const delMes = { ...colportor({ "2026-10-06": 6 }), visitasPorPeriodo: { "2026-10-01": DE_LA_S2 } };
  assertEquals(cifrasDeVisitasEn(delMes, "mes", ["2026-10-05", "2026-10-06"]), DE_LA_S2);
});

Deno.test("calculo · las cifras de casas se ven enteras, los porcentajes con «%», y «—» sin datos o sin casas sobre qué calcular", () => {
  assertEquals(formatearVisitas(DE_LA_S2, "visitas"), "30");
  assertEquals(formatearVisitas({ ...DE_LA_S2, visitas: 1450 }, "visitas"), "1.450");
  assertEquals(formatearVisitas({ ...DE_LA_S2, porcentajeRechazo: 12.5 }, "porcentajeRechazo"), "13%");
  assertEquals(formatearVisitas({ ...DE_LA_S2, porcentajeRechazo: 0 }, "porcentajeRechazo"), "0%");
  assertEquals(formatearVisitas(CERO, "casas"), "0");
  assertEquals(formatearVisitas(CERO, "porcentajeRechazo"), "—");
  assertEquals(formatearVisitas(CERO, "porcentajeNoContesta"), "—");
  assertEquals(formatearVisitas(null, "casas"), "—");
  assertEquals(valorDeVisitas(null, "visitas"), null);
});

Deno.test("calculo · la tendencia de las cifras de casas: en porcentaje, en puntos para los porcentajes, y sin inventar", () => {
  const trabajo = { cifras: DE_LA_S2, horas: { valor: 36, hayDatos: true } };
  const antes = {
    cifras: { ...DE_LA_S2, visitas: 24, porcentajeRechazo: 25, porcentajeNoContesta: 25 },
    horas: { valor: 30, hayDatos: true },
  };
  assertEquals(tendenciaDeVisitas("visitas", trabajo, antes), { sentido: "sube", texto: "25%" });
  assertEquals(tendenciaDeVisitas("porcentajeRechazo", trabajo, antes), { sentido: "baja", texto: "10 pts" });
  assertEquals(tendenciaDeVisitas("porcentajeNoContesta", trabajo, antes), { sentido: "igual", texto: "= 0 pts" });
  assertEquals(tendenciaDeVisitas("visitas", antes, trabajo), { sentido: "baja", texto: "20%" });
  assertEquals(tendenciaDeVisitas("bonificables", trabajo, { ...trabajo, cifras: { ...DE_LA_S2, bonificables: 8 } }), {
    sentido: "igual",
    texto: "= 0%",
  });
  // Sin período anterior, con la base en 0, con un porcentaje sin calcular o sin actividad en alguno de los dos: nada.
  assertEquals(tendenciaDeVisitas("visitas", trabajo, null), null);
  assertEquals(tendenciaDeVisitas("visitas", trabajo, { ...antes, cifras: { ...antes.cifras!, visitas: 0 } }), null);
  assertEquals(tendenciaDeVisitas("porcentajeRechazo", trabajo, { ...antes, cifras: CERO }), null);
  assertEquals(tendenciaDeVisitas("visitas", { cifras: null, horas: CIFRA_SIN_DATOS }, antes), null);
  assertEquals(tendenciaDeVisitas("visitas", { cifras: CERO, horas: { valor: 0, hayDatos: true } }, antes), null);
  assertEquals(tendenciaDeVisitas("visitas", trabajo, { cifras: CERO, horas: { valor: 0, hayDatos: true } }), null);
});
