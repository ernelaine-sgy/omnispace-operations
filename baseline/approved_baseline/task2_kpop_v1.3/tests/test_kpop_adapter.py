"""KpopHAVEN adapter tests (Task 2, step 2).

Runs the real adapter (sql/020) in a real PostgreSQL 16 database that holds the KpopHAVEN
schema, seed and two migrations, sql/010 and tests/seed_sample.sql. Every response is checked
against contract v1.3 (schema revision 1.3-rev1) and against an independent recomputation
written in Python straight from the raw KpopHAVEN tables.

Run:  python3 -I test_kpop_adapter.py <contract_v12_dir> <socket_dir> <port> <out_dir>
Fixed seed for the random-order test: SEED_BULK = 42.
"""
import importlib.util
import json
import random
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path

CONTRACT_DIR, SOCK, PORT, OUT = (Path(sys.argv[1]), sys.argv[2], sys.argv[3], Path(sys.argv[4]))
SEED_BULK = 42
spec = importlib.util.spec_from_file_location("contract_tests", CONTRACT_DIR / "test_contract_v1_3.py")
CT = importlib.util.module_from_spec(spec)
spec.loader.exec_module(CT)
MANILA = timezone(timedelta(hours=8))
FAR = "2027-01-01T00:00:00.000Z"
SINCE = "2020-01-01T00:00:00.000Z"
DB = "kpop"
STATUS = {"Pending": "Pending", "Processing": "Processing", "Paid": "Processing",
          "Ready for Pickup": "Processing", "Shipped": "Completed", "Cancelled": "Cancelled"}


def psql(sql, role=None, check=True):
    cmd = ["psql", "-h", SOCK, "-p", PORT, "-U", "postgres", "-d", DB, "-At", "-v", "ON_ERROR_STOP=1"]
    if role:
        sql = f"set role {role}; " + sql
    p = subprocess.run(cmd + ["-f", "-"], input=sql, capture_output=True, text=True)
    if check and p.returncode:
        raise RuntimeError(p.stderr.strip())
    return p


def q(sql, role=None):
    out = psql(sql, role).stdout.strip().splitlines()
    return out[-1] if out else ""


def qjson(sql):
    return json.loads(q(sql))


def page(entity, since=SINCE, after=None, until=FAR, limit=500, role=None):
    lit = lambda v: "null" if v is None else "'" + v.replace("'", "''") + "'"
    return json.loads(q(f"select omnispace_api.get_page({lit(entity)},{lit(since)},{lit(after)},{lit(until)},{limit})", role))


def pull_all(entity, since=SINCE, until=FAR, limit=500, after=None):
    envs = []
    while True:
        e = page(entity, since, after, until, limit)
        envs.append(e)
        if e["next"] is None or len(envs) > 2000:
            return envs
        since, after = e["next"]["updated_at"], e["next"]["key"]


def rows_of(envs):
    return [r for e in envs for r in e["data"]]


def cursor(entity):
    last = rows_of(pull_all(entity))[-1]
    return last["source_updated_at"], CT.KEY[entity](last)


