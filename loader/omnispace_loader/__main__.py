"""Command line: python3 -m omnispace_loader <command> [options]

  init-warehouse                 create the omnispace_wh tables, 001 then 002 (safe to re-run)
  check   --org KPOP             read-only gateway smoke test: sign in, meta, one page per entity
  sync    [--org KPOP] [--entity order_lines ...]
                                 incremental sync of each configured org, then reconciliation
  replay-window --org KPOP --since 2026-12-01T00:00:00.000Z [--until ...] [--entity ...]
                                 re-pull a window; does not move the watermark
  replay-raw --org KPOP [--entity ...] [--from-page N]
                                 re-apply stored pages without calling the store
  reconcile --org KPOP           recompute reconciliation from what is loaded
  import-withheld --org KPOP --file withheld.csv
                                 replace the org's per-date withheld totals with the store's export, then
                                 reconcile (needs sql/002_withheld_lines.sql)
  report  [--org KPOP]           last run, open quarantine and reconciliation differences

Exit codes: 0 ok, 2 loaded with quarantined records or reconciliation differences, 1 failed.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import logging
import sys
from pathlib import Path

import psycopg

from .config import ConfigError, load_org, load_settings
from .contract import ENTITIES
from .gateway import Gateway, GatewayError
from .loader import OrgLoader
from .warehouse import parse_withheld_csv

SQL_DIR = Path(__file__).resolve().parent.parent / "sql"
SQL = [SQL_DIR / "001_warehouse.sql", SQL_DIR / "002_withheld_lines.sql"]


def make_loader(s, org, conn):
    c = load_org(org)
    gw = Gateway(org, c.url, c.publishable_key, c.sync_email, c.sync_password,
                 allow_insecure_localhost=s.allow_insecure_localhost, retries=s.retries, backoff=s.backoff)
    return OrgLoader(s, org, conn, gw)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="omnispace_loader", description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["init-warehouse", "check", "sync", "replay-window", "replay-raw",
                                        "reconcile", "report", "import-withheld"])
    ap.add_argument("--org", action="append")
    ap.add_argument("--entity", action="append", choices=ENTITIES)
    ap.add_argument("--since")
    ap.add_argument("--until")
    ap.add_argument("--from-page", type=int, default=0)
    ap.add_argument("--file", help="import-withheld: the store's per-date withheld export (CSV)")
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO if a.verbose else logging.WARNING,
                        format="%(asctime)s %(levelname)s %(message)s")
    try:
        s = load_settings()
    except ConfigError as e:
        print(f"Configuration error: {e}", file=sys.stderr)
        return 1
    orgs = [o.upper() for o in (a.org or s.orgs)]
    with psycopg.connect(s.warehouse_dsn) as conn:
        if a.command == "init-warehouse":
            with conn.cursor() as cur:
                for f in SQL:
                    cur.execute(f.read_text())
            conn.commit()
            print("Warehouse tables are in place (schema omnispace_wh).")
            return 0
        if a.command == "report":
            return report(conn, orgs)
        if a.command == "import-withheld":
            return import_withheld(s, conn, orgs, a.file)
        worst = 0
        for org in orgs:
            try:
                ld = make_loader(s, org, conn) if a.command not in ("reconcile", "replay-raw") else \
                    OrgLoader(s, org, conn, None)
            except (ConfigError, GatewayError) as e:
                print(f"{org}: {e}", file=sys.stderr)
                worst = 1
                continue
            if a.command == "check":
                try:
                    out = ld.check()
                except GatewayError as e:
                    print(f"{org}: {e.code}: {e}", file=sys.stderr)
                    worst = 1
                    continue
                print(json.dumps(out, indent=2, default=str))
                bad = out["meta_errors"] or any(v.get("error") or v.get("page_errors") or v.get("record_errors")
                                                for v in out["entities"].values())
                worst = max(worst, 1 if bad else 0)
                continue
            if a.command == "reconcile":
                rows = ld.reconcile(None)
                diff = [r for r in rows if r["status"] != "ok"]
                print(f"{org}: {len(rows)} dates, {len(diff)} with differences")
                worst = max(worst, 2 if diff else 0)
                continue
            if a.command == "sync":
                res = ld.run(a.entity)
            elif a.command == "replay-window":
                if not a.since:
                    print("replay-window needs --since", file=sys.stderr)
                    return 1
                res = ld.run(a.entity, kind="replay_window", since_override=a.since, until_override=a.until)
            else:
                res = ld.replay_raw(a.entity[0] if a.entity else None, a.from_page)
            print(summary(res))
            worst = max(worst, {"ok": 0, "attention": 2}.get(res.status, 1))
    return worst


def import_withheld(s, conn, orgs, path) -> int:
    if len(orgs) != 1 or not path:
        print("import-withheld needs exactly one --org and --file", file=sys.stderr)
        return 1
    org = orgs[0]
    raw = Path(path).read_bytes()
    try:
        rows = parse_withheld_csv(raw.decode("utf-8"))
    except (ValueError, UnicodeDecodeError) as e:
        print(f"{org}: the withheld export was not loaded: {e}", file=sys.stderr)
        return 1
    ld = OrgLoader(s, org, conn, None)
    try:
        n = ld.import_withheld(rows, hashlib.sha256(raw).hexdigest())
    except GatewayError as e:
        print(f"{org}: {e}", file=sys.stderr)
        return 1
    rec = ld.reconcile(None)
    diff = [r for r in rec if r["status"] != "ok"]
    print(f"{org}: withheld totals for {n} dates loaded; {len(rec)} dates reconciled, {len(diff)} with differences")
    return 2 if diff else 0


def summary(res) -> str:
    lines = [f"{res.org}: run {res.run_id} {res.status}" + (f" ({res.error})" if res.error else "")]
    for b in res.batches:
        if b.expired_batch_id is not None:  # fixed sentence: safe for the public Actions log
            lines.append(f"{res.org}: WINDOW_EXPIRED: {b.entity} window discarded; a fresh one was read from "
                         "the last checkpoint")
        lines.append(f"  {b.entity:20} {b.status:15} received {b.received}, new {b.inserted}, changed {b.updated}, "
                     f"unchanged {b.unchanged}, stale {b.stale}, tombstones {b.tombstones}, "
                     f"quarantined {b.quarantined}" + (f"  [{b.error}]" if b.error else ""))
    for r in res.mismatches:
        lines.append(f"  {r['control_date']} {r['status']}: warehouse {r['wh_lines']} lines / {r['wh_net_sales']}, "
                     f"store {r['source_lines']} lines / {r['source_net_sales']}"
                     + (f", withheld {r['withheld_lines']} lines / {r['withheld_net_sales']}"
                        if r.get("withheld_lines") else "")
                     + (f", {r['quarantined_lines']} lines in quarantine" if r["quarantined_lines"] else ""))
    return "\n".join(lines)


def report(conn, orgs) -> int:
    worst = 0
    with conn.cursor() as cur:
        for org in orgs:
            cur.execute("select run_id, kind, status, started_at, error from omnispace_wh.sync_run "
                        "where org_code = %s order by run_id desc limit 1", (org,))
            r = cur.fetchone()
            print(f"{org}: " + (f"last run {r[0]} ({r[1]}) {r[2]} at {r[3]:%Y-%m-%d %H:%M} UTC"
                                + (f": {r[4]}" if r[4] else "") if r else "never synced"))
            cur.execute("select entity, count(distinct q_id), array_agg(distinct reason) from omnispace_wh.quarantine, "
                        "unnest(reasons) reason where org_code = %s and not resolved group by entity", (org,))
            for e, n, why in cur.fetchall():
                print(f"  quarantine {e}: {n} reasons {', '.join(sorted(why))}")
                worst = max(worst, 2)
            cur.execute("select control_date, status, wh_lines, wh_net_sales, source_lines, source_net_sales "
                        "from omnispace_wh.reconciliation where org_code = %s and status <> 'ok' "
                        "order by control_date", (org,))
            for d, st, wn, wnet, sn, snet in cur.fetchall():
                print(f"  {d} {st}: warehouse {wn} / {wnet}, store {sn} / {snet}")
                worst = max(worst, 2)
    return worst


if __name__ == "__main__":
    sys.exit(main())
