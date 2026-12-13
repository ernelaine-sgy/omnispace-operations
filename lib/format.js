// Formatting helpers. All amounts are PHP (the warehouse stores PHP; USD display is a later setting).
const peso0 = new Intl.NumberFormat("en-PH", { style: "currency", currency: "PHP", maximumFractionDigits: 0 });
const peso2 = new Intl.NumberFormat("en-PH", { style: "currency", currency: "PHP", minimumFractionDigits: 2, maximumFractionDigits: 2 });
const compactFmt = new Intl.NumberFormat("en-PH", { notation: "compact", maximumFractionDigits: 1 });
const intFmt = new Intl.NumberFormat("en-PH");

const isNum = (n) => n !== null && n !== undefined && Number.isFinite(Number(n));
export const money = (n) => (isNum(n) ? peso0.format(Number(n)) : "–");
export const money2 = (n) => (isNum(n) ? peso2.format(Number(n)) : "–");
export const compact = (n) => (isNum(n) ? compactFmt.format(Number(n)) : "–");
export const int = (n) => (isNum(n) ? intFmt.format(Number(n)) : "–");
/** n is already a percentage (0-100). */
export const pct = (n, digits = 1) => (isNum(n) ? `${Number(n).toFixed(digits)}%` : "–");
export const signedPct = (n) => (isNum(n) ? `${n >= 0 ? "+" : ""}${Number(n).toFixed(1)}%` : "–");

const manila = new Intl.DateTimeFormat("en-PH", { timeZone: "Asia/Manila", year: "numeric", month: "short", day: "numeric", hour: "2-digit", minute: "2-digit" });
const manilaDay = new Intl.DateTimeFormat("en-PH", { timeZone: "Asia/Manila", year: "numeric", month: "short", day: "numeric" });
/** Timestamps are stored in UTC and shown in Asia/Manila (System Documentation 20.1). */
export const dateTime = (iso) => (iso ? `${manila.format(new Date(iso))} PHT` : "–");
export const day = (isoDate) => (isoDate ? manilaDay.format(new Date(`${isoDate}T00:00:00+08:00`)) : "–");

export function relative(iso, now = Date.now()) {
  if (!iso) return "never";
  const s = Math.round((new Date(iso).getTime() - now) / 1000);
  const a = Math.abs(s);
  const unit = a < 90 ? [Math.round(a), "second"] : a < 5400 ? [Math.round(a / 60), "minute"] : a < 129600 ? [Math.round(a / 3600), "hour"] : [Math.round(a / 86400), "day"];
  const label = `${unit[0]} ${unit[1]}${unit[0] === 1 ? "" : "s"}`;
  return s < 0 ? `${label} ago` : `in ${label}`;
}

/** Today's calendar date in Manila as yyyy-mm-dd. */
export function manilaToday(now = new Date()) {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Asia/Manila" }).format(now);
}
export function addDays(isoDate, n) {
  const d = new Date(`${isoDate}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}
export const daysBetween = (a, b) => Math.round((new Date(`${b}T00:00:00Z`) - new Date(`${a}T00:00:00Z`)) / 86400000);
