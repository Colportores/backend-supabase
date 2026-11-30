/**
 * Las columnas de Reportes que el panel conoce (backend-supabase#325, HU-REP-002 y HU-REP-005): la misma lista que valida
 * `public.error_de_preferencia_de_reporte()` (migración 0212) cuando cada coordinador guarda cómo ve Reportes; `contrato_test.ts`
 * las compara. COLPORTOR va siempre primera y no figura.
 */
export const COLUMNAS_CONOCIDAS = [
  "horas",
  "visitas",
  "casas",
  "presentaciones",
  "porcentajeRechazo",
  "porcentajeNoContesta",
  "ventas",
  "bonificables",
  "monto",
  "porCobrar",
  "diasTrabajados",
  "promedio",
  "acompaniadas",
] as const;

/**
 * Las columnas que el panel tiene en pantalla, tal como las manda en `columnas`: una lista de columnas conocidas, sin repetir.
 * Devuelve `null` si no es válida. Una lista vacía es válida (el panel muestra las de todos).
 */
export function leerColumnas(valor: unknown): string[] | null {
  if (!Array.isArray(valor) || valor.length > COLUMNAS_CONOCIDAS.length) return null;
  const vistas = new Set<string>();
  for (const columna of valor) {
    if (typeof columna !== "string" || !(COLUMNAS_CONOCIDAS as readonly string[]).includes(columna)) return null;
    if (vistas.has(columna)) return null;
    vistas.add(columna);
  }
  return [...valor] as string[];
}

/** El rótulo de cada columna, como se lee en la tabla de Reportes (vista 32): para decirle a la persona cuáles no salen. */
export const ROTULO_DE_COLUMNA: Record<(typeof COLUMNAS_CONOCIDAS)[number], string> = {
  horas: "HORAS",
  visitas: "VISITAS",
  casas: "CASAS",
  presentaciones: "PRESENTACIONES",
  porcentajeRechazo: "% RECHAZO",
  porcentajeNoContesta: "% NO CONTESTA",
  ventas: "VENTAS",
  bonificables: "BONIFICABLES",
  monto: "MONTO",
  porCobrar: "% POR COBRAR",
  diasTrabajados: "DÍAS TRABAJADOS",
  promedio: "PROMEDIO",
  acompaniadas: "ACOMPAÑAMIENTOS",
};
