const peso = new Intl.NumberFormat("en-PH", {
  style: "currency",
  currency: "PHP",
  maximumFractionDigits: 0,
});
const pesoExact = new Intl.NumberFormat("en-PH", {
  style: "currency",
  currency: "PHP",
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});
const usdFmt = new Intl.NumberFormat("en-US", {
  style: "currency",
  currency: "USD",
  maximumFractionDigits: 0,
});
const usdExact = new Intl.NumberFormat("en-US", {
  style: "currency",
  currency: "USD",
  minimumFractionDigits: 2,
  maximumFractionDigits: 2,
});
const compactFmt = new Intl.NumberFormat("en-PH", {
  notation: "compact",
  maximumFractionDigits: 1,
});
const intFmt = new Intl.NumberFormat("en-PH", { maximumFractionDigits: 0 });

export const DEFAULT_USD_RATE = 58.5; // Reference fallback used only in Demo / display preview when no live FX table is exposed.

export const money = (n) => peso.format(Number(n) || 0);
export const moneyExact = (n) => pesoExact.format(Number(n) || 0);
export const countFmt = (n) => (n == null || !Number.isFinite(Number(n)) ? "–" : intFmt.format(Number(n)));
export const compact = (n) => compactFmt.format(Number(n) || 0);
export const pct = (n) => (n == null || !Number.isFinite(n) ? "–" : `${Math.round(n * 100)}%`);
export const pctValue = (n, digits = 1) =>
  n == null || n === "" || !Number.isFinite(Number(n)) ? "–" : `${Number(n).toFixed(digits)}%`;
export const signedPct = (n) =>
  n == null || !Number.isFinite(n) ? "–" : `${n >= 0 ? "+" : ""}${(n * 100).toFixed(1)}%`;

export function displayMoney(phpAmount, { currency = "PHP", fxRate = DEFAULT_USD_RATE, exact = false } = {}) {
  if (phpAmount == null || phpAmount === "" || !Number.isFinite(Number(phpAmount))) return "–";
  const val = Number(phpAmount);
  if (currency === "USD") {
    const usd = val / (fxRate || DEFAULT_USD_RATE);
    return exact ? usdExact.format(usd) : usdFmt.format(usd);
  }
  return exact ? pesoExact.format(val) : peso.format(val);
}

export function dateTimeLabel(iso) {
  if (!iso) return "–";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return String(iso);
  return d.toLocaleString("en-US", {
    month: "short",
    day: "numeric",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
    timeZone: "Asia/Manila",
  });
}

export function monthLabel(key) {
  const [y, m] = key.split("-");
  return new Date(Date.UTC(Number(y), Number(m) - 1, 1)).toLocaleDateString("en-US", {
    month: "short",
    year: "numeric",
    timeZone: "UTC",
  });
}

export function monthShort(key) {
  const [y, m] = key.split("-");
  return new Date(Date.UTC(Number(y), Number(m) - 1, 1)).toLocaleDateString("en-US", {
    month: "short",
    timeZone: "UTC",
  });
}

export function dayLabel(iso) {
  return new Date(`${iso}T00:00:00Z`).toLocaleDateString("en-US", {
    month: "short",
    day: "numeric",
    year: "numeric",
    timeZone: "UTC",
  });
}
