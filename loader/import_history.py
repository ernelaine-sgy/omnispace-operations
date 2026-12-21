#!/usr/bin/env python3
"""Load an organization's approved history package straight into the central warehouse.

  python3 -I loader/import_history.py check PACKAGE.zip   # verify the package, read central, change nothing
  python3 -I loader/import_history.py run   PACKAGE.zip   # verify, then load

Why a direct import: ProGear's live gateway leaves its historical orders (PG-OPS-SALE-...) out on purpose, so the
hourly sync never brings them. ProGear's developer exported them as a package of contract records instead
(ProGear_PSG_Historical_Import_2024-2026.zip): v1.3 products, order lines, returns and daily control totals, and
v1.4 variants, supplier receipts and stock movements, from 1 Dec 2023 (opening month) to 20 Dec 2026.

How it loads, so the same rules apply as for a sync:
  * v1.3 records go through integration.open_batch -> load_page (pages of 500) -> finish_batch, as the warehouse
    bridge does: validation, quarantine, corrections and the reporting marks all apply. The batch is closed with
    window_complete = false and no cursor is recorded, so the live sync's checkpoints do not move.
  * A day's control total covers every completed line of that day. Where the live store already sold on a day in
    the package, its completed lines are added to the package's control total for that day, so reconciliation
    compares like with like. Live lines and live orders are never changed or removed.
  * v1.4 records are upserted by their source keys, as loader/sync_v14.py does.
  * Then the reporting summaries are refreshed, every control date is reconciled and the decision rules re-run.
Running it again replaces each record by its own key; nothing is added twice.

Only verified packages load: the zip's SHA-256 must be one listed in PACKAGES, and every file must match the
package's own SHA256SUMS.txt. The log prints statuses only: no counts, record contents or amounts (the job logs are public).
Needs OMNISPACE_CENTRAL_DSN (the central project's owner connection; loads run as omnispace_worker).
"""
from __future__ import annotations

import hashlib
import io
import json
import os
import sys
import zipfile
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from decimal import Decimal

PACKAGES = {
    # ProGear_PSG_Historical_Import_2024-2026.zip, shared by ProGear's developer on 20 Dec 2026
    "b6c7c5f4f839f6ff9288ca4cfb034eab91d023e8aa3126390a1e6414ca4b2a5a": dict(
        org="PSG", label="historical_synthetic",
        files={
            "products": ["entities/products.jsonl"],
            "order_lines": ["opening_dependencies/order_lines.jsonl", "entities/order_lines.jsonl"],
            "returns": ["opening_dependencies/returns.jsonl", "entities/returns.jsonl"],
            "control_totals": ["opening_dependencies/control_totals.jsonl", "entities/control_totals.jsonl"],
            "v14_product_variants": ["entities/v14_product_variants.jsonl"],
            "v14_purchase_receipts": ["opening_dependencies/v14_purchase_receipts.jsonl",
                                      "entities/v14_purchase_receipts.jsonl"],
            "v14_inventory_movements": ["opening_dependencies/v14_inventory_movements.jsonl",
                                        "entities/v14_inventory_movements.jsonl"],
        }),
}
V13 = ("products", "order_lines", "returns", "control_totals")
PAGE = 500


def fail(msg: str) -> int:
    print(f"Stopped: {msg}")
    return 1


def read_package(path: str):
    raw = open(path, "rb").read()
    digest = hashlib.sha256(raw).hexdigest()
    spec = PACKAGES.get(digest)
    if not spec:
        return None, None, "the package is not one this script knows (its SHA-256 is not listed)."
    z = zipfile.ZipFile(io.BytesIO(raw))
    names = set(z.namelist())
    for ln in z.read("SHA256SUMS.txt").decode("utf-8").splitlines():
        if not ln.strip():
            continue
        h, p = ln.split(None, 1)
        p = p.strip().lstrip("*")
        if p not in names or hashlib.sha256(z.read(p)).hexdigest().lower() != h.lower():
            return None, None, "a file in the package does not match the package's own checksums."
    data = {}
    for entity, files in spec["files"].items():
        rows = []
        for f in files:
            rows += [json.loads(ln) for ln in z.read(f).decode("utf-8").splitlines() if ln.strip()]
        data[entity] = rows
    return spec, data, None


def manila_date(ts: str):
    t = datetime.fromisoformat(ts.replace("Z", "+00:00"))
    return (t.astimezone(timezone.utc) + timedelta(hours=8)).date()


def window(rows):
    ts = sorted(datetime.fromisoformat(r["source_updated_at"].replace("Z", "+00:00")) for r in rows)
    return ts[0], ts[-1] + timedelta(milliseconds=1)


