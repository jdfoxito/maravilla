// Formatos de pantalla en es-EC (regla 5). Un Intl.NumberFormat por formato:
// crearlos es caro, usarlos es barato.
const fDolar = new Intl.NumberFormat("es-EC", { style: "currency", currency: "USD", maximumFractionDigits: 2 })
const fDolarCorto = new Intl.NumberFormat("es-EC", { style: "currency", currency: "USD", notation: "compact", maximumFractionDigits: 1 })
const fEntero = new Intl.NumberFormat("es-EC", { maximumFractionDigits: 0 })
const fPct = new Intl.NumberFormat("es-EC", { style: "percent", maximumFractionDigits: 1 })
const fFecha = new Intl.DateTimeFormat("es-EC", { dateStyle: "medium", timeStyle: "short" })

export const dolares = (v: number | null | undefined) => fDolar.format(v ?? 0)
export const dolaresCorto = (v: number | null | undefined) => fDolarCorto.format(v ?? 0)
export const entero = (v: number | null | undefined) => fEntero.format(v ?? 0)
export const porcentaje = (parte: number, total: number) => (total ? fPct.format(parte / total) : "—")
export const fechaHora = (iso: string | null | undefined) => (iso ? fFecha.format(new Date(iso)) : "sin datos")

// «del 25 de septiembre de 2025 al 30 de noviembre de 2026». Las fechas llegan
// como "aaaa-mm-dd": se arman en hora local (new Date("aaaa-mm-dd") seria UTC y
// en Ecuador mostraria el dia anterior).
const fDia = new Intl.DateTimeFormat("es-EC", { dateStyle: "long" })
const dia = (iso: string) => {
  const [a, m, d] = iso.split("-").map(Number)
  return fDia.format(new Date(a, m - 1, d))
}
export const rangoFechas = (desde: string | null | undefined, hasta: string | null | undefined) =>
  desde && hasta ? `del ${dia(desde)} al ${dia(hasta)}` : "sin datos"

// Orden fijo de los rangos (los mismos textos que mirlo.vd_tramite)
export const ORDEN_EDAD = ["0-17", "18-29", "30-44", "45-64", "65 y más", "Sin dato"]
export const ORDEN_PORCENTAJE = ["Menos de 30", "30-49", "50-74", "75-84", "85-100", "Sin dato"]

export function ordenarPor<T extends { categoria: string }>(filas: T[], orden: string[]): T[] {
  const pos = (c: string) => {
    const i = orden.indexOf(c)
    return i < 0 ? orden.length : i
  }
  return [...filas].sort((a, b) => pos(a.categoria) - pos(b.categoria))
}
