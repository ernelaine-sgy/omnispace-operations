"""ProGear adapter tests (Task 2, step 1).

Runs the real adapter (sql/020) inside a real PostgreSQL 16 database that holds the nine
ProGear migrations, sql/010 and tests/seed_sample.sql, then checks every response against
the Task 1 contract (schema revision 1.3-rev1) and against an independent recomputation
written in Python straight from the raw ProGear tables.

Run:  python3 -I test_progear_adapter.py <contract_dir> <socket_dir> <port> <out_dir>
Fixed seed for the random-order test: SEED_BULK = 42.
"""
import importlib.util
import json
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
SINCE = "2026-01-01T00:00:00.000Z"


# ---------------------------------------------------------------- database access
def psql(sql, role=None, check=True):
    cmd = ["psql", "-h", SOCK, "-p", PORT, "-U", "postgres", "-d", "progear", "-At", "-v", "ON_ERROR_STOP=1"]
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
    sql = f"select omnispace_api.get_page({lit(entity)},{lit(since)},{lit(after)},{lit(until)},{limit})"
    return json.loads(q(sql, role))


def pull_all(entity, since=SINCE, until=FAR, limit=500, after=None):
    envs = []
    while True:
        e = page(entity, since, after, until, limit)
        envs.append(e)
        if e["next"] is None or len(envs) > 2000:
            return envs
        since, after = e["next"]["updated_at"], e["next"]["key"]


def cursor(entity):
    """(updated_at, key) of the last row, as a client would save it after a full pull."""
    rows = rows_of(pull_all(entity))
    last = rows[-1]
    return last["source_updated_at"], CT.KEY[entity](last)


def rows_of(envs):
    return [r for e in envs for r in e["data"]]