def merged_control_totals(cur, org_key, controls):
    """Add the live store's completed lines on the same Manila day, so the control covers the whole day."""
    cur.execute("""
        select to_char(to_date(f.date_key::text, 'YYYYMMDD'), 'YYYY-MM-DD'), count(*), coalesce(sum(f.net_sales_php), 0)
          from core.fact_sales_line f join core.dim_order_status s using (status_key)
         where f.org_key = %s and s.status_name = 'Completed' and f.source_order_id not like 'PG-OPS-SALE-%%'
         group by 1""", (org_key,))
    live = {d: (n, net) for d, n, net in cur.fetchall()}
    out, touched = [], 0
    for c in controls:
        c = dict(c)
        if c["control_date"] in live:
            n, net = live[c["control_date"]]
            c["order_lines"] = int(c["order_lines"]) + int(n)
            c["net_sales"] = f"{Decimal(c['net_sales']) + Decimal(net):.2f}"
            touched += 1
        out.append(c)
    return out, touched


def load_v13(conn, org_key, ssk, entity, rows, spec, digest):
    since, until = window(rows)
    with conn.cursor() as cur:
        cur.execute("set local role omnispace_worker")
        cur.execute("select integration.open_batch(%s::smallint, %s::smallint, %s, 'manual', %s, null, %s)",
                    (org_key, ssk, entity, since, until))
        batch = cur.fetchone()[0]
    conn.commit()
    loaded = rejected = 0
    for i in range(0, len(rows), PAGE):
        chunk = rows[i:i + PAGE]
        page = {"entity": entity, "contract_version": "1.3", "count": len(chunk), "data": chunk}
        with conn.cursor() as cur:
            cur.execute("set local role omnispace_worker")
            cur.execute("select integration.load_page(%s::uuid, %s::jsonb)", (batch, json.dumps(page)))
            res = cur.fetchone()[0] or {}
        conn.commit()
        loaded += int(res.get("loaded", 0) or 0) + int(res.get("unchanged", 0) or 0)
        rejected += int(res.get("rejected", 0) or 0)
    with conn.cursor() as cur:
        cur.execute("set local role omnispace_worker")
        cur.execute("select integration.finish_batch(%s::uuid, null, false) ->> 'status'", (batch,))
        status = cur.fetchone()[0]
        cur.execute("""insert into integration.sync_log (org_key, batch_id, level, event, message, details)
                       values (%s, %s, %s, 'sync.batch_finished', %s, %s::jsonb)""",
                    (org_key, batch, "warning" if status == "partial" else "info",
                     f"{entity}: {status} (history package import)",
                     json.dumps({"entity": entity, "status": status, "source": "history_import",
                                 "data_label": spec["label"], "package_sha256": digest})))
    conn.commit()
    print(f"  {entity:24} {status}" + (" (some records were quarantined)" if rejected else ""))
    return status


V14_SQL = {
    "v14_product_variants": ("""
        insert into core.dim_product_variant (org_key, source_product_id, source_variant_id, sku, product_name, category,
          size, color, material, sport_tag, season, audience, price_php, updated_at)
        values (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,now())
        on conflict (org_key, source_variant_id) do update set source_product_id = excluded.source_product_id,
          sku = excluded.sku, product_name = excluded.product_name, category = excluded.category, size = excluded.size,
          color = excluded.color, material = excluded.material, sport_tag = excluded.sport_tag, season = excluded.season,
          audience = excluded.audience, price_php = excluded.price_php, updated_at = now()""",
        lambda k, v: (k, str(v.get("source_product_id") or v["source_variant_id"]), str(v["source_variant_id"]),
                      v.get("sku"), v.get("product_name"), v.get("category"), v.get("size"), v.get("color"),
                      v.get("material"), v.get("sport_tag") or [], v.get("season"), v.get("audience") or [],
                      v.get("price_php"))),
    "v14_purchase_receipts": ("""
        insert into core.fact_purchase_receipts (org_key, source_receipt_item_id, receipt_id, purchase_id,
          source_variant_id, supplier_id, supplier_name, promised_receipt_date, actual_receipt_date, received_at,
          received_qty, damaged_or_returned_qty)
        values (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
        on conflict (org_key, source_receipt_item_id) do update set receipt_id = excluded.receipt_id,
          purchase_id = excluded.purchase_id, source_variant_id = excluded.source_variant_id,
          supplier_id = excluded.supplier_id, supplier_name = excluded.supplier_name,
          promised_receipt_date = excluded.promised_receipt_date, actual_receipt_date = excluded.actual_receipt_date,
          received_at = excluded.received_at, received_qty = excluded.received_qty,
          damaged_or_returned_qty = excluded.damaged_or_returned_qty""",
        lambda k, r: (k, str(r["source_receipt_item_id"]), r.get("receipt_id"), r.get("purchase_id"),
                      r.get("source_variant_id"), r.get("supplier_id"), r.get("supplier_name") or "Unknown",
                      r.get("promised_receipt_date"), r.get("actual_receipt_date"), r.get("received_at"),
                      int(r.get("received_qty") or 0), r.get("damaged_or_returned_qty"))),
    "v14_inventory_movements": ("""
        insert into core.fact_inventory_movements (org_key, source_movement_id, source_variant_id, movement_type,
          quantity_delta, movement_timestamp, opening_units, receipt_id, stock_receipt_date)
        values (%s,%s,%s,%s,%s,%s,%s,%s,%s)
        on conflict (org_key, source_movement_id) do update set source_variant_id = excluded.source_variant_id,
          movement_type = excluded.movement_type, quantity_delta = excluded.quantity_delta,
          movement_timestamp = excluded.movement_timestamp, opening_units = excluded.opening_units,
          receipt_id = excluded.receipt_id, stock_receipt_date = excluded.stock_receipt_date""",
        lambda k, m: (k, str(m["source_movement_id"]), m.get("source_variant_id"), m.get("movement_type") or "unknown",
                      int(m.get("quantity_delta") or 0), m.get("movement_timestamp"), m.get("opening_units"),
                      m.get("receipt_id"), m.get("stock_receipt_date"))),
}


