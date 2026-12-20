// Super Admin System Dashboard logic (specification module 06): batch and quality metadata only, never
// business records. Plain functions so node tests can load them (scripts/test_executive_view.mjs, part F).
//
// Rules from the specification's KPI dictionary:
// - Run success = successful completed runs / terminal completed runs; queued and running are excluded.
// - Rejected records = rows rejected per batch, summed.
// - Freshness = now minus the latest successful sync; stale past the threshold; missing = unknown, never fresh.
// - Unavailable measurements are null (shown as N/A), never zero.

import { addDays } from "./olap.js";
import { STALE_HOURS, agoLabel, hoursSince, storeHealth, mismatchesByOrg } from "./executive.js";

const TERMINAL = new Set(["succeeded", "partial", "failed", "error", "cancelled"]);
const SUCCESS = new Set(["succeeded"]);
const FAILED = new Set(["failed", "error"]);

const batchDay = (b) => String(b.finished_at || b.started_at || b.queued_at || "").slice(0, 10);

// Manila calendar day for an ISO timestamp (UTC+8, no daylight saving).
export function manilaDay(iso) {
  const t = new Date(iso).getTime();
  if (Number.isNaN(t)) return null;
  return new Date(t + 8 * 3600000).toISOString().slice(0, 10);
}

export function runSummary(batches, { today, days = 7 }) {
  const from = addDays(today, -(days - 1));
  const inWindow = (batches || []).filter((b) => {
    const d = manilaDay(b.finished_at || b.started_at || b.queued_at) || batchDay(b);
    return d && d >= from && d <= today;
  });
  const terminal = inWindow.filter((b) => TERMINAL.has(b.status));
  const succeeded = terminal.filter((b) => SUCCESS.has(b.status)).length;
  const partial = terminal.filter((b) => b.status === "partial").length;
  const failed = terminal.filter((b) => FAILED.has(b.status)).length;
  const cancelled = terminal.filter((b) => b.status === "cancelled").length;
  const inFlight = inWindow.length - terminal.length;
  const rejected = terminal.reduce((s, b) => s + Number(b.records_rejected || 0), 0);
  const denominator = succeeded + partial + failed; // cancelled runs are left out of the rate, and counted apart
  return {
    from,
    to: today,
    total: terminal.length,
    succeeded,
    partial,
    failed,
    cancelled,
    inFlight,
    rejected,
    successRate: denominator > 0 ? succeeded / denominator : null,
  };
}

// One bar per day: completed runs by outcome. Days with no runs are empty, not zero-height successes.
export function dailyRunOutcomes(batches, { today, days = 14 }) {
  const out = [];
  const byDay = new Map();
  for (const b of batches || []) {
    if (!TERMINAL.has(b.status)) continue;
    const d = manilaDay(b.finished_at || b.started_at || b.queued_at);
    if (!d) continue;
    const row = byDay.get(d) || { succeeded: 0, partial: 0, failed: 0, cancelled: 0 };
    if (SUCCESS.has(b.status)) row.succeeded += 1;
    else if (b.status === "partial") row.partial += 1;
    else if (FAILED.has(b.status)) row.failed += 1;
    else row.cancelled += 1;
    byDay.set(d, row);
  }
  for (let i = days - 1; i >= 0; i -= 1) {
    const d = addDays(today, -i);
    const r = byDay.get(d) || { succeeded: 0, partial: 0, failed: 0, cancelled: 0 };
    out.push({ date: d, ...r, total: r.succeeded + r.partial + r.failed + r.cancelled });
  }
  return out;
}

// Per store: the newest watermark per dataset (entity), its age and a state the specification names:
// healthy, stale, failed, paused, not live.
export function datasetHealth({ org, connection, checkpoints, batches, now }) {
  const rows = (checkpoints || [])
    .filter((c) => c.org_code === org.org_code)
    .map((c) => {
      const latest = (batches || [])
        .filter((b) => b.org_code === org.org_code && b.entity === c.entity && TERMINAL.has(b.status))
        .sort((a, b) => String(b.finished_at || b.queued_at).localeCompare(String(a.finished_at || a.queued_at)))[0];
      const age = hoursSince(c.last_success_at, now);
      let state = "healthy";
      if (connection && connection.is_enabled === false) state = "paused";
      else if (latest && FAILED.has(latest.status)) state = "failed";
      else if (age == null) state = "unknown";
      else if (age > STALE_HOURS) state = "stale";
      return {
        entity: c.entity,
        watermark: c.cursor_updated_at || null,
        lastSuccessAt: c.last_success_at || null,
        ageLabel: agoLabel(c.last_success_at, now),
        lastStatus: latest?.status || null,
        state,
      };
    })
    .sort((a, b) => a.entity.localeCompare(b.entity));
  return rows;
}

const STATE_RANK = { failed: 0, stale: 1, paused: 2, unknown: 3, attention: 4, healthy: 5 };

