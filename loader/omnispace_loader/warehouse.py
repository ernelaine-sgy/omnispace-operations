"""Warehouse writes: idempotent upserts per org, quarantine, bookkeeping. All SQL is parameterized."""
from __future__ import annotations

import hashlib
import json
from datetime import date
from decimal import Decimal

from psycopg.types.json import Jsonb

from .contract import manila_date, parse_ts, record_key

# column kinds: t text, i integer, ts timestamp, d date, m money, b boolean
SPEC = {
    "order_lines": dict(table="order_line", pk=[("source_order_line_id", "t")], cols=[
        ("source_order_id", "t"), ("line_no", "i"), ("order_ts", "ts"), ("order_status", "t"),
        ("source_status", "t"), ("channel_type", "t"), ("platform", "t"), ("region", "t"), ("province", "t"),
        ("city", "t"), ("payment_method", "t"), ("customer_ref", "t"), ("source_product_id", "t"),
        ("product_identity", "t"), ("quantity", "i"), ("unit_price", "m"), ("discount_amount", "m"),
        ("discount_basis", "t"), ("tax_amount", "m"), ("shipping_fee", "m"), ("unit_cost", "m"),
        ("cost_basis", "t"), ("currency_code", "t")],
        derived={"sales_date": ("d", lambda r: manila_date(r["order_ts"]))},
        defaults={"product_identity": "known"}),
    "returns": dict(table="return_line", pk=[("source_return_line_id", "t")], cols=[
        ("source_return_id", "t"), ("source_order_id", "t"), ("source_order_line_id", "t"),
        ("source_product_id", "t"), ("return_quantity", "i"), ("refund_amount", "m"), ("tax_refunded", "m"),
        ("reason", "t"), ("restocked", "b"), ("returned_at", "ts"), ("channel_type", "t"), ("currency_code", "t")],
        derived={"returned_date": ("d", lambda r: manila_date(r["returned_at"]))}, defaults={}),
    "products": dict(table="product", pk=[("source_product_id", "t")], cols=[
        ("product_name", "t"), ("sku", "t"), ("category", "t"), ("subcategory", "t"), ("brand", "t"),
        ("list_price", "m"), ("unit_cost", "m"), ("cost_basis", "t"), ("is_active", "b")],
        derived={}, defaults={}),
    "inventory_snapshots": dict(table="inventory_snapshot", pk=[("snapshot_date", "d"), ("source_product_id", "t")],
        cols=[("quantity_on_hand", "i"), ("quantity_reserved", "i"), ("reorder_level", "i"), ("unit_cost", "m"),
              ("cost_basis", "t"), ("currency_code", "t")], derived={}, defaults={}),
    "expenses": dict(table="expense", pk=[("source_expense_id", "t")], cols=[
        ("expense_date", "d"), ("category", "t"), ("description", "t"), ("amount", "m"), ("tax_amount", "m"),
        ("currency_code", "t")], derived={}, defaults={}),
    "targets": dict(table="target", pk=[("source_target_id", "t")], cols=[
        ("target_month", "d"), ("metric", "t"), ("target_amount", "m"), ("currency_code", "t")],
        derived={}, defaults={}),
    "control_totals": dict(table="control_total", pk=[("control_date", "d")], cols=[
        ("order_lines", "i"), ("net_sales", "m")], derived={}, defaults={}),
}
PG_TYPE = {"t": "text", "i": "integer", "ts": "timestamptz", "d": "date", "m": "numeric", "b": "boolean"}


def _conv(kind, v):
    if v is None:
        return None
    if kind == "ts":
        return parse_ts(v)
    if kind == "d":
        return date.fromisoformat(v)
    if kind == "m":
        return Decimal(v)
    return v


def _row(entity: str, rec: dict) -> dict:
    s = SPEC[entity]
    row = {c: _conv(k, rec.get(c, s["defaults"].get(c))) for c, k in s["pk"] + s["cols"]}
    for c, (_, fn) in s["derived"].items():
        row[c] = fn(rec)
    row["is_deleted"] = bool(rec.get("is_deleted", False))
    row["source_updated_at"] = parse_ts(rec["source_updated_at"])
    return row


