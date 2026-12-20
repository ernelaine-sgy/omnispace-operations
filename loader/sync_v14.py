"""Contract v1.4 incremental/full sync from each store's omnispace_sync.get_v14_page RPC
into central core.* v1.4 analytics tables (non-blocking if an org has not installed v1.4 yet).
"""

import json
import os
import urllib.error
import urllib.request
import psycopg


def http_json(url: str, headers: dict, body: dict) -> dict:
    req = urllib.request.Request(
        url,
        data=json.dumps(body).encode("utf-8"),
        headers={"Accept": "application/json", **headers},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def sign_in(base_url: str, pub_key: str, email: str, password: str) -> str:
    try:
        res = http_json(
            f"{base_url.rstrip('/')}/auth/v1/token?grant_type=password",
            {"apikey": pub_key, "Content-Type": "application/json"},
            {"email": email, "password": password},
        )
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"HTTP {exc.code}: {detail}") from exc
    token = res.get("access_token")
    if not token:
        raise RuntimeError("No access_token returned")
    return token


def fetch_v14_all(base_url: str, pub_key: str, token: str, entity: str) -> list[dict]:
    headers = {
        "apikey": pub_key,
        "Authorization": f"Bearer {token}",
        "Content-Profile": "omnispace_sync",
        "Content-Type": "application/json",
    }
    rows: list[dict] = []
    since = "1970-01-01T00:00:00Z"
    after_key = None
    while True:
        payload = {"entity": entity, "updated_since": since, "after_key": after_key, "limit": 500}
        res = http_json(f"{base_url.rstrip('/')}/rest/v1/rpc/get_v14_page", headers, payload)
        batch = res.get("data") or []
        if not batch:
            break
        rows.extend(batch)
        cur = res.get("next_cursor")
        if not cur or len(batch) < 500:
            break
        since = cur.get("updated_since") or since
        after_key = cur.get("after_key")
    return rows