// Everything the System Dashboard shows.
// data: { organizations, connections, sourceSystems|null, checkpoints, batches, reconciliation|null, heldByOrg|null }
export function buildAdminOverview(data, { today, now = new Date() }) {
  const orgs = (data.organizations || []).slice().sort((a, b) => (a.org_key ?? 0) - (b.org_key ?? 0));
  const connections = data.connections || [];
  const mm = mismatchesByOrg(data.reconciliation);
  const connected = orgs.filter((o) => {
    const c = connections.find((x) => x.org_code === o.org_code);
    return c && c.is_enabled && c.last_success_at;
  });
  const activeSources = Array.isArray(data.sourceSystems) ? data.sourceSystems.filter((s) => s.is_active).length : null;
  const runs7 = runSummary(data.batches, { today, days: 7 });

  const stores = orgs.map((org) => {
    const connection = connections.find((c) => c.org_code === org.org_code) || null;
    const health = storeHealth({
      org,
      connection,
      checkpoints: (data.checkpoints || []).filter((c) => c.org_code === org.org_code),
      batches: data.batches ?? null,
      openHeld: data.heldByOrg ? data.heldByOrg[org.org_code] ?? 0 : null,
      mismatches: mm ? mm[org.org_code] || { count: 0, oldest: null, newest: null } : null,
      lastDataDay: null, // business dates stay on the Executive View; this page reads metadata only
      today,
      now,
    });
    const datasets = datasetHealth({ org, connection, checkpoints: data.checkpoints, batches: data.batches, now });
    const worst = datasets.reduce((w, d) => (STATE_RANK[d.state] < STATE_RANK[w] ? d.state : w), "healthy");
    return {
      org_code: org.org_code,
      org_name: org.org_name || org.org_code,
      // Worst of the datasets' states; a store whose datasets are fine but has held records or mismatched days
      // needs attention.
      state:
        health.state === "not_live"
          ? "not_live"
          : worst !== "healthy"
            ? worst
            : health.state === "attention"
              ? "attention"
              : "healthy",
      reasons: health.reasons,
      lastSuccessAt: health.lastSuccessAt,
      openHeld: health.details.openHeld,
      mismatches: health.details.mismatches,
      datasets,
    };
  });

  const breaches = stores.filter((s) => s.state !== "not_live" && (hoursSince(s.lastSuccessAt, now) ?? Infinity) > STALE_HOURS).length;
  const lastSuccessAt = stores.map((s) => s.lastSuccessAt).filter(Boolean).sort().pop() || null;

  // Incidents: one line per problem, worst first, each pointing at its store.
  const incidents = [];
  for (const s of stores) {
    if (s.state === "not_live") continue;
    for (const d of s.datasets) {
      if (d.state === "failed") incidents.push({ severity: "high", org_code: s.org_code, text: `${s.org_code} ${d.entity.replace(/_/g, " ")}: last sync failed.` });
      else if (d.state === "stale") incidents.push({ severity: "medium", org_code: s.org_code, text: `${s.org_code} ${d.entity.replace(/_/g, " ")}: no successful sync for ${d.ageLabel.replace(" ago", "")}.` });
      else if (d.state === "paused") incidents.push({ severity: "low", org_code: s.org_code, text: `${s.org_code} ${d.entity.replace(/_/g, " ")}: connection paused.` });
    }
    if (s.mismatches?.count) incidents.push({ severity: "medium", org_code: s.org_code, text: `${s.org_code}: ${s.mismatches.count === 1 ? "1 day doesn't" : `${s.mismatches.count} days don't`} match the organization's daily totals.` });
    if (s.openHeld) incidents.push({ severity: "low", org_code: s.org_code, text: `${s.org_code}: ${s.openHeld.toLocaleString("en-PH")} record${s.openHeld === 1 ? "" : "s"} held for review.` });
  }
  const sev = { high: 0, medium: 1, low: 2 };
  incidents.sort((a, b) => sev[a.severity] - sev[b.severity]);

  const attention = stores.filter((s) => !["healthy", "not_live"].includes(s.state) || s.mismatches?.count || s.openHeld);
  const headlineText = incidents.length
    ? `${incidents.length} open issue${incidents.length === 1 ? "" : "s"} across ${new Set(incidents.map((i) => i.org_code)).size} organization${new Set(incidents.map((i) => i.org_code)).size === 1 ? "" : "s"}.`
    : "All connected organizations are syncing normally.";

  return {
    headline: { tone: incidents.some((i) => i.severity !== "low") ? "warn" : incidents.length ? "warn" : "good", text: headlineText },
    kpis: {
      connected: { value: connected.length, of: orgs.length },
      activeSources,
      runSuccess: runs7.successRate,
      runs: runs7,
      rejected: runs7.rejected,
      breaches,
      lastSuccessAt,
    },
    daily: dailyRunOutcomes(data.batches, { today, days: 14 }),
    stores,
    incidents,
    attentionCount: attention.length,
  };
}