# ---------------------------------------------------------------- independent recomputation
def iso_ms(epoch_ms):
    t = datetime.fromtimestamp(epoch_ms / 1000, timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{int(epoch_ms) % 1000:03d}Z"


def money(cents):
    return f"{cents // 100}.{cents % 100:02d}"


def largest_remainder(total_c, weights):
    base = sum(weights)
    fl = [total_c * w // base for w in weights]
    rem = [total_c * w % base for w in weights]
    left = total_c - sum(fl)
    for i in sorted(range(len(weights)), key=lambda i: (-rem[i], i))[:left]:
        fl[i] += 1
    return fl


STATUS = {"Pending": "Pending", "Confirmed": "Processing", "Processing": "Processing",
          "Ready for Pickup": "Processing", "Completed": "Completed", "Cancelled": "Cancelled"}


def raw():
    return qjson("""select json_build_object(
      'sales', (select json_agg(json_build_object('id',id,'no',order_number,'ms',(extract(epoch from order_date)*1000)::bigint,
                 'status',status,'disc',(round(discount*100))::bigint,'cust',customer_id,'pay',payment_method,
                 'upd',(extract(epoch from date_trunc('milliseconds',updated_at))*1000)::bigint) order by id) from public.sales),
      'items', (select json_agg(json_build_object('id',id,'sale',sale_id,'var',variant_id,'qty',quantity,
                 'price',(round(unit_price*100))::bigint,
                 'upd',(extract(epoch from date_trunc('milliseconds',updated_at))*1000)::bigint) order by id) from public.sale_items),
      'buys', (select json_agg(json_build_object('id',pi.id,'var',pi.variant_id,'cost',(round(pi.unit_cost*100))::bigint,
                 'date',pu.purchase_date::text,'status',pu.status,
                 'upd',(extract(epoch from date_trunc('milliseconds',greatest(pu.updated_at,pi.updated_at)))*1000)::bigint))
                 from public.purchase_items pi join public.purchases pu on pu.id=pi.purchase_id))""")


def expected_lines(R):
    """Order lines the adapter should send, and those it should withhold, from raw rows only."""
    sales = {s["id"]: s for s in R["sales"]}
    by_sale = {}
    for it in R["items"]:
        by_sale.setdefault(it["sale"], []).append(it)
    sent, withheld = {}, {}
    for sid, items in by_sale.items():
        s = sales[sid]
        gross = [it["qty"] * it["price"] for it in items]
        reason, alloc = None, [0] * len(items)
        if s["disc"] > 0:
            try:
                alloc = [int(Decimal(x) * 100) for x in
                         CT.allocate(money(s["disc"]), [money(g) for g in gross])]
            except CT.AllocationError as e:
                reason, alloc = f"DISCOUNT_ALLOCATION_REFUSED:{e}", [0] * len(items)
        mdate = datetime.fromtimestamp(s["ms"] / 1000, MANILA).date().isoformat()
        for n, (it, g, a) in enumerate(zip(items, gross, alloc), start=1):
            cands = [b for b in R["buys"] if b["var"] == it["var"] and b["status"] == "Received" and b["date"] <= mdate]
            cost = max(cands, key=lambda b: (b["date"], b["id"])) if cands else None
            key = str(it["id"])
            if reason is None and s["status"] not in STATUS:
                reason = f"UNMAPPED_STATUS:{s['status']}"
            if reason:
                withheld[key] = reason
                continue
            sent[key] = dict(
                source_order_id=s["no"], source_order_line_id=key, line_no=n, order_ts=iso_ms(s["ms"]),
                order_status=STATUS[s["status"]], source_status=s["status"], payment_method=s["pay"],
                customer_ref=None if s["cust"] is None else str(s["cust"]),
                source_product_id=str(it["var"]), quantity=it["qty"], unit_price=money(it["price"]),
                discount_amount=money(a),
                unit_cost=None if cost is None else money(cost["cost"]),
                cost_basis="not_tracked" if cost is None else "standard", discount_basis="tracked",
                source_updated_at=iso_ms(max(s["upd"], it["upd"], cost["upd"] if cost else 0)))
    return sent, withheld, by_sale, sales


# ---------------------------------------------------------------- runner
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
    check("meta() validates against the contract schema", CT.record_got("meta", meta) == [], str(CT.record_got("meta", meta)))
    check("meta declares: returns yes, expenses/targets/channel no, tax not tracked",
          meta["supports"] == dict(returns=True, expenses=False, targets=False, inventory_history=False, channel=False)
          and meta["tax_basis"] == "not_tracked")

    section("2. Sample response (order_lines, page size 3)")
    first = page("order_lines", limit=3)
    (OUT / "sample_order_lines_page1.json").write_text(json.dumps(first, indent=2, ensure_ascii=False))
    check("Sample page validates against the envelope schema and page rules", env_ok(first), str(CT.env_got(first)))
    check("Sample page has 3 rows and a next cursor", first["count"] == 3 and first["next"] is not None)
    check("Every sample row passes the order-line schema and row rules",
          all(CT.record_got("order_line", r) == [] for r in first["data"]))

    section("3. Every entity, every page validates")
    for ent in ("order_lines", "returns", "products", "control_totals", "expenses", "targets"):
        for lim in (1, 2, 500):
            envs = pull_all(ent, limit=lim)
            good = all(env_ok(e) for e in envs) and CT.sequence_errors(envs) == []
            check(f"{ent}, page size {lim}: schema, page rules and cursor continuity", good,
                  str([CT.env_got(e) or CT.page_errors(e) for e in envs] + [CT.sequence_errors(envs)]))

    section("4. Known values (worked by hand)")
    R = raw()
    lines = {r["source_order_id"] + "#" + str(r["line_no"]): r for r in rows_of(pull_all("order_lines"))}
    check("PSG-0001 line 1: 100.00 discount over 3000.00 and 800.00 gives 78.95; cost 650.00 from PO-2",
          lines["PSG-0001#1"]["discount_amount"] == "78.95" and lines["PSG-0001#1"]["unit_cost"] == "650.00")
    check("PSG-0001 line 2: 21.05 discount, cost 300.00",
          lines["PSG-0001#2"]["discount_amount"] == "21.05" and lines["PSG-0001#2"]["unit_cost"] == "300.00")
    check("PSG-0007: 100.00 over three equal lines is 33.34, 33.33, 33.33; cost 700.00 from PO-4",
          [lines[f"PSG-0007#{i}"]["discount_amount"] for i in (1, 2, 3)] == ["33.34", "33.33", "33.33"]
          and lines["PSG-0007#1"]["unit_cost"] == "700.00")
    check("PSG-0006: 0.01 discount goes to the first of three lines",
          [lines[f"PSG-0006#{i}"]["discount_amount"] for i in (1, 2, 3)] == ["0.01", "0.00", "0.00"])
    check("PSG-0006 'Ready for Pickup' is Processing (provisional) and keeps its source status",
          lines["PSG-0006#1"]["order_status"] == "Processing" and lines["PSG-0006#1"]["source_status"] == "Ready for Pickup")
    check("PSG-0002 walk-in sale has a null customer_ref", lines["PSG-0002#1"]["customer_ref"] is None)
    check("PSG-0003 cancelled order is sent as Cancelled, not dropped", lines["PSG-0003#1"]["order_status"] == "Cancelled")
    check("PSG-0004 (discount above gross) is not sent",  "PSG-0004#1" not in lines)
    check("PSG-0005 (no cost yet) IS sent, with unit_cost null and cost_basis not_tracked, never 0.00",
          lines["PSG-0005#1"]["unit_cost"] is None and lines["PSG-0005#1"]["cost_basis"] == "not_tracked")
    check("Every line declares discount_basis tracked (ProGear records the sale discount)", all(l["discount_basis"] == "tracked" for l in lines.values()))
    check("A tracked line with a verified 0.00 discount is valid under v1.3", any(l["discount_amount"] == "0.00" and CT.record_got("order_line", l) == [] for l in lines.values()))
    check("Lines with a cost say cost_basis standard (estimated from purchases, not recorded at sale)",
          lines["PSG-0001#1"]["cost_basis"] == "standard")
    wh = {(r.split("|")[0], r.split("|")[1]): r.split("|")[2] for r in
          psql("select entity, reference, reason from omnispace_api.v_withheld").stdout.strip().splitlines()}
    check("v_withheld names the refused discount and nothing else; a missing cost is no longer a reason to withhold",
          wh == {("order_lines", "PSG-0004"): "DISCOUNT_ALLOCATION_REFUSED:AMOUNT_EXCEEDS_GROSS"}, str(wh))
    gaps = {(r.split("|")[0], r.split("|")[1]) for r in psql("select entity, reference from omnispace_api.v_cost_gaps").stdout.strip().splitlines()}
    check("v_cost_gaps keeps the gaps visible: line PSG-0005 and product TJ-M", gaps == {("order_lines", "PSG-0005"), ("products", "TJ-M")}, str(gaps))

    section("5. Independent recomputation from raw tables")
    sent, withheld, by_sale, sales = expected_lines(R)
    got = {r["source_order_line_id"]: r for r in rows_of(pull_all("order_lines", limit=2))}
    check("Same set of lines sent", set(got) == set(sent), f"only adapter: {set(got)-set(sent)}, only python: {set(sent)-set(got)}")
    diffs = [(k, f, got[k].get(f), v) for k, e in sent.items() if k in got for f, v in e.items() if got[k].get(f) != v]
    check(f"All {len(sent)} lines match field by field (discount, cost, status, timestamps, ids)", not diffs, str(diffs[:3]))
    got_wh = {r.split("|")[0]: r.split("|")[1] for r in psql(
        "select record_key, reason from omnispace_api.v_withheld where entity='order_lines'").stdout.strip().splitlines()}
    check("Same set of withheld lines, same reasons", got_wh == withheld, f"{got_wh} vs {withheld}")
    check("Order-line adapter output never breaks the contract's own row rules",
          all(CT.row_errors(r, meta["organization_code"]) == [] for r in got.values()))

    section("6. Returns")
    rets = {r["source_return_line_id"]: r for r in rows_of(pull_all("returns"))}
    r1 = sorted((r for r in rets.values() if r["source_return_id"] == "RET-0001"), key=lambda r: int(r["source_return_line_id"]))
    check("RET-0001: 1500.00 refund split 978.26 / 521.74 by returned value",
          [r["refund_amount"] for r in r1] == ["978.26", "521.74"], str([r["refund_amount"] for r in r1]))
    check("RET-0001 lines point to their sale lines and are effective", all(r["is_deleted"] is False for r in r1)
          and {r["source_order_line_id"] for r in r1} == {k for k, v in sent.items() if v["source_order_id"] == "PSG-0001"})
    r2 = [r for r in rets.values() if r["source_return_id"] == "RET-0002"]
    check("RET-0002 (Pending) is sent as a tombstone, is_deleted = true", len(r2) == 1 and r2[0]["is_deleted"] is True)
    check("Every return row passes the return-line schema", all(CT.record_got("return_line", r) == [] for r in rets.values()))
    check("Refund per return adds back to the header refund exactly",
          sum(Decimal(r["refund_amount"]) for r in r1) == Decimal(q("select refund_amount from public.returns where return_number='RET-0001'")))

    section("7. Products")
    prods = {r["sku"]: r for r in rows_of(pull_all("products"))}
    check("All three variants are sent; TJ-M has no received purchase so its cost is null / not_tracked",
          set(prods) == {"CR-9-BLK", "PR-1", "TJ-M"} and prods["TJ-M"]["unit_cost"] is None and prods["TJ-M"]["cost_basis"] == "not_tracked", str(set(prods)))
    check("CR-9-BLK: name with size and colour, department as category, latest received cost 700.00, brand Apex",
          prods["CR-9-BLK"]["product_name"] == "Court Runner Shoe (9, Black)" and prods["CR-9-BLK"]["category"] == "Sports Footwear"
          and prods["CR-9-BLK"]["unit_cost"] == "700.00" and prods["CR-9-BLK"]["brand"] == "Apex")
    check("PR-1 has no size or colour so the name has no brackets", prods["PR-1"]["product_name"] == "Pro Racket")
    check("Every product row passes the product schema", all(CT.record_got("product", r) == [] for r in prods.values()))

    section("8. Control totals")
    ct = {r["control_date"]: r for r in rows_of(pull_all("control_totals"))}
    exp = {}
    for sid, items in by_sale.items():
        s = sales[sid]
        d = datetime.fromtimestamp(s["ms"] / 1000, MANILA).date().isoformat()
        gross = [it["qty"] * it["price"] for it in items]
        try:
            alloc = [int(Decimal(x) * 100) for x in CT.allocate(money(s["disc"]), [money(g) for g in gross])] if s["disc"] > 0 else [0] * len(items)
        except CT.AllocationError:
            alloc = [0] * len(items)
        e = exp.setdefault(d, [0, 0])
        if STATUS.get(s["status"]) == "Completed":
            e[0] += len(items)
            e[1] += sum(gross) - sum(alloc)
    check("Per Manila date: Completed line count and net sales match the independent figure",
          {d: (v["order_lines"], v["net_sales"]) for d, v in ct.items()} == {d: (n, money(c)) for d, (n, c) in exp.items()},
          f"{ {d:(v['order_lines'],v['net_sales']) for d,v in ct.items()} } vs {exp}")
    check("12-05 total is 3000 + 800 - 100 = 3700.00 over 2 lines", (ct["2026-12-05"]["order_lines"], ct["2026-12-05"]["net_sales"]) == (2, "3700.00"))
    check("Control totals include withheld Completed lines (PSG-0004, PSG-0005), so a gap stays visible",
          ct["2026-12-09"]["order_lines"] == 3 + 1 + 1)
    check("Every control row passes the control-total schema", all(CT.record_got("control_total", r) == [] for r in ct.values()))

    section("9. Equal timestamps against the real database")
    ts = {r["source_updated_at"] for r in rows_of(pull_all("order_lines"))}
    check("All seed lines share very few timestamps (the tie case is real)", len(ts) <= 3, str(len(ts)))
    base = [r["source_order_line_id"] for r in rows_of(pull_all("order_lines", limit=1000))]
    check("Page size 1, 2, 3 and 5 return exactly the same rows in the same byte order",
          all([r["source_order_line_id"] for r in rows_of(pull_all("order_lines", limit=n))] == base for n in (1, 2, 3, 5)))
    check("That order is byte order of the key (\"10\" before \"2\")",
          base == sorted(base, key=lambda k: (next(r for r in rows_of(pull_all('order_lines')) if r['source_order_line_id']==k)['source_updated_at'], k.encode())))

    section("10. Request validation and errors")
    def err(sql):
        p = psql(sql, check=False)
        return p.stderr
    for name, sql, token in [
        ("Unknown entity", "select omnispace_api.get_page('customers','%s')" % SINCE, "UNKNOWN_ENTITY"),
        ("inventory_snapshots is not implemented yet (Task 3)", "select omnispace_api.get_page('inventory_snapshots','%s')" % SINCE, "ENTITY_NOT_IMPLEMENTED"),
        ("Date-only updated_since", "select omnispace_api.get_page('order_lines','2026-12-09')", "BAD_UPDATED_SINCE"),
        ("Offset timestamp", "select omnispace_api.get_page('order_lines','2026-12-09T10:00:00.000+08:00')", "BAD_UPDATED_SINCE"),
        ("30 February", "select omnispace_api.get_page('order_lines','2026-02-30T00:00:00.000Z')", "IMPOSSIBLE_DATE"),
        ("limit 0", "select omnispace_api.get_page('order_lines','%s',null,null,0)" % SINCE, "BAD_LIMIT"),
        ("limit 1001", "select omnispace_api.get_page('order_lines','%s',null,null,1001)" % SINCE, "BAD_LIMIT"),
        ("Empty after_key", "select omnispace_api.get_page('order_lines','%s','')" % SINCE, "BAD_AFTER_KEY"),
        ("after_key with a space", "select omnispace_api.get_page('order_lines','%s',' 1')" % SINCE, "BAD_AFTER_KEY"),
        ("until before since", "select omnispace_api.get_page('order_lines','2026-12-09T00:00:00.000Z',null,'2026-12-08T00:00:00.000Z')", "UPDATED_UNTIL_BEFORE_SINCE"),
    ]:
        e = err(sql)
        check(f"{name} is refused", token in e, e.strip()[:120])
    check("inventory_snapshots error carries code PT501 (HTTP 501 through PostgREST)",
          "PT501" in psql("\\set VERBOSITY verbose\nselect omnispace_api.get_page('inventory_snapshots','%s')" % SINCE, check=False).stderr or
          "PT501" in subprocess.run(["psql","-h",SOCK,"-p",PORT,"-U","postgres","-d","progear","-At","-v","VERBOSITY=verbose","-c",
              "select omnispace_api.get_page('inventory_snapshots','%s')" % SINCE],capture_output=True,text=True).stderr)
    check("Default updated_until is about 60 seconds before now",
          abs(datetime.strptime(page("order_lines", until=None)["updated_until"], "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc)
              - (datetime.now(timezone.utc) - timedelta(seconds=60))).total_seconds() < 5)
    check("Rows newer than updated_until are not returned", page("order_lines", until="2026-12-05T00:00:00.000Z")["count"] == 0)
    check("Same request twice gives the same data", page("order_lines", limit=4)["data"] == page("order_lines", limit=4)["data"])

    section("11. Access control")
    check("omnispace_reader can call get_page", page("products", role="omnispace_reader")["entity"] == "products")
    for name, sql in [("read public.sales", "select * from public.sales"),
                      ("read public.sale_items", "select * from public.sale_items"),
                      ("read the adapter view directly", "select * from omnispace_api.v_order_lines"),
                      ("read the config table", "select * from omnispace_api.config"),
                      ("write public.sales", "update public.sales set discount = 0")]:
        check(f"omnispace_reader cannot {name}", "permission denied" in psql(sql, role="omnispace_reader", check=False).stderr)
    for role in ("anon", "authenticated"):
        check(f"{role} cannot call get_page",
              "permission denied" in psql("select omnispace_api.get_page('products','%s')" % SINCE, role=role, check=False).stderr)

    section("12. Change tracking (needs the D2 migration)")
    cur = cursor("order_lines")
    cur_ct = cursor("control_totals")
    cur_ret = cursor("returns")
    q("select pg_sleep(0.05)")
    psql("update public.sales set status='Completed' where order_number='PSG-0002'")
    after = rows_of(pull_all("order_lines", since=cur[0], after=cur[1]))
    changed = [r for r in after if r["source_order_id"] == "PSG-0002"]
    check("Status change on an order brings its line back with a newer source_updated_at and Completed",
          len(changed) == 1 and changed[0]["order_status"] == "Completed" and changed[0]["source_updated_at"] > cur[0], str(changed))
    check("Only the changed order comes back (the rest is untouched)", {r["source_order_id"] for r in after} == {"PSG-0002"}, str({r["source_order_id"] for r in after}))
    ct2 = {r["control_date"]: r for r in rows_of(pull_all("control_totals", since=cur_ct[0], after=cur_ct[1]))}
    check("Its control-total date changes too, now with one more Completed line", ct2["2026-12-09"]["order_lines"] == 6, str(ct2))
    cur_ct = cursor("control_totals")
    psql("update public.sales set status='Cancelled' where order_number='PSG-0001'")
    ct3 = {r["control_date"]: r for r in rows_of(pull_all("control_totals", since=cur_ct[0], after=cur_ct[1]))}
    check("An order leaving Completed makes its date's control total change", ct3.get("2026-12-05", {}).get("order_lines") == 0, str(ct3))
    cur_ret = cursor("returns")
    psql("update public.return_items set quantity = 1 where id = (select min(id) from public.return_items)")
    back = rows_of(pull_all("returns", since=cur_ret[0], after=cur_ret[1]))
    check("A return-line edit brings exactly that return line back", len(back) == 1, str(len(back)))
    psql("update public.returns set status='Rejected' where return_number='RET-0001'")
    rej = [r for r in rows_of(pull_all("returns")) if r["source_return_id"] == "RET-0001"]
    check("A return rejected later turns into tombstones (is_deleted = true)", len(rej) == 2 and all(r["is_deleted"] for r in rej))
    psql("update public.sales set status='Completed' where order_number in ('PSG-0001','PSG-0002'); "
         "update public.returns set status='Approved' where return_number='RET-0001'")

    section("13. Late cost (purchase received after the sale)")
    cur = cursor("order_lines")
    q("select pg_sleep(0.05)")
    psql("update public.purchases set status='Received' where purchase_number='PO-3'")
    late = [r for r in rows_of(pull_all("order_lines", since=cur[0], after=cur[1])) if r["source_order_id"] == "PSG-0005"]
    check("PSG-0005 had no cost (null). When PO-3 is received the line comes back with cost 200.00, basis standard",
          len(late) == 1 and late[0]["unit_cost"] == "200.00" and late[0]["cost_basis"] == "standard", str(late))
    check("It is no longer in v_cost_gaps", "PSG-0005" not in psql("select reference from omnispace_api.v_cost_gaps").stdout)

    section("14. 300 random orders against the independent calculation")
    import random
    rng = random.Random(SEED_BULK)
    vids = [int(x) for x in psql("select id from public.product_variants where sku in ('CR-9-BLK','PR-1') order by id").stdout.split()]
    stmts = []
    for n in range(300):
        d = datetime(2026, 11, 2, tzinfo=MANILA) + timedelta(days=rng.randint(0, 36), hours=rng.randint(0, 23), minutes=rng.randint(0, 59))
        if rng.random() < 0.125:
            d = datetime(2000, 1, 3, tzinfo=MANILA)   # before any purchase: no cost available
        k = rng.randint(1, 5)
        items = [(rng.choice(vids), rng.randint(1, 4), rng.choice([0, 50, 99, 1500, 2500]) / 1 + rng.choice([0, .25, .5, .99])) for _ in range(k)]
        gross = sum(q_ * round(p_ * 100) for _, q_, p_ in items)
        disc = rng.choice([0, 0, 0, 1, 7, 33, rng.randint(1, max(1, gross // 3)), rng.randint(1, max(1, gross)), gross + 1]) / 100
        status = rng.choice(list(STATUS))
        stmts.append(f"insert into public.sales(order_number,order_date,status,discount) values('BULK-{n}','{d.isoformat()}','{status}',{disc:.2f});")
        for v, qn, p_ in items:
            stmts.append(f"insert into public.sale_items(sale_id,variant_id,quantity,unit_price,subtotal) "
                         f"values((select id from public.sales where order_number='BULK-{n}'),{v},{qn},{p_:.2f},{qn*p_:.2f});")
    psql("begin;" + "".join(stmts) + "commit;")
    R2 = raw()
    sent2, withheld2, *_ = expected_lines(R2)
    got2 = {r["source_order_line_id"]: r for r in rows_of(pull_all("order_lines", limit=137))}
    diffs2 = [(k, f) for k, e in sent2.items() if k in got2 for f, v in e.items() if got2[k].get(f) != v]
    check(f"Adapter and Python agree on which lines are sent ({len(sent2)}) and withheld ({len(withheld2)})",
          set(got2) == set(sent2), f"{len(set(got2)^set(sent2))} differ")
    check("They agree on every field of every line (discount split, cost, status, timestamps)", not diffs2, str(diffs2[:3]))
    check("Refused-discount lines and no-cost lines both occurred in the random data",
          len(withheld2) > 0 and any(v["unit_cost"] is None for v in sent2.values()) and any(v["unit_cost"] for v in sent2.values()))
    envs = pull_all("order_lines", limit=137)
    check("All pages of the large pull validate and the cursor is continuous", all(env_ok(e) for e in envs) and CT.sequence_errors(envs) == [])
    check("Pulling with page size 1000 returns the same rows as page size 137",
          rows_of(pull_all("order_lines", limit=1000)) == rows_of(envs))

    total, failed = len(RESULTS), RESULTS.count(False)
    print(f"\n{total - failed} of {total} checks passed" + (f", {failed} FAILED" if failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
