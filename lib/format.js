const peso = new Intl.NumberFormat("en-PH", {
  style: "currency",
  currency: "PHP",
  maximumFractionDigits: 0,
});
const compactFmt = new Intl.NumberFormat("en-PH", {
  notation: "compact",
  maximumFractionDigits: 1,
});

export const money = (n) => peso.format(Number(n) || 0);
export const compact = (n) => compactFmt.format(Number(n) || 0);
export const pct = (n) => (n == null || !Number.isFinite(n) ? "–" : `${Math.round(n * 100)}%`);
export const signedPct = (n) =>
  n == null || !Number.isFinite(n) ? "–" : `${n >= 0 ? "+" : ""}${(n * 100).toFixed(1)}%`;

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
