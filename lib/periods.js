// Reporting periods and time grains shared by every dashboard (Executive, BI Analytics, Organizations).
// Plain functions with no React or Supabase import, so node tests can load them (scripts/test_periods.mjs).
//
// Rules (user request, 21 Dec 2026: "see any date, day, month or year"):
// - Every screen offers the same periods: rolling windows, calendar months and years, one day, a month or a year
//   picked by the user, all time, and custom dates.
// - A period never runs past yesterday (Asia/Manila): only complete days count, so a half-finished today never looks
//   like a drop. A month or year that is still running ends yesterday.
// - The previous period, used for growth, is the same calendar span one month or one year earlier for calendar
//   periods (December against November, 2025 against 2024), and the same number of days right before otherwise.
//   "All time" has no previous period.
// - Long periods are drawn by week, month or year, not as hundreds of daily points.

import { addDays, daysBetween } from "./olap.js";

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const MONTHS_LONG = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

// The database answers at most 1,830 days (about five years) per request (api.olap and the profit bridge refuse more),
// so a period is never longer: "All time" covers the last 1,830 days, which holds every organization's history (the
// warehouse starts in December 2023), and the charts start at the first day that has data.
export const MAX_DAYS = 1830;

// pick: what the user chooses after picking the option ("day": a date, "month": YYYY-MM, "year": YYYY, "range": two dates).
export const PERIOD_OPTIONS = [
  { key: "7d", label: "Last 7 days", days: 7 },
  { key: "30d", label: "Last 30 days", days: 30 },
  { key: "90d", label: "Last 90 days", days: 90 },
  { key: "365d", label: "Last 12 months", days: 365 },
  { key: "mtd", label: "This month" },
  { key: "last_month", label: "Last month" },
  { key: "ytd", label: "This year" },
  { key: "last_year", label: "Last year" },
  { key: "all", label: "All time" },
  { key: "day", label: "One day…", pick: "day" },
  { key: "month", label: "A month…", pick: "month" },
  { key: "year", label: "A year…", pick: "year" },
  { key: "custom", label: "Custom dates…", pick: "range" },
];

const ROLLING = Object.fromEntries(PERIOD_OPTIONS.filter((p) => p.days).map((p) => [p.key, p.days]));

const pad = (n) => String(n).padStart(2, "0");
const ymOf = (iso) => iso.slice(0, 7);
const ISO = /^\d{4}-\d{2}-\d{2}$/;
const validDay = (s) => typeof s === "string" && ISO.test(s) && !Number.isNaN(Date.parse(`${s}T00:00:00Z`));

export function monthEnd(ym) {
  const [y, m] = ym.split("-").map(Number);
  return `${ym}-${pad(new Date(Date.UTC(y, m, 0)).getUTCDate())}`;
}