def main(argv) -> int:
    if len(argv) != 3 or argv[1] not in ("check", "run"):
        print(__doc__.split("\n\n")[0])
        return 1
    command, path = argv[1], argv[2]
    dsn = (os.environ.get("OMNISPACE_CENTRAL_DSN") or "").strip()
    if not dsn:
        return fail("OMNISPACE_CENTRAL_DSN is not set.")
    try:
        spec, data, why = read_package(path)
    except (OSError, zipfile.BadZipFile, KeyError, ValueError):
        return fail("the file could not be read as the package (check the download link).")
    if why:
        return fail(why)
    digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
    print(f"Package verified for {spec['org']}: every file matches its checksum.")

    import psycopg
    with psycopg.connect(dsn, connect_timeout=30) as conn:
        conn.execute("set statement_timeout = 0")
        conn.commit()
        with conn.cursor() as cur:
            cur.execute("""select o.org_key, s.source_system_key from org.organization o join org.source_system s
                            using (org_key) where o.org_code = %s""", (spec["org"],))
            row = cur.fetchall()
        if len(row) != 1:
            return fail("the organization is not registered once in the central database.")
        org_key, ssk = row[0]
        with conn.cursor() as cur:
            cur.execute("select count(*) from integration.sync_batch where org_key = %s and status = 'running'",
                        (org_key,))
            running = cur.fetchone()[0]
        if command == "check":
            if running:
                print(f"Note: {running} batch(es) for {spec['org']} are still running; the run's clean-up closes them.")
            print("Check only: nothing was loaded.")
            return 0
        if running:
            return fail(f"{running} batch(es) for {spec['org']} are still running; run the clean-up first.")

        statuses = {}
        for entity in V13:
            rows = data[entity]
            if entity == "control_totals":
                with conn.cursor() as cur:
                    rows, _ = merged_control_totals(cur, org_key, rows)
            statuses[entity] = load_v13(conn, org_key, ssk, entity, rows, spec, digest)

        for entity, (sql, shape) in V14_SQL.items():
            rows = data[entity]
            with conn.cursor() as cur:
                for i in range(0, len(rows), 5000):
                    cur.executemany(sql, [shape(org_key, r) for r in rows[i:i + 5000]])
                    conn.commit()
            print(f"  {entity:24} upserted")

        with conn.cursor() as cur:
            cur.execute("select array_agg(control_date) from core.source_control_total where org_key = %s", (org_key,))
            dates = cur.fetchone()[0] or []
            cur.execute("set local role omnispace_worker")
            cur.execute("select reporting.refresh_changed()")
            cur.execute("select integration.reconcile(%s::smallint, %s::date[])", (org_key, dates))
            cur.execute("""do $$ begin
                             if to_regprocedure('decision.evaluate()') is not null then execute 'select decision.evaluate()'; end if;
                           end $$""")
        conn.commit()
        with conn.cursor() as cur:
            cur.execute("""select count(*) filter (where status = 'match'), count(*) filter (where status <> 'match')
                             from integration.reconciliation where org_key = %s""", (org_key,))
            ok, bad = cur.fetchone()
        conn.commit()
        print(f"Reconciliation: {ok} day(s) match, {bad} day(s) differ.")
        failed = [e for e, s in statuses.items() if s == "failed"]
        if failed:
            return fail("these entities failed: " + ", ".join(failed))
    print("Finished.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