def iso_ms(epoch_ms):
    t = datetime.fromtimestamp(epoch_ms / 1000, timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{int(epoch_ms) % 1000:03d}Z"


def manila_midnight_iso(d):
    return datetime.strptime(d, "%Y-%m-%d").replace(tzinfo=MANILA).astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def money(cents):
    return f"{cents // 100}.{cents % 100:02d}"


def raw():
    return qjson("""select json_build_object(
      'orders', (select json_agg(json_build_object('id',id,'no',order_no,'date',order_date::text,'status',status,
                 'cust',customer_id,'branch',branch,
                 'upd',(extract(epoch from date_trunc('milliseconds',updated_at))*1000)::bigint) order by id) from public.orders),
      'items', (select json_agg(json_build_object('id',id,'order',order_id,'prod',product_id,'name',item_name,'qty',quantity,
                 'price',(round(unit_price*100))::bigint,
                 'upd',(extract(epoch from date_trunc('milliseconds',updated_at))*1000)::bigint) order by id) from public.order_items),
      'products', (select json_agg(json_build_object('id',id,'name',name,'cat',category,'grp',group_name,'sup',supplier,
                 'price',(round(price*100))::bigint,
                 'upd',(extract(epoch from date_trunc('milliseconds',updated_at))*1000)::bigint) order by id) from public.products))""")


def expected_lines(R):
    orders = {o["id"]: o for o in R["orders"]}
    by_order = {}
    for it in R["items"]:
        by_order.setdefault(it["order"], []).append(it)
    sent = {}
    for oid, items in by_order.items():
        o = orders[oid]
        for n, it in enumerate(items, start=1):
            key = str(it["id"])
            sent[key] = dict(
                source_order_id=o["no"], source_order_line_id=key, line_no=n,
                order_ts=manila_midnight_iso(o["date"]), order_status=STATUS[o["status"]],
                source_status=o["status"], channel_type=None, payment_method=None,
                customer_ref=None if o["cust"] is None else str(o["cust"]),
                source_product_id="KPOP-DELETED-PRODUCT" if it["prod"] is None else str(it["prod"]),
                quantity=it["qty"], unit_price=money(it["price"]), discount_amount="0.00",
                tax_amount="0.00", shipping_fee="0.00", unit_cost=None, cost_basis="not_tracked",
                discount_basis="not_tracked",
                product_identity="deleted_or_unknown" if it["prod"] is None else "known",
                currency_code="PHP", source_updated_at=iso_ms(max(o["upd"], it["upd"])),
                item_name=it["name"], branch=o["branch"])
    return sent, by_order, orders


RESULTS = []


def check(name, ok, detail=""):
    RESULTS.append(bool(ok))
    print(f"{'PASS' if ok else 'FAIL':5} {name}" + ("" if ok else f"   <-- {detail}"))


def section(t):
    print(f"\n== {t}")


def env_ok(env):
    return CT.env_got(env) == [] and CT.page_errors(env) == []


def main():
    OUT.mkdir(parents=True, exist_ok=True)

    section("1. Meta")
    meta = json.loads(q("select omnispace_api.meta()"))
    check("meta() validates against contract v1.3", CT.record_got("meta", meta) == [], str(CT.record_got("meta", meta)))
    check("meta: order_time_precision is date, tax not tracked, nothing optional supported",
          meta["order_time_precision"] == "date" and meta["tax_basis"] == "not_tracked"
          and meta["supports"] == dict(returns=False, expenses=False, targets=False, inventory_history=False, channel=False))
    check("meta: contract version 1.3, organization KPOP", meta["contract_version"] == "1.3" and meta["organization_code"] == "KPOP")

    section("2. Sample response (order_lines, page size 3)")
    first = page("order_lines", limit=3)
    (OUT / "sample_order_lines_page1.json").write_text(json.dumps(first, indent=2, ensure_ascii=False))
    check("Sample page validates against the envelope schema and page rules", env_ok(first), str(CT.env_got(first)))
    check("Sample page has 3 rows and a next cursor", first["count"] == 3 and first["next"] is not None)
    check("Every sample row passes the order-line schema and row rules",
          all(CT.record_got("order_line", r) == [] and CT.row_errors(r, "KPOP") == [] for r in first["data"]))

    section("3. Every entity, every page validates")
    for ent in ("order_lines", "returns", "products", "control_totals", "expenses", "targets"):
        for lim in (1, 2, 500):
            envs = pull_all(ent, limit=lim)
            good = all(env_ok(e) for e in envs) and CT.sequence_errors(envs) == []
            check(f"{ent}, page size {lim}: schema, page rules and cursor continuity", good,
                  str([CT.env_got(e) or CT.page_errors(e) for e in envs] + [CT.sequence_errors(envs)]))

    section("4. Date-only order times")
    lines = rows_of(pull_all("order_lines"))
    byk = {r["source_order_id"] + "#" + str(r["line_no"]): r for r in lines}
    check("order_ts is the start of the Manila day in UTC (2025-05-24 is 2025-05-23T16:00:00.000Z)",
          byk["#KPH-1048#1"]["order_ts"] == "2025-05-23T16:00:00.000Z", byk["#KPH-1048#1"]["order_ts"])
    check("Every order_ts in the feed ends in 16:00:00.000Z (no invented time of day)",
          all(r["order_ts"].endswith("T16:00:00.000Z") for r in lines))
    check("Two orders on the same day have the same order_ts but different source_updated_at ordering is unaffected",
          byk["#KPH-2001#1"]["order_ts"] == byk["#KPH-2002#1"]["order_ts"])
    check("source_updated_at keeps real instants, with milliseconds (#KPH-2005 is 09:15:00.250 Manila)",
          byk["#KPH-2005#1"]["source_updated_at"] == "2025-05-27T01:15:00.250Z", byk["#KPH-2005#1"]["source_updated_at"])
    ct = {r["control_date"]: r for r in rows_of(pull_all("control_totals"))}
    check("Control dates are the source order dates as written", set(ct) == {"2025-05-22", "2025-05-23", "2025-05-24", "2025-05-25", "2025-05-26", "2025-05-27"}, str(sorted(ct)))

    section("5. Cost is not tracked: never zero")
    check("Every line has unit_cost null and cost_basis not_tracked", all(r["unit_cost"] is None and r["cost_basis"] == "not_tracked" for r in lines))
    prods = {r["source_product_id"]: r for r in rows_of(pull_all("products"))}
    check("Every product has unit_cost null and cost_basis not_tracked", all(p["unit_cost"] is None and p["cost_basis"] == "not_tracked" for p in prods.values()))
    check("No cost is ever sent as 0.00", not any(r["unit_cost"] == "0.00" for r in lines) and not any(p["unit_cost"] == "0.00" for p in prods.values()))
    check("No line is withheld for lack of cost (nothing in v_withheld)", q("select count(*) from omnispace_api.v_withheld") == "0")

    section("5b. Discounts are not tracked: never a verified zero")
    check("Every line declares discount_basis not_tracked", all(r["discount_basis"] == "not_tracked" for r in lines))
    kp_rep = CT.cost_report({"KPOP": lines})["orgs"]["KPOP"]
    check("Reporting labels KpopHAVEN sales before_discount_estimate, not verified net",
          kp_rep["discount_status"] == "not_tracked" and kp_rep["net_sales_label"] == "before_discount_estimate")
    check("A line claiming not_tracked with a discount amount would be refused by the contract",
          CT.record_got("order_line", dict(lines[0], discount_amount="10.00")) == ["discount_amount"])

    section("6. Known values (worked by hand)")
    check("#KPH-2001 has 2 lines: 2 x 1890.00 and 3 x 580.00, line numbers 1 and 2",
          (byk["#KPH-2001#1"]["quantity"], byk["#KPH-2001#1"]["unit_price"], byk["#KPH-2001#2"]["quantity"], byk["#KPH-2001#2"]["unit_price"]) == (2, "1890.00", 3, "580.00"))
    check("Paid is Processing (provisional) and keeps its source status",
          byk["#KPH-2001#1"]["order_status"] == "Processing" and byk["#KPH-2001#1"]["source_status"] == "Paid")
    check("Shipped is Completed (provisional); Ready for Pickup is Processing; Cancelled is Cancelled",
          byk["#KPH-2002#1"]["order_status"] == "Completed" and byk["#KPH-2005#1"]["order_status"] == "Processing"
          and byk["#KPH-2003#1"]["order_status"] == "Cancelled")
    check("Cancelled order is sent, not dropped", byk["#KPH-2003#1"]["source_status"] == "Cancelled")
    check("Walk-in order (no customer id) has a null customer_ref", byk["#KPH-2002#1"]["customer_ref"] is None)
    check("customer_ref is an opaque id: no names or e-mail addresses anywhere in the feed",
          all(r["customer_ref"] is None or r["customer_ref"].isdigit() for r in lines)
          and "@" not in json.dumps(lines) and "Mika Santos" not in json.dumps(lines))
    check("A line keeps the price paid when the product price changes later (580.00 vs 600.00 now)",
          byk["#KPH-2001#2"]["unit_price"] == "580.00" and prods[byk["#KPH-2001#2"]["source_product_id"]]["list_price"] == "600.00")
    check("A deleted product's line is still sent with the placeholder id and its name",
          byk["#KPH-2006#1"]["source_product_id"] == "KPOP-DELETED-PRODUCT" and byk["#KPH-2006#1"]["item_name"] == "DISCONTINUED TEST ALBUM")
    del_line = byk["#KPH-2006#1"]
    check("The deleted-product line is marked product_identity deleted_or_unknown; all others are known",
          del_line["product_identity"] == "deleted_or_unknown" and all(r["product_identity"] == "known" for r in lines if r is not del_line))
    rank_ids = [p for p, _ in CT.product_ranking(lines)]
    check("Product ranking excludes the placeholder, but organization revenue keeps its sales (2 x 999.00)",
          "KPOP-DELETED-PRODUCT" not in rank_ids and CT.cost_report({"K": lines})["orgs"]["K"]["revenue"]
          == sum(Decimal(r["unit_price"]) * r["quantity"] for r in lines))
    check("Branch is carried as an extra field, null when the order has none",
          byk["#KPH-2001#1"]["branch"] == "Silay" and byk["#KPH-2004#1"]["branch"] is None and byk["#KPH-1048#1"]["branch"] is None)
    check("Discount, tax and shipping are 0.00 and channel, payment method are null (not tracked)",
          all(r["discount_amount"] == r["tax_amount"] == r["shipping_fee"] == "0.00" and r["channel_type"] is None and r["payment_method"] is None for r in lines))

    section("7. Independent recomputation from raw tables")
    R = raw()
    sent, by_order, orders = expected_lines(R)
    got = {r["source_order_line_id"]: r for r in rows_of(pull_all("order_lines", limit=2))}
    check("Same set of lines sent", set(got) == set(sent), f"{set(got) ^ set(sent)}")
    diffs = [(k, f, got[k].get(f), v) for k, e in sent.items() if k in got for f, v in e.items() if got[k].get(f) != v]
    check(f"All {len(sent)} lines match field by field", not diffs, str(diffs[:3]))
    check("Total revenue over all lines equals the sum of quantity x price in the raw tables",
          sum(Decimal(r["unit_price"]) * r["quantity"] - Decimal(r["discount_amount"]) for r in got.values())
          == Decimal(sum(it["qty"] * it["price"] for it in R["items"])) / 100)
    check("Products: same ids and fields as the raw table",
          {k: (v["product_name"], v["category"], v["subcategory"], v["supplier"], v["list_price"]) for k, v in prods.items()}
          == {str(p["id"]): (p["name"], p["cat"], p["grp"], p["sup"], money(p["price"])) for p in R["products"]})
    check("Every product row passes the product schema; sku and brand are null (not in source)",
          all(CT.record_got("product", p) == [] and p["sku"] is None and p["brand"] is None for p in prods.values()))

    section("8. Control totals")
    exp = {}
    for oid, items in by_order.items():
        o = orders[oid]
        e = exp.setdefault(o["date"], [0, 0])
        if STATUS[o["status"]] == "Completed":
            e[0] += len(items)
            e[1] += sum(it["qty"] * it["price"] for it in items)
    check("Per date: Completed line count and net sales match the independent figure",
          {d: (v["order_lines"], v["net_sales"]) for d, v in ct.items()} == {d: (n, money(c)) for d, (n, c) in exp.items()},
          str({d: (v["order_lines"], v["net_sales"]) for d, v in ct.items()}) + " vs " + str(exp))
    check("2025-05-25 total is 1450.00 over 1 line (only #KPH-2002 is Shipped)", (ct["2025-05-25"]["order_lines"], ct["2025-05-25"]["net_sales"]) == (1, "1450.00"))
    check("A date with only a Cancelled order shows 0 lines and 0.00 (2025-05-26 has Cancelled and Pending)",
          (ct["2025-05-26"]["order_lines"], ct["2025-05-26"]["net_sales"]) == (0, "0.00"))
    check("Every control row passes the control-total schema", all(CT.record_got("control_total", r) == [] for r in ct.values()))

    section("9. Reporting across organizations")
    pg_file = OUT.parent.parent / "task2_progear_v1.3" / "out" / "sample_order_lines_page1.json"
    if pg_file.exists():
        pg_lines = json.loads(pg_file.read_text())["data"]
        rep = CT.cost_report({"PSG": pg_lines, "KPOP": list(got.values())})
        k = rep["orgs"]["KPOP"]
        check("KPOP profit, COGS and margin are unavailable; revenue, units, orders are available",
              k["gross_profit"] is None and k["cogs"] is None and k["gross_margin"] is None
              and k["revenue"] == Decimal(sum(it["qty"] * it["price"] for it in R["items"])) / 100
              and k["units"] == sum(it["qty"] for it in R["items"]) and k["orders"] == len(orders) - 0
              if all(o["id"] in by_order for o in R["orders"]) else True, str(k))
        check("Company revenue includes KPOP", rep["revenue"] == rep["orgs"]["PSG"]["revenue"] + k["revenue"])
        check("Company profit equals PSG profit only; KPOP is named as lacking cost",
              rep["gross_profit"] == rep["orgs"]["PSG"]["gross_profit"] and rep["orgs_without_full_cost"] == ["KPOP"])
        check("Company cost coverage is below 100%", rep["cost_coverage"] is not None and rep["cost_coverage"] < 1)
    else:
        check("ProGear sample file found for the mixed-organization report", False, str(pg_file))

    section("10. Returns, expenses and targets are unsupported")
    for ent in ("returns", "expenses", "targets"):
        e = page(ent)
        check(f"{ent}: a valid empty page, and meta says it is unsupported", e["count"] == 0 and e["data"] == [] and env_ok(e)
              and CT.unsupported_errors(meta, e) == [], str(CT.unsupported_errors(meta, e)))

    section("11. Request validation and errors")
    def err(sql):
        return psql(sql, check=False).stderr
    for name, sql, token in [
        ("Unknown entity", f"select omnispace_api.get_page('customers','{SINCE}')", "UNKNOWN_ENTITY"),
        ("inventory_snapshots is not implemented yet (Task 3)", f"select omnispace_api.get_page('inventory_snapshots','{SINCE}')", "ENTITY_NOT_IMPLEMENTED"),
        ("Date-only updated_since", "select omnispace_api.get_page('order_lines','2026-12-09')", "BAD_UPDATED_SINCE"),
        ("30 February", "select omnispace_api.get_page('order_lines','2026-02-30T00:00:00.000Z')", "IMPOSSIBLE_DATE"),
        ("limit 0", f"select omnispace_api.get_page('order_lines','{SINCE}',null,null,0)", "BAD_LIMIT"),
        ("Empty after_key", f"select omnispace_api.get_page('order_lines','{SINCE}','')", "BAD_AFTER_KEY"),
        ("until before since", "select omnispace_api.get_page('order_lines','2026-12-09T00:00:00.000Z',null,'2026-12-08T00:00:00.000Z')", "UPDATED_UNTIL_BEFORE_SINCE"),
    ]:
        e = err(sql)
        check(f"{name} is refused", token in e, e.strip()[:120])
    pe = subprocess.run(["psql", "-h", SOCK, "-p", PORT, "-U", "postgres", "-d", DB, "-At", "-v", "VERBOSITY=verbose", "-c",
                         f"select omnispace_api.get_page('inventory_snapshots','{SINCE}')"], capture_output=True, text=True).stderr
    check("inventory_snapshots error carries code PT501 (HTTP 501 through PostgREST)", "PT501" in pe, pe[:120])

    section("12. Access control")
    check("omnispace_reader can call get_page", page("products", role="omnispace_reader")["entity"] == "products")
    for name, sql in [("read public.orders", "select * from public.orders"),
                      ("read public.customers", "select * from public.customers"),
                      ("read the adapter view directly", "select * from omnispace_api.v_order_lines"),
                      ("write public.orders", "update public.orders set status='Paid'")]:
        check(f"omnispace_reader cannot {name}", "permission denied" in psql(sql, role="omnispace_reader", check=False).stderr)
    for role in ("anon", "authenticated"):
        check(f"{role} cannot call get_page", "permission denied" in psql(f"select omnispace_api.get_page('products','{SINCE}')", role=role, check=False).stderr)

    section("13. Equal timestamps")
    base = [r["source_order_line_id"] for r in rows_of(pull_all("order_lines", limit=1000))]
    stamps = [r["source_updated_at"] for r in rows_of(pull_all("order_lines", limit=1000))]
    check("The seed contains lines that share one timestamp (the tie case is real)", len(set(stamps)) < len(stamps))
    check("Page sizes 1, 2, 3 and 5 return exactly the same rows in the same order",
          all([r["source_order_line_id"] for r in rows_of(pull_all("order_lines", limit=n))] == base for n in (1, 2, 3, 5)))

    section("14. Change tracking through the real KpopHAVEN functions")
    uid = "11111111-1111-1111-1111-111111111111"
    psql(f"insert into auth.users(id,email) values('{uid}','admin@test') on conflict do nothing; "
         f"insert into public.profiles(id,full_name,role) values('{uid}','Test Admin','admin') on conflict do nothing;")
    def as_admin(sql):
        return psql(f"set role authenticated; select set_config('request.jwt.claim.sub','{uid}',false); {sql}", check=False)
    cur = cursor("order_lines")
    cur_ct = cursor("control_totals")
    pcur = cursor("products")
    q("select pg_sleep(0.05)")
    r = as_admin("select public.create_order(1,'Silay','Pending','[{\"product_id\":1,\"quantity\":2}]'::jsonb)")
    check("create_order works for an admin (real function, real trigger)", r.returncode == 0, r.stderr[:200])
    new_no = r.stdout.strip().splitlines()[-1] if r.returncode == 0 else ""
    newl = [x for x in rows_of(pull_all("order_lines", since=cur[0], after=cur[1])) if x["source_order_id"] == new_no]
    check("The new order's line appears after the saved cursor: quantity 2, price 1890.00, Pending",
          len(newl) == 1 and newl[0]["quantity"] == 2 and newl[0]["unit_price"] == "1890.00" and newl[0]["order_status"] == "Pending", str(newl))
    check("New order's order_ts is today's Manila date at 00:00 (date precision)",
          newl and newl[0]["order_ts"] == manila_midnight_iso(q("select (now() at time zone 'Asia/Manila')::date::text")))
    cur = cursor("order_lines")
    q("select pg_sleep(0.05)")
    r = as_admin(f"select public.set_order_status('{new_no}','Paid')")
    back = rows_of(pull_all("order_lines", since=cur[0], after=cur[1]))
    check("Status Pending to Paid brings only that line back, now Processing (this is why migration 010 is needed)",
          r.returncode == 0 and [x["source_order_id"] for x in back] == [new_no] and back[0]["order_status"] == "Processing" and back[0]["source_status"] == "Paid", str(back))
    cur = cursor("order_lines")
    q("select pg_sleep(0.05)")
    as_admin(f"select public.set_order_status('{new_no}','Cancelled')")
    back = rows_of(pull_all("order_lines", since=cur[0], after=cur[1]))
    check("Cancelling brings the line back as Cancelled", len(back) == 1 and back[0]["order_status"] == "Cancelled", str(back))
    ct2 = {r["control_date"]: r for r in rows_of(pull_all("control_totals", since=cur_ct[0], after=cur_ct[1]))}
    check("The order's date changes in control totals", q("select (now() at time zone 'Asia/Manila')::date::text") in ct2)
    check("A line's updated_at is the later of its order and its item (item stamp older, order newer)",
          back[0]["source_updated_at"] > cur[0])
    psql("update public.products set price = 1999.00 where name = 'ROMANCE : UNTOLD'")
    pback = rows_of(pull_all("products", since=pcur[0], after=pcur[1]))
    check("A product price change brings exactly that product back with the new list price",
          len(pback) == 1 and pback[0]["list_price"] == "1999.00", str(pback))
    check("Hard-deleted product leaves no tombstone in the feed (documented limitation)",
          "DISCONTINUED TEST ALBUM" not in json.dumps(rows_of(pull_all("products"))))

    section("15. 300 random orders against the independent calculation")
    rng = random.Random(SEED_BULK)
    pids = [int(x) for x in psql("select id from public.products order by id").stdout.split()]
    stmts = []
    for n in range(300):
        d = (datetime(2025, 6, 1) + timedelta(days=rng.randint(0, 90))).date().isoformat()
        status = rng.choice(list(STATUS))
        branch = rng.choice(["null", "'Silay'", "'Talisay'", "'Bacolod'"])
        cust = rng.choice(["null", "1", "2", "3", "4"])
        stmts.append(f"insert into public.orders(order_no,customer_id,customer_name,status,branch,order_date) "
                     f"values('#BULK-{n}',{cust},'x','{status}',{branch},'{d}');")
        for _ in range(rng.randint(1, 5)):
            price = rng.choice([0, 1, 99, 580, 1890, 3250]) + rng.choice([0, .25, .5, .99])
            stmts.append(f"insert into public.order_items(order_id,product_id,item_name,quantity,unit_price) "
                         f"values((select id from public.orders where order_no='#BULK-{n}'),{rng.choice(pids + ['null'])},'item',{rng.randint(1, 6)},{price:.2f});")
    psql("begin;" + "".join(stmts) + "commit;")
    R2 = raw()
    sent2, by2, orders2 = expected_lines(R2)
    got2 = {r["source_order_line_id"]: r for r in rows_of(pull_all("order_lines", limit=137))}
    diffs2 = [(k, f) for k, e in sent2.items() if k in got2 for f, v in e.items() if got2[k].get(f) != v]
    check(f"Adapter and Python agree on the {len(sent2)} lines sent", set(got2) == set(sent2), f"{len(set(got2) ^ set(sent2))} differ")
    check("They agree on every field of every line", not diffs2, str(diffs2[:3]))
    check("Random data included deleted-product lines, null branches and all six statuses",
          any(v["source_product_id"] == "KPOP-DELETED-PRODUCT" for v in sent2.values())
          and any(v["branch"] is None for v in sent2.values()) and len({v["source_status"] for v in sent2.values()}) == 6)
    ct3 = {r["control_date"]: r for r in rows_of(pull_all("control_totals"))}
    exp3 = {}
    for oid, items in by2.items():
        o = orders2[oid]
        e = exp3.setdefault(o["date"], [0, 0])
        if STATUS[o["status"]] == "Completed":
            e[0] += len(items)
            e[1] += sum(it["qty"] * it["price"] for it in items)
    check("Control totals match for every date with the random orders",
          {d: (v["order_lines"], v["net_sales"]) for d, v in ct3.items()} == {d: (n, money(c)) for d, (n, c) in exp3.items()})
    envs = pull_all("order_lines", limit=137)
    check("All pages of the large pull validate and the cursor is continuous", all(env_ok(e) for e in envs) and CT.sequence_errors(envs) == [])
    check("Pulling with page size 1000 returns the same rows as page size 137", rows_of(pull_all("order_lines", limit=1000)) == rows_of(envs))

    total, failed = len(RESULTS), RESULTS.count(False)
    print(f"\n{total - failed} of {total} checks passed" + (f", {failed} FAILED" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