def canonical(rec) -> str:
    return json.dumps(rec, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def upsert_records(cur, org: str, entity: str, recs: list[dict], batch_id: int | None) -> dict:
    """Load valid records. A record replaces the stored one only when its source_updated_at is not older."""
    out = dict(inserted=0, updated=0, unchanged=0, stale=0, tombstones=0)
    if not recs:
        return out
    s = SPEC[entity]
    pk = [c for c, _ in s["pk"]]
    rows = [_row(entity, r) for r in recs]
    # current versions of these keys, for this org only
    unnest = ", ".join(f"%s::{PG_TYPE[k]}[]" for _, k in s["pk"])
    cur.execute(
        f"select {', '.join(pk)}, source_updated_at, record from omnispace_wh.{s['table']} "
        f"where org_code = %s and ({', '.join(pk)}) in (select * from unnest({unnest}))",
        [org] + [[row[c] for row in rows] for c in pk])
    current = {tuple(r[:len(pk)]): (r[len(pk)], r[len(pk) + 1]) for r in cur.fetchall()}
    cols = pk + [c for c, _ in s["cols"]] + list(s["derived"]) + ["is_deleted", "source_updated_at"]
    sql = (f"insert into omnispace_wh.{s['table']} as t (org_code, {', '.join(cols)}, record, batch_id, loaded_at) "
           f"values (%s, {', '.join(['%s'] * len(cols))}, %s, %s, now()) "
           f"on conflict (org_code, {', '.join(pk)}) do update set "
           + ", ".join(f"{c} = excluded.{c}" for c in cols[len(pk):])
           + ", record = excluded.record, batch_id = excluded.batch_id, loaded_at = now() "
           "where excluded.source_updated_at >= t.source_updated_at")
    for rec, row in zip(recs, rows):
        k = tuple(row[c] for c in pk)
        old = current.get(k)
        if old is not None:
            if row["source_updated_at"] < old[0]:
                out["stale"] += 1
                continue
            if row["source_updated_at"] == old[0] and old[1] == rec:
                out["unchanged"] += 1
                continue
        cur.execute(sql, [org] + [row[c] for c in cols] + [Jsonb(rec), batch_id])
        out["inserted" if old is None else "updated"] += 1
        out["tombstones"] += row["is_deleted"]
        current[k] = (row["source_updated_at"], rec)
    return out


def quarantine(cur, org: str, entity: str, rec, reasons: list[str], batch_id: int | None) -> None:
    body = canonical(rec)
    ts = rec.get("source_updated_at") if isinstance(rec, dict) else None
    cur.execute(
        "insert into omnispace_wh.quarantine (org_code, entity, record_key, source_updated_at, reasons, record,"
        " record_md5, batch_id) values (%s, %s, %s, %s, %s, %s, %s, %s) "
        "on conflict (org_code, entity, coalesce(record_key, ''), record_md5) do update set "
        "last_seen_at = now(), times_seen = omnispace_wh.quarantine.times_seen + 1, batch_id = excluded.batch_id, "
        "reasons = excluded.reasons",
        [org, entity, record_key(entity, rec) if isinstance(rec, dict) else None,
         ts if isinstance(ts, str) else None, reasons, Jsonb(rec), hashlib.md5(body.encode()).hexdigest(), batch_id])


def apply_sql_file(conn, path) -> None:
    with conn.cursor() as cur:
        cur.execute(open(path).read())
    conn.commit()


WITHHELD_HEADER = ["control_date", "withheld_lines", "withheld_net_sales"]


def parse_withheld_csv(text: str) -> list[tuple[date, int, Decimal]]:
    """Read a store's per-date withheld export (see README, 'Withheld lines'). Rejects the whole file on any
    problem, naming the line, so a half-loaded export never changes a reconciliation."""
    import csv
    import io
    import re

    rows = list(csv.reader(io.StringIO(text.lstrip("﻿"))))
    rows = [r for r in rows if any(c.strip() for c in r)]
    if not rows or [c.strip().lower() for c in rows[0]] != WITHHELD_HEADER:
        raise ValueError("the first line must be exactly: " + ",".join(WITHHELD_HEADER))
    out, seen = [], set()
    for i, r in enumerate(rows[1:], start=2):
        if len(r) != 3:
            raise ValueError(f"line {i}: expected 3 values")
        d, n, net = (c.strip() for c in r)
        try:
            d = date.fromisoformat(d)
        except ValueError:
            raise ValueError(f"line {i}: control_date must look like 2026-12-01") from None
        if not re.fullmatch(r"\d{1,9}", n):
            raise ValueError(f"line {i}: withheld_lines must be a whole number, 0 or more")
        if not re.fullmatch(r"\d{1,12}(\.\d{1,2})?", net):
            raise ValueError(f"line {i}: withheld_net_sales must be an amount like 200.00, 0 or more")
        if d in seen:
            raise ValueError(f"line {i}: {d} appears twice")
        seen.add(d)
        out.append((d, int(n), Decimal(net).quantize(Decimal("0.01"))))
    return out