// The month before "YYYY-MM" (and n months before with n).
export function shiftMonth(ym, n = -1) {
  const [y, m] = ym.split("-").map(Number);
  const d = new Date(Date.UTC(y, m - 1 + n, 1));
  return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}`;
}

// The same day n years earlier; 29 February becomes 28 February.
export function shiftYear(iso, n = -1) {
  const y = Number(iso.slice(0, 4)) + n;
  const md = iso.slice(5);
  if (md === "02-29") {
    const leap = new Date(Date.UTC(y, 1, 29)).getUTCMonth() === 1;
    return `${y}-02-${leap ? "29" : "28"}`;
  }
  return `${y}-${md}`;
}

const minIso = (a, b) => (a < b ? a : b);

function dayText(iso, withYear = true) {
  const [y, m, d] = iso.split("-").map(Number);
  return `${d} ${MONTHS[m - 1]}${withYear ? ` ${y}` : ""}`;
}
function monthText(ym) {
  const [y, m] = ym.split("-").map(Number);
  return `${MONTHS_LONG[m - 1]} ${y}`;
}
function spanText(from, to) {
  if (from === to) return dayText(from);
  return `${dayText(from, from.slice(0, 4) !== to.slice(0, 4))} – ${dayText(to)}`;
}

// Bounds for a period. pick = { day, month, year, from, to } (only the one the option needs is read).
// Returns { key, from, to, days, prevFrom, prevTo, noPrevious, allTime, label, prevLabel }.
export function periodBounds(key, today, pick = {}) {
  const yesterday = addDays(today, -1);
  let from;
  let to = yesterday;
  let prevFrom = null;
  let prevTo = null;
  let label = null;
  let prevLabel = null;
  let allTime = false;

  // A calendar month [ym-01, end or yesterday] and the same days of the month before.
  const monthPeriod = (ym) => {
    from = `${ym}-01`;
    to = minIso(monthEnd(ym), yesterday);
    if (to < from) to = from;
    const pm = shiftMonth(ym, -1);
    prevFrom = `${pm}-01`;
    prevTo = minIso(addDays(prevFrom, daysBetween(from, to)), monthEnd(pm));
    const full = to === monthEnd(ym);
    label = full ? monthText(ym) : `${monthText(ym)} so far`;
    prevLabel = full ? monthText(pm) : `the same days of ${monthText(pm)}`;
  };
  // A calendar year [Y-01-01, end or yesterday] and the same days of the year before.
  const yearPeriod = (y) => {
    from = `${y}-01-01`;
    to = minIso(`${y}-12-31`, yesterday);
    if (to < from) to = from;
    prevFrom = `${Number(y) - 1}-01-01`;
    prevTo = shiftYear(to, -1);
    const full = to === `${y}-12-31`;
    label = full ? String(y) : `${y} so far`;
    prevLabel = full ? String(Number(y) - 1) : `the same days of ${Number(y) - 1}`;
  };

  if (ROLLING[key]) {
    const days = ROLLING[key];
    from = addDays(yesterday, -(days - 1));
    label = PERIOD_OPTIONS.find((p) => p.key === key).label;
    prevLabel = `the previous ${days} days`;
  } else if (key === "mtd") {
    monthPeriod(ymOf(yesterday));
  } else if (key === "last_month") {
    monthPeriod(shiftMonth(ymOf(yesterday), -1));
  } else if (key === "ytd") {
    yearPeriod(yesterday.slice(0, 4));
  } else if (key === "last_year") {
    yearPeriod(String(Number(yesterday.slice(0, 4)) - 1));
  } else if (key === "all") {
    from = addDays(yesterday, -(MAX_DAYS - 1));
    allTime = true;
    label = "All time";
  } else if (key === "day") {
    const day = validDay(pick.day) ? minIso(pick.day, yesterday) : yesterday;
    from = day;
    to = day;
    prevFrom = addDays(day, -1);
    prevTo = prevFrom;
    label = dayText(day);
    prevLabel = "the day before";
  } else if (key === "month") {
    monthPeriod(/^\d{4}-\d{2}$/.test(pick.month || "") && `${pick.month}-01` <= yesterday ? pick.month : ymOf(yesterday));
  } else if (key === "year") {
    yearPeriod(/^\d{4}$/.test(String(pick.year || "")) && `${pick.year}-01-01` <= yesterday ? String(pick.year) : yesterday.slice(0, 4));
  } else if (key === "custom" && validDay(pick.from) && validDay(pick.to) && pick.from <= pick.to) {
    from = minIso(pick.from, yesterday);
    to = minIso(pick.to, yesterday);
    label = spanText(from, to);
  } else {
    // Unknown option: the default, last 30 days.
    return periodBounds("30d", today, pick);
  }

  if (daysBetween(from, to) + 1 > MAX_DAYS) from = addDays(to, -(MAX_DAYS - 1));
  const days = daysBetween(from, to) + 1;
  if (!allTime && prevFrom == null) {
    prevTo = addDays(from, -1);
    prevFrom = addDays(from, -days);
    prevLabel = prevLabel || `the previous ${days} days`;
  }
  return {
    key,
    from,
    to,
    days,
    // All time has no previous period; an empty span far in the past keeps every date comparison simple.
    prevFrom: allTime ? "1900-01-02" : prevFrom,
    prevTo: allTime ? "1900-01-01" : prevTo,
    noPrevious: allTime,
    allTime,
    label: label || spanText(from, to),
    prevLabel,
  };
}

// The first day the charts show: for "All time" the first day with data in the rows, otherwise the period start.
export function shownFrom(bounds, rows = []) {
  if (!bounds.allTime) return bounds.from;
  let first = null;
  for (const r of rows) {
    const d = r.full_date || r.date;
    if (d && d >= bounds.from && (!first || d < first)) first = d;
  }
  return first || bounds.to;
}

// Years the "A year…" picker offers, newest first, from the first year with data (default 2023) to this year.
export function yearChoices(today, firstYear = 2023) {
  const last = Number(addDays(today, -1).slice(0, 4));
  const out = [];
  for (let y = last; y >= Math.min(firstYear, last); y--) out.push(String(y));
  return out;
}

// ---------------------------------------------------------------- time grain (how a trend is drawn)

export const GRAINS = [
  { key: "auto", label: "Auto" },
  { key: "day", label: "Day" },
  { key: "week", label: "Week" },
  { key: "month", label: "Month" },
  { key: "quarter", label: "Quarter" },
  { key: "year", label: "Year" },
];

// About 30 to 60 points on a chart: day up to two months, week up to about half a year, then month.
export function autoGrain(dayCount) {
  if (dayCount <= 62) return "day";
  if (dayCount <= 190) return "week";
  return "month";
}

export const resolveGrain = (grain, dayCount) => (!grain || grain === "auto" ? autoGrain(dayCount) : grain);

// The bucket a day falls in: the day, the Monday of its week, YYYY-MM, YYYY-Qn or YYYY.
export function bucketKey(iso, grain) {
  if (grain === "week") {
    const dow = new Date(`${iso}T00:00:00Z`).getUTCDay(); // 0 Sunday
    return addDays(iso, -((dow + 6) % 7));
  }
  if (grain === "month") return iso.slice(0, 7);
  if (grain === "quarter") return `${iso.slice(0, 4)}-Q${Math.floor((Number(iso.slice(5, 7)) - 1) / 3) + 1}`;
  if (grain === "year") return iso.slice(0, 4);
  return iso;
}

// Axis and table text for a bucket. thisYear leaves the year off this year's days and weeks.
export function bucketLabel(key, grain, thisYear = null) {
  if (grain === "month") {
    const [y, m] = key.split("-").map(Number);
    return `${MONTHS[m - 1]} ${y}`;
  }
  if (grain === "quarter") return key.replace(/^(\d{4})-Q(\d)$/, "Q$2 $1");
  if (grain === "year") return key;
  const withYear = thisYear == null || Number(key.slice(0, 4)) !== Number(thisYear);
  return grain === "week" ? `Week of ${dayText(key, withYear)}` : dayText(key, withYear);
}

// The year is left off day and week labels only when the whole chart is inside one year (the period strip names it).
export function sameYearOf(keys) {
  if (!keys.length) return null;
  const a = String(keys[0]).slice(0, 4);
  return a === String(keys[keys.length - 1]).slice(0, 4) ? a : null;
}

export const grainNoun = (grain) => ({ day: "day", week: "week", month: "month", quarter: "quarter", year: "year" })[grain] || "day";

// Sums daily points into buckets. A bucket whose days are all null (no data) stays null; otherwise null days count
// as nothing. dates and points are parallel arrays of one series.
export function bucketPoints(dates, points, grain) {
  if (grain === "day") return { keys: dates.slice(), values: points.slice() };
  const keys = [];
  const values = [];
  let last = null;
  dates.forEach((d, i) => {
    const k = bucketKey(d, grain);
    if (k !== last) {
      keys.push(k);
      values.push(null);
      last = k;
    }
    const v = points[i];
    if (v != null) values[values.length - 1] = (values[values.length - 1] || 0) + Number(v);
  });
  return { keys, values: values.map((v) => (v == null ? null : Number(v.toFixed(2)))) };
}

// A whole { dates, series: [{ points, through, ... }] } by bucket. `through` (the newest day with data) becomes the
// bucket it falls in, `max` the largest bucket.
export function bucketSeries({ dates, series }, grain) {
  if (grain === "day") return { dates, keys: dates, series };
  let keys = [];
  const out = series.map((s) => {
    const b = bucketPoints(dates, s.points, grain);
    keys = b.keys;
    const known = b.values.filter((v) => v != null);
    return {
      ...s,
      points: b.values,
      max: known.length ? Math.max(...known) : 0,
      through: s.through ? bucketKey(s.through, grain) : s.through,
      throughDay: s.through || null,
    };
  });
  if (!series.length) keys = bucketPoints(dates, dates.map(() => null), grain).keys;
  return { dates: keys, keys, series: out };
}