def sync_org(cur, org_code: str) -> None:
    url = os.environ.get(f"OMNISPACE_{org_code}_URL", "").strip()
    key = os.environ.get(f"OMNISPACE_{org_code}_PUBLISHABLE_KEY", "").strip()
    email = os.environ.get(f"OMNISPACE_{org_code}_SYNC_EMAIL", "").strip()
    pwd = os.environ.get(f"OMNISPACE_{org_code}_SYNC_PASSWORD", "").strip()
    if not (url and key and email and pwd):
        print(f"[{org_code}] Skipping v1.4 sync: credentials not set.")
        return

    cur.execute("select org_key from org.organization where org_code = %s", (org_code,))
    row = cur.fetchone()
    if not row:
        print(f"[{org_code}] Skipping v1.4 sync: org_code not found in central org.organization.")
        return
    org_key = row[0]

    try:
        token = sign_in(url, key, email, pwd)
    except Exception as exc:
        print(f"[{org_code}] Skipping v1.4 sync: sign-in failed ({exc}).")
        return

    # 1. Purchase Receipts
    try:
        receipts = fetch_v14_all(url, key, token, "v14_purchase_receipts")
        if receipts:
            cur.executemany(
                """
                insert into core.fact_purchase_receipts (
                  org_key, source_receipt_item_id, receipt_id, purchase_id, source_variant_id,
                  supplier_id, supplier_name, promised_receipt_date, actual_receipt_date,
                  received_at, received_qty, damaged_or_returned_qty
                ) values (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
                on conflict (org_key, source_receipt_item_id) do update set
                  receipt_id = excluded.receipt_id,
                  purchase_id = excluded.purchase_id,
                  source_variant_id = excluded.source_variant_id,
                  supplier_id = excluded.supplier_id,
                  supplier_name = excluded.supplier_name,
                  promised_receipt_date = excluded.promised_receipt_date,
                  actual_receipt_date = excluded.actual_receipt_date,
                  received_at = excluded.received_at,
                  received_qty = excluded.received_qty,
                  damaged_or_returned_qty = excluded.damaged_or_returned_qty
                """,
                [
                    (
                        org_key,
                        str(r["source_receipt_item_id"]),
                        r.get("receipt_id"),
                        r.get("purchase_id"),
                        r.get("source_variant_id"),
                        r.get("supplier_id"),
                        r.get("supplier_name") or "Unknown",
                        r.get("promised_receipt_date"),
                        r.get("actual_receipt_date"),
                        r.get("received_at"),
                        int(r.get("received_qty") or 0),
                        r.get("damaged_or_returned_qty"),
                    )
                    for r in receipts
                ],
            )
        print(f"[{org_code}] v14_purchase_receipts: {len(receipts)} upserted.")
    except urllib.error.HTTPError as exc:
        print(f"[{org_code}] v14_purchase_receipts not available yet (HTTP {exc.code}).")
        return
    except Exception as exc:
        print(f"[{org_code}] v14_purchase_receipts skipped ({exc}).")
        return

    # 2. Inventory Movements
    try:
        moves = fetch_v14_all(url, key, token, "v14_inventory_movements")
        if moves:
            cur.executemany(
                """
                insert into core.fact_inventory_movements (
                  org_key, source_movement_id, source_variant_id, movement_type,
                  quantity_delta, movement_timestamp, opening_units, receipt_id, stock_receipt_date
                ) values (%s,%s,%s,%s,%s,%s,%s,%s,%s)
                on conflict (org_key, source_movement_id) do update set
                  source_variant_id = excluded.source_variant_id,
                  movement_type = excluded.movement_type,
                  quantity_delta = excluded.quantity_delta,
                  movement_timestamp = excluded.movement_timestamp,
                  opening_units = excluded.opening_units,
                  receipt_id = excluded.receipt_id,
                  stock_receipt_date = excluded.stock_receipt_date
                """,
                [
                    (
                        org_key,
                        str(m["source_movement_id"]),
                        m.get("source_variant_id"),
                        m.get("movement_type") or "unknown",
                        int(m.get("quantity_delta") or 0),
                        m.get("movement_timestamp"),
                        m.get("opening_units"),
                        m.get("receipt_id"),
                        m.get("stock_receipt_date"),
                    )
                    for m in moves
                ],
            )
        print(f"[{org_code}] v14_inventory_movements: {len(moves)} upserted.")
    except Exception as exc:
        print(f"[{org_code}] v14_inventory_movements skipped ({exc}).")

    # 3. Product Variants
    try:
        variants = fetch_v14_all(url, key, token, "v14_product_variants")
        if variants:
            cur.executemany(
                """
                insert into core.dim_product_variant (
                  org_key, source_product_id, source_variant_id, sku, product_name, category,
                  size, color, material, sport_tag, season, audience, price_php, updated_at
                ) values (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,now())
                on conflict (org_key, source_variant_id) do update set
                  source_product_id = excluded.source_product_id,
                  sku = excluded.sku,
                  product_name = excluded.product_name,
                  category = excluded.category,
                  size = excluded.size,
                  color = excluded.color,
                  material = excluded.material,
                  sport_tag = excluded.sport_tag,
                  season = excluded.season,
                  audience = excluded.audience,
                  price_php = excluded.price_php,
                  updated_at = now()
                """,
                [
                    (
                        org_key,
                        str(v.get("source_product_id") or v["source_variant_id"]),
                        str(v["source_variant_id"]),
                        v.get("sku"),
                        v.get("product_name"),
                        v.get("category"),
                        v.get("size"),
                        v.get("color"),
                        v.get("material"),
                        v.get("sport_tag"),
                        v.get("season"),
                        v.get("audience"),
                        v.get("price_php"),
                    )
                    for v in variants
                ],
            )
        print(f"[{org_code}] v14_product_variants: {len(variants)} upserted.")
    except Exception as exc:
        print(f"[{org_code}] v14_product_variants skipped ({exc}).")


def main() -> None:
    central_dsn = os.environ.get("OMNISPACE_CENTRAL_DSN", "").strip()
    if not central_dsn:
        print("OMNISPACE_CENTRAL_DSN not set; skipping Contract v1.4 sync.")
        return
    orgs = [o.strip().upper() for o in os.environ.get("OMNISPACE_ORGS", "ZPU").split(",") if o.strip()]
    with psycopg.connect(central_dsn, autocommit=True) as conn:
        with conn.cursor() as cur:
            for org_code in orgs:
                sync_org(cur, org_code)


if __name__ == "__main__":
    main()
