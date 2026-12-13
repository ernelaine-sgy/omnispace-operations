#!/usr/bin/env python3
"""End-to-end tests for the OmniSpace warehouse loader. LOCAL PostgreSQL only; every row is fictional.

  python3 -I tests/run_loader_tests.py --loader-dir . \
      --kpop-schema KPOP_HAVEN_PH_FINAL_SCHEMA_CORRECTED.sql --stubs supabase_stubs.sql \
      --kpop-010 010_kpop_change_tracking.sql --kpop-020 020_omnispace_api_adapter.sql \
      --kpop-030 030_omnispace_sync_access.sql --contract-dir <contract folder> --host <socket dir> --port <port>

What runs where:
  * store_kpop: K-POP HAVEN PH's corrected schema with 010, 020 and 030 installed and fictional orders.
    The loader reaches it over HTTP through tests/fake_supabase.py, which calls the real 030 as role
    authenticated with the sync user's id, as the Supabase Data API does.
  * PSG: a second store served by the contract's own reference paging function, used for faults that
    a real adapter should never produce (broken records, bad pages, 501, stale re-sends).
  * os_wh*: local warehouse databases created by these tests.
Expected values come from the adapter itself (omnispace_api.get_page read directly as the owner) and from
Python arithmetic here, never from the loader.
"""
import argparse, io, json, logging, os, re, subprocess, sys, tempfile, time
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path

ap = argparse.ArgumentParser()
for a in ("loader-dir", "kpop-schema", "stubs", "kpop-010", "kpop-020", "kpop-030", "zpu-schema", "zpu-010", "zpu-020",
          "zpu-030", "contract-dir", "host", "port"):
    ap.add_argument("--" + a, required=True)
ap.add_argument("--fast", action="store_true", help="skip the 61-second default-window test (used by mutants)")
ap.add_argument("--quiet", action="store_true")
ap.add_argument("--db-prefix", default="ldt")
A = ap.parse_args()
sys.path.insert(0, str(Path(A.loader_dir).resolve()))
sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(A.contract_dir).resolve()))
import psycopg  # noqa: E402
import test_contract_v1_3 as TC  # noqa: E402
import kpop_fixture as K  # noqa: E402
import zpu_fixture as Z  # noqa: E402
from fake_supabase import FakeProject, PgBackend, RefBackend  # noqa: E402
from omnispace_loader import config as CFG  # noqa: E402
from omnispace_loader.config import Settings  # noqa: E402
from omnispace_loader.gateway import Gateway, GatewayError, UnsafeKey, check_publishable_key  # noqa: E402
from omnispace_loader.loader import OrgLoader, SyncBusy  # noqa: E402
from omnispace_loader.contract import fmt_ts, parse_ts  # noqa: E402

P = A.db_prefix
DSN = lambda db: f"host={A.host} port={A.port} user=postgres dbname={db}"
PASS, FAIL = [], []


def check(name, ok, detail=""):
    (PASS if ok else FAIL).append(name)
    if not A.quiet:
        print(("PASS  " if ok else "FAIL  ") + name + ("" if ok or not detail else f"   [{str(detail)[:300]}]"),
              flush=True)
    return ok


def psql(db, sql, ok_fail=False):
    p = subprocess.run(["psql", "-h", A.host, "-p", A.port, "-U", "postgres", "-d", db, "-X", "-At", "-q",
                        "-v", "ON_ERROR_STOP=1"], input=sql, text=True, capture_output=True,
                       env={"PGOPTIONS": "-c client_min_messages=warning", "PATH": "/usr/bin:/bin"})
    if p.returncode and not ok_fail:
        raise RuntimeError(f"psql failed on {db}: {p.stderr.strip()[:600]}")
    return p.returncode, p.stdout.strip(), p.stderr.strip()


def q(db, sql):
    return psql(db, sql)[1]


def wq(db, sql, args=()):
    with psycopg.connect(DSN(db)) as c, c.cursor() as cur:
        cur.execute(sql, args)
        return cur.fetchall() if cur.description else None


def fresh_db(db):
    psql("postgres", f"drop database if exists {db} with (force);")
    psql("postgres", f"create database {db};")


SQL_WH = Path(A.loader_dir) / "sql" / "001_warehouse.sql"
KEY_KPOP = "sb_publishable_test_kpop_0000"
KEY_PSG = "sb_publishable_test_psg_0000"
SYNC_EMAIL, SYNC_PW = "omnispace-sync@example.test", "test-only-not-a-real-password-24chars"
SYNC_UID = K.U("sync-user")


def settings(db, **kw):
    base = dict(warehouse_dsn=DSN(db), orgs=("KPOP", "ZPU", "PSG"), page_limit=7, overlap_minutes=15,
                allow_insecure_localhost=True, retries=2, backoff=0.01)
    base.update(kw)
    return Settings(**base)


def loader(db, org, project, key, s=None, pw=SYNC_PW, conn=None):
    s = s or settings(db)
    conn = conn or psycopg.connect(DSN(db))
    gw = Gateway(org, project.url, key, SYNC_EMAIL, pw, allow_insecure_localhost=True, retries=2, backoff=0.01)
    return OrgLoader(s, org, conn, gw)


def init_wh(db):
    fresh_db(db)
    with psycopg.connect(DSN(db)) as c:
        c.execute(SQL_WH.read_text())


# ====================================================================== store setup (KPOP)
STORE = f"{P}_store_kpop"


def build_kpop():
    fresh_db(STORE)
    for f in (A.stubs, A.kpop_schema):
        psql(STORE, Path(f).read_text())
    psql(STORE, K.CATALOG_SQL + K.INV_SQL)
    for o in K.ORDERS:
        if not o[10].get("bulk"):
            psql(STORE, K.order_sql(o))
    psql(STORE, Path(A.kpop_010).read_text())
    psql(STORE, "begin;\n" + "".join(K.order_sql(o) for o in K.ORDERS if o[10].get("bulk")) + "commit;")
    for f in (A.kpop_020, A.kpop_030):
        psql(STORE, Path(f).read_text())
    psql(STORE, f"insert into auth.users (id, email) values ('{SYNC_UID}', '{SYNC_EMAIL}');"
                f"insert into omnispace_sync.allowed_user (user_id) values ('{SYNC_UID}');")


def store_now():
    return q(STORE, "select omnispace_api.iso(now())")


def truth(entity, until=None):
    """Latest state per key, read from the adapter directly as its owner (not through the loader)."""
    until = until or store_now()
    out, since, after = {}, "2000-01-01T00:00:00.000Z", None
    while True:
        a = "null" if after is None else "'" + after.replace("'", "''") + "'"
        env = json.loads(q(STORE, f"select omnispace_api.get_page('{entity}', '{since}', {a}, '{until}', 1000)"))
        for r in env["data"]:
            out[TC.KEY[entity](r)] = r
        if env["next"] is None:
            return out
        since, after = env["next"]["updated_at"], env["next"]["key"]


TABLE = {"order_lines": ("order_line", "source_order_line_id"), "products": ("product", "source_product_id"),
         "control_totals": ("control_total", "control_date::text"),
         "inventory_snapshots": ("inventory_snapshot", "snapshot_date::text || '|' || source_product_id"),
         "returns": ("return_line", "source_return_line_id"), "expenses": ("expense", "source_expense_id"),
         "targets": ("target", "source_target_id")}


def wh_records(db, org, entity):
    t, k = TABLE[entity]
    return {r[0]: r[1] for r in wq(db, f"select {k}, record from omnispace_wh.{t} where org_code = %s", (org,))}


def recon(db, org):
    return {str(r[0]): dict(status=r[1], sl=r[2], snet=r[3], wl=r[4], wnet=r[5], diff=r[6], ql=r[7])
            for r in wq(db, "select control_date, status, source_lines, source_net_sales, wh_lines, wh_net_sales, "
                            "net_diff, quarantined_lines from omnispace_wh.reconciliation where org_code = %s", (org,))}


# ====================================================================== PSG reference store
def psg_store(base_ts):
    T = lambda s: fmt_ts(base_ts + timedelta(seconds=s))
    prods = [dict(source_product_id=f"V-{i}", product_name=f"Fictional Ball {i}", sku=f"SKU-{i}",
                  category="Balls", subcategory=None, brand="Fictional", list_price="1500.00",
                  unit_cost="900.00", cost_basis="standard", is_active=True, source_updated_at=T(0))
             for i in range(1, 6)]
    prods.append(dict(prods[0], source_product_id=K.U("v_alb_std"), product_name="Same id as a KPOP variant"))
    lines = []
    dates = ["2026-12-09T02:00:00.000Z", "2026-12-10T03:00:00.000Z", "2026-12-11T04:00:00.000Z"]
    for n in range(24):
        lines.append(TC.line(source_order_id=f"PSG-{n // 3:04d}", source_order_line_id=f"L-{n:04d}",
                             line_no=n % 3 + 1, order_ts=dates[n % 3],
                             order_status=["Completed", "Completed", "Processing", "Cancelled"][n % 4],
                             source_product_id=f"V-{n % 5 + 1}", quantity=n % 4 + 1, unit_price="1500.00",
                             discount_amount=f"{(n * 7) % 100}.00", source_updated_at=T(10 + n // 4)))  # ties of 4
    # a PSG line whose key equals a real KPOP line key: must not collide across orgs
    kp = K.b64key(K.U("o4"), K.U("v_lgt"))
    lines.append(TC.line(source_order_id="PSG-X", source_order_line_id=kp, order_ts=dates[0], source_updated_at=T(20)))
    rets = [TC.ret(source_updated_at=T(30))]
    exps = [dict(source_expense_id="E-1", expense_date="2026-12-09", category="Rent", description=None,
                 amount="5000.00", tax_amount="0.00", currency_code="PHP", source_updated_at=T(30))]
    tgts = [dict(source_target_id="T-1", target_month="2026-12-01", metric="net_sales", target_amount="100000.00",
                 currency_code="PHP", source_updated_at=T(30))]
    inv = [dict(snapshot_date="2026-12-11", source_product_id=f"V-{i}", quantity_on_hand=10 - i, quantity_reserved=0,
                reorder_level=2, unit_cost="900.00", cost_basis="standard", currency_code="PHP",
                source_updated_at=T(30)) for i in range(1, 6)]
    return dict(products=prods, order_lines=lines, returns=rets, expenses=exps, targets=tgts,
                inventory_snapshots=inv, control_totals=[])


def control_from_lines(lines, T):
    by = {}
    for r in lines:
        if r["order_status"] != "Completed" or r.get("is_deleted"):
            continue
        d = datetime.strptime(r["order_ts"], "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc) \
            .astimezone(timezone(timedelta(hours=8))).date().isoformat()
        n, net = by.get(d, (0, Decimal("0")))
        by[d] = (n + 1, net + Decimal(r["unit_price"]) * r["quantity"] - Decimal(r["discount_amount"]))
    return [dict(control_date=d, order_lines=n, net_sales=f"{net:.2f}", source_updated_at=T) for d, (n, net) in by.items()]


PSG_META = dict(organization_code="PSG", contract_version="1.3", timezone="Asia/Manila", currency_code="PHP",
                order_time_precision="datetime", tax_basis="not_tracked",
                supports=dict(returns=True, expenses=True, targets=True, inventory_history=True, channel=True))


# ====================================================================== ZPU store
ZSTORE = f"{P}_store_zpu"
KEY_ZPU = "sb_publishable_test_zpu_0000"


def build_zpu():
    fresh_db(ZSTORE)
    for f in (A.stubs, A.zpu_schema):
        psql(ZSTORE, Path(f).read_text())
    psql(ZSTORE, Z.seed_sql())
    psql(ZSTORE, Z.PLACE_ORDER_SQL)
    for f in (A.zpu_010, A.zpu_020, A.zpu_030):
        psql(ZSTORE, Path(f).read_text())
    psql(ZSTORE, f"insert into omnispace_sync.allowed_user (user_id) values ('{Z.SYNC}');")


def ztruth(entity, until=None):
    until = until or q(ZSTORE, "select omnispace_api.iso(now())")
    out, since, after = {}, "2000-01-01T00:00:00.000Z", None
    while True:
        a = "null" if after is None else "'" + after.replace("'", "''") + "'"
        env = json.loads(q(ZSTORE, f"select omnispace_api.get_page('{entity}', '{since}', {a}, '{until}', 1000)"))
        for r in env["data"]:
            out[TC.KEY[entity](r)] = r
        if env["next"] is None:
            return out
        since, after = env["next"]["updated_at"], env["next"]["key"]


def t_zpu(wh):
    print("\n-- ZPU: end to end through ZPU's real 010, 020 and 030 on its final schema")
    znow = lambda: q(ZSTORE, "select omnispace_api.iso(now())")
    proj = FakeProject(PgBackend(DSN(ZSTORE)), KEY_ZPU, {SYNC_EMAIL: (SYNC_PW, Z.SYNC)})
    kpop_before = {e: wh_records(wh, "KPOP", e) for e in TABLE}
    lg = OrgLoader(settings(wh, page_limit=3), "ZPU", psycopg.connect(DSN(wh)),
                   Gateway("ZPU", proj.url, KEY_ZPU, SYNC_EMAIL, SYNC_PW, allow_insecure_localhost=True,
                           retries=2, backoff=0.01))
    res = lg.run(until_override=znow())
    st = {b.entity: b for b in res.batches}
    check("ZPU first sync: six entities load, targets recorded as not available, nothing quarantined",
          all(st[e].status == "ok" for e in ("products", "order_lines", "returns", "inventory_snapshots", "expenses",
                                               "control_totals"))
          and st["targets"].status == "unsupported" and all(b.quarantined == 0 for b in res.batches),
          {e: (b.status, b.error, b.quarantined) for e, b in st.items()})
    for e in TABLE:
        if e == "targets":
            continue
        T = ztruth(e, lg.run_until)
        got = wh_records(wh, "ZPU", e)
        check(f"ZPU first sync: warehouse {e} equal the adapter's records exactly ({len(T)} keys)",
              got == T and len(T) > 0, (len(got), len(T)))
    rc = recon(wh, "ZPU")
    check("ZPU reconciliation: every date matches the store's control totals (VAT taken out on both sides)",
          rc and all(r["status"] == "ok" for r in rc.values()),
          {d: r for d, r in rc.items() if r["status"] != "ok"})
    check("ZPU: loading ZPU changed nothing of KPOP's", {e: wh_records(wh, "KPOP", e) for e in TABLE} == kpop_before)
    check("ZPU: every order line carries ZPU's data label (unconfirmed)",
          all(r.get("data_label") == "unconfirmed" for r in wh_records(wh, "ZPU", "order_lines").values()))

    # changes: exclude test order 2009, delete one line of 2008, a return rejected, status change on 2007
    psql(ZSTORE, "select pg_sleep(0.02);")
    psql(ZSTORE, "insert into omnispace_api.excluded_order(order_no, reason) values (2009, 'test order');")
    sib = q(ZSTORE, "select id from public.order_items where order_no = 2008 and product_id = 102")
    gone = q(ZSTORE, "select id from public.order_items where order_no = 2008 and product_id = 107")
    before_sib = ztruth("order_lines")[sib]
    psql(ZSTORE, f"delete from public.order_items where id = {gone};")
    psql(ZSTORE, "update public.order_returns set status = 'Rejected' where status = 'Returned';")
    psql(ZSTORE, "update public.orders set status = 'Completed' where no = 2007;")
    res = lg.run(until_override=znow())
    b = {x.entity: x for x in res.batches}
    T = ztruth("order_lines", lg.run_until)
    got = wh_records(wh, "ZPU", "order_lines")
    check("ZPU incremental: warehouse order lines equal the adapter after the changes", got == T,
          sorted(k for k in set(got) | set(T) if got.get(k) != T.get(k))[:4])
    check("ZPU incremental: excluded test order 2009 arrives as tombstones and leaves net sales",
          all(r["is_deleted"] for r in got.values() if r["source_order_id"] == "2009")
          and any(r["source_order_id"] == "2009" for r in got.values()))
    check("ZPU incremental: a deleted line arrives as a tombstone", got.get(gone, {}).get("is_deleted") is True)
    check("ZPU has no sibling gap: a line's record does not depend on its order's other lines, so deleting one "
          "leaves the other line's record unchanged", T[sib] == before_sib)
    check("ZPU incremental: the return that was rejected is now a tombstone in the warehouse",
          wh_records(wh, "ZPU", "returns") == ztruth("returns", lg.run_until)
          and b["returns"].tombstones >= 1, b["returns"].tombstones)
    rc = recon(wh, "ZPU")
    check("ZPU reconciliation after the changes: every date still matches",
          all(r["status"] == "ok" for r in rc.values()), {d: r for d, r in rc.items() if r["status"] != "ok"})
    res2 = lg.run(until_override=znow())
    check("ZPU: an immediate second sync changes nothing",
          all(x.inserted == 0 and x.updated == 0 for x in res2.batches))
    lg.db.close()
    proj.close()


# ====================================================================== tests
def t_config_and_keys():
    print("\n-- configuration and keys")
    saved = dict(os.environ)
    try:
        os.environ.pop("OMNISPACE_WAREHOUSE_DSN", None)
        try:
            CFG.load_settings(); ok = False
        except CFG.ConfigError:
            ok = True
        check("settings refuse to start without OMNISPACE_WAREHOUSE_DSN", ok)
        os.environ.update(OMNISPACE_WAREHOUSE_DSN="dbname=x", OMNISPACE_KPOP_URL="https://example.test",
                          OMNISPACE_KPOP_PUBLISHABLE_KEY="sb_publishable_x", OMNISPACE_KPOP_SYNC_EMAIL="a@b.test",
                          OMNISPACE_KPOP_SYNC_PASSWORD="hunter2-secret-value")
        c = CFG.load_org("KPOP")
        check("credentials are read from environment variables and never shown in repr()",
              c.sync_password == "hunter2-secret-value" and "hunter2" not in repr(c) and "sb_publishable_x" not in repr(c))
        os.environ.pop("OMNISPACE_KPOP_SYNC_PASSWORD")
        try:
            CFG.load_org("KPOP"); ok = False
        except CFG.ConfigError:
            ok = True
        check("a missing sync password stops that org with a clear configuration error", ok)
    finally:
        os.environ.clear(); os.environ.update(saved)
    import base64
    jwt = lambda role: "x." + base64.urlsafe_b64encode(json.dumps({"role": role}).encode()).decode().rstrip("=") + ".y"
    for k, label in (("sb_secret_abc", "a sb_secret_ key"), (jwt("service_role"), "a legacy service_role key")):
        try:
            check_publishable_key(k); ok = False
        except UnsafeKey:
            ok = True
        check(f"the loader refuses {label} before making any call", ok)
    try:
        check_publishable_key("sb_publishable_abc"); check_publishable_key(jwt("anon")); ok = True
    except UnsafeKey:
        ok = False
    check("publishable and legacy anon keys are accepted", ok)
    for url, flag in (("http://store.example.test", True), ("http://127.0.0.1:9", False)):
        try:
            Gateway("KPOP", url, "sb_publishable_x", "e", "p", allow_insecure_localhost=flag); ok = False
        except GatewayError:
            ok = True
        check(f"plain http is refused ({url}, local test flag {flag})", ok)
    src = "\n".join(p.read_text() for p in (Path(A.loader_dir) / "omnispace_loader").glob("*.py"))
    check("no password, key or connection string is written in the loader's source",
          not re.search(r"(password|secret|apikey)\s*=\s*['\"][^'\"]{6,}", src, re.I)
          and "sb_publishable_" not in src and "postgresql://" not in src)


def t_kpop_first_sync(proj, wh, fast):
    print("\n-- KPOP: first sync through the real 030 gateway")
    lg = loader(wh, "KPOP", proj, KEY_KPOP)
    logbuf = io.StringIO()
    h = logging.StreamHandler(logbuf); logging.getLogger().addHandler(h); logging.getLogger().setLevel(logging.INFO)
    until = None if not fast else store_now()
    res = lg.run(until_override=until)
    logging.getLogger().removeHandler(h)
    T = {e: truth(e, lg.run_until) for e in TABLE}
    st = {b.entity: b for b in res.batches}
    check("first sync: every entity batch finished (four core ok, three declared unsupported)",
          all(st[e].status == "ok" for e in ("products", "order_lines", "inventory_snapshots", "control_totals"))
          and all(st[e].status == "unsupported" for e in ("returns", "expenses", "targets")),
          {e: (b.status, b.error) for e, b in st.items()})
    if not fast:
        check("first sync used the gateway's own default window (now minus 60 s) and reused it for every entity",
              lg.run_until is not None and {r[0] for r in wq(wh, "select updated_until from omnispace_wh.sync_batch "
                                                                "where run_id = %s", (res.run_id,))} == {lg.run_until})
    for e in ("products", "order_lines", "inventory_snapshots", "control_totals"):
        got = wh_records(wh, "KPOP", e)
        check(f"first sync: warehouse {e} equal the adapter's records exactly ({len(T[e])} keys)",
              got == T[e] and len(got) > 0, (len(got), len(T[e]), sorted(set(T[e]) ^ set(got))[:3]))
    n = len(T["order_lines"])
    check("first sync: order lines needed many pages of 7 (cursor exercised)", st["order_lines"].pages >= n // 7,
          st["order_lines"].pages)
    pages = [r[0] for r in wq(wh, "select envelope from omnispace_wh.raw_page where org_code = 'KPOP' and "
                                  "entity = 'order_lines' and batch_id = %s order by page_id", (st["order_lines"].batch_id,))]
    ties = sum(1 for a, b in zip(pages, pages[1:]) if a["next"] and b["data"]
               and b["data"][0]["source_updated_at"] == a["next"]["updated_at"])
    check("same-millisecond rows span page boundaries and none is skipped or repeated", ties >= 1
          and TC.sequence_errors(pages) == [] and sum(p["count"] for p in pages) == n, (ties, TC.sequence_errors(pages)))
    check("every raw page passed the contract's own page_errors()", all(TC.page_errors(p) == [] for p in pages))
    check("first sync: nothing quarantined, nothing stale",
          all(b.quarantined == 0 and b.stale == 0 for b in res.batches))
    rc = recon(wh, "KPOP")
    bad = {d: r for d, r in rc.items() if r["status"] != "ok"}
    o10_day = "2026-12-12"
    check("reconciliation: every date matches except 12 Dec, where the adapter withheld o10 (discount above gross)",
          set(bad) == {o10_day} and bad[o10_day]["sl"] == bad[o10_day]["wl"] + 1, bad)
    check("reconciliation: the 12 Dec difference is reported in the run, not hidden (status attention)",
          res.status == "attention" and any(str(m["control_date"]) == o10_day for m in res.mismatches), res.status)
    check("unsupported entities are recorded as not available, never as zero rows of data",
          {r[0] for r in wq(wh, "select entity from omnispace_wh.entity_support where org_code = 'KPOP' and not supported")}
          == {"returns", "expenses", "targets"})
    check("watermark moved to the run's window end for every entity; no batch left open",
          wq(wh, "select count(*) from omnispace_wh.sync_state where org_code = 'KPOP' and (watermark is distinct from %s "
                 "or open_batch_id is not null)", (lg.run_until,))[0][0] == 0)
    logs = logbuf.getvalue()
    check("logs carry no password, key or session token", SYNC_PW not in logs and KEY_KPOP not in logs
          and not any(t in logs for t in proj.tokens), "leak")
    res2 = lg.run(until_override=store_now() if fast else None)
    b2 = {b.entity: b for b in res2.batches}
    check("an immediate second sync changes nothing (overlap re-reads are 'unchanged')",
          all(b.inserted == 0 and b.updated == 0 for b in res2.batches) and b2["products"].unchanged > 0,
          {e: (b.inserted, b.updated, b.unchanged) for e, b in b2.items()})
    lg.db.close()
    return T


def t_kpop_incremental(proj, wh):
    print("\n-- KPOP: incremental sync after edits, deletions and late commits")
    lg = loader(wh, "KPOP", proj, KEY_KPOP)
    U = K.U
    psql(STORE, "select pg_sleep(0.02);")
    psql(STORE, f"update public.order_items set quantity = quantity + 1 where order_id = '{U('o1')}' and variant_id = '{U('v_card')}';")
    psql(STORE, f"update public.order_items set quantity = quantity + 1 where order_id = '{U('o5')}' and variant_id = '{U('v_card')}';")
    psql(STORE, f"update public.orders set fulfillment = 'completed' where id = '{U('o3')}';")
    psql(STORE, f"update public.orders set fulfillment = 'cancelled' where id = '{U('o4')}';")
    psql(STORE, f"update public.orders set report_origin = 'approved_import' where id = '{U('o6')}';")
    psql(STORE, f"delete from public.inventory_reservations where order_id = '{U('o2')}'; delete from public.order_items where order_id = '{U('o2')}' and variant_id = '{U('v_card')}';")
    psql(STORE, f"delete from public.product_variants where id = '{U('v_unsold')}';")
    res = lg.run(until_override=store_now())
    b = {x.entity: x for x in res.batches}
    T = truth("order_lines", lg.run_until)
    got = wh_records(wh, "KPOP", "order_lines")
    sib = K.b64key(U("o2"), U("v_free"))
    check("incremental: warehouse order lines equal the adapter again after the edits", got == T,
          sorted(k for k in set(got) | set(T) if got.get(k) != T.get(k))[:4])
    check("incremental (020 v2.1): deleting a line re-sends the order's other line, renumbered with the whole shipping, "
          "so a normal sync picks it up", got.get(sib, {}).get("line_no") == 1
          and got.get(sib, {}).get("shipping_fee") == "180.00"
          and got.get(sib, {}).get("source_updated_at") == got.get(K.b64key(U("o2"), U("v_card")), {}).get("source_updated_at"),
          (got.get(sib, {}).get("line_no"), got.get(sib, {}).get("shipping_fee")))
    lg.run(["order_lines"], kind="replay_window", since_override="2026-12-01T00:00:00.000Z", until_override=lg.run_until)
    check("a replay-window over the same dates finds nothing left to repair",
          wh_records(wh, "KPOP", "order_lines") == truth("order_lines", lg.run_until))
    k2 = K.b64key(U("o2"), U("v_card"))
    row = wq(wh, "select is_deleted from omnispace_wh.order_line where org_code = 'KPOP' and source_order_line_id = %s", (k2,))
    check("incremental: a deleted line arrives as a tombstone and is kept, marked deleted", row == [(True,)], row)
    check("incremental: tombstoned lines are left out of v_sales_line",
          wq(wh, "select count(*) from omnispace_wh.v_sales_line where source_order_line_id = %s", (k2,))[0][0] == 0)
    pr = wq(wh, "select is_deleted from omnispace_wh.product where org_code = 'KPOP' and source_product_id = %s", (U("v_unsold"),))
    check("incremental: a deleted variant arrives as a product tombstone", pr == [(True,)], pr)
    k4 = K.b64key(U("o4"), U("v_lgt"))
    st = wq(wh, "select order_status from omnispace_wh.order_line where org_code = 'KPOP' and source_order_line_id = %s", (k4,))
    check("incremental: an order that leaves Completed (o4 cancelled) is updated and drops out of net sales",
          st == [("Cancelled",)], st)
    check("incremental: only changed rows were written (others unchanged or not re-sent)",
          b["order_lines"].tombstones == 1 and b["order_lines"].inserted >= 1 and b["order_lines"].updated >= 3,
          (b["order_lines"].inserted, b["order_lines"].updated, b["order_lines"].tombstones))
    rc = recon(wh, "KPOP")
    check("incremental: reconciliation follows the changes (11 Dec drops o4, 10 Dec gains o3) and still matches",
          rc["2026-12-11"]["status"] == "ok" and rc["2026-12-10"]["status"] == "ok", (rc["2026-12-10"], rc["2026-12-11"]))

    # late commit: a row whose stamp is older than the last watermark (transaction committed late)
    wm = lg.run_until
    def backdate(order, variant, minutes):
        ts = fmt_ts(parse_ts(wm) - timedelta(minutes=minutes))
        psql(STORE, f"""alter table public.order_items disable trigger omnispace_touch_updated_at;
            update public.order_items set quantity = quantity + 1, omnispace_updated_at = '{ts}'
             where order_id = '{U(order)}' and variant_id = '{U(variant)}';
            alter table public.order_items enable trigger omnispace_touch_updated_at;""")
        return K.b64key(U(order), U(variant))
    k11 = backdate("o11", "v_alb_std", 5)
    lg.run(until_override=store_now())
    T = truth("order_lines")
    qty = lambda k: wq(wh, "select quantity from omnispace_wh.order_line where org_code='KPOP' and source_order_line_id=%s", (k,))[0][0]
    check("late commit 5 minutes behind the watermark is caught by the 15-minute overlap", qty(k11) == T[k11]["quantity"] == 2,
          (qty(k11), T[k11]["quantity"]))
    wm = lg.run_until
    k12 = backdate("o12", "v_alb_std", 40)
    lg.run(until_override=store_now())
    T = truth("order_lines")
    missed = qty(k12) != T[k12]["quantity"]
    check("late commit 40 minutes behind the watermark is outside the overlap and is missed by a normal sync",
          missed, (qty(k12), T[k12]["quantity"]))
    r = lg.run(["order_lines"], kind="replay_window", since_override=fmt_ts(parse_ts(wm) - timedelta(hours=2)),
               until_override=store_now())
    check("replay-window over the last two hours repairs it without moving the watermark",
          qty(k12) == truth("order_lines")[k12]["quantity"]
          and wq(wh, "select watermark from omnispace_wh.sync_state where org_code='KPOP' and entity='order_lines'")[0][0]
          == wq(wh, "select max(run_until) from omnispace_wh.sync_run where org_code='KPOP' and kind='sync'")[0][0],
          r.status)
    lg.db.close()


def t_kpop_auth_and_resume(proj, wh_resume):
    print("\n-- KPOP: sign-in, token expiry, retries, access removal, crash and resume")
    init_wh(wh_resume)
    lg = loader(wh_resume, "KPOP", proj, KEY_KPOP, pw="wrong-password")
    res = lg.run(until_override=store_now())
    check("a wrong sync password fails the run with SIGN_IN_FAILED and loads nothing",
          res.status == "failed" and "SIGN_IN_FAILED" in (res.error or "") and not res.batches, res.error)
    lg2 = OrgLoader(settings(wh_resume), "KPOP", psycopg.connect(DSN(wh_resume)),
                    Gateway("KPOP", proj.url, "sb_publishable_wrong", SYNC_EMAIL, SYNC_PW, allow_insecure_localhost=True))
    res = lg2.run(until_override=store_now())
    check("a wrong publishable key is refused by the project and fails the run", res.status == "failed", res.error)
    # access removed: the 030 gateway refuses the user
    psql(STORE, f"delete from omnispace_sync.allowed_user where user_id = '{SYNC_UID}';")
    lg = loader(wh_resume, "KPOP", proj, KEY_KPOP)
    res = lg.run(until_override=store_now())
    check("a sync user removed from the allow-list gets 'OmniSpace sync access denied' and the run fails",
          res.status == "failed" and "ACCESS_DENIED" in (res.error or "") and "sync access denied" in (res.error or ""),
          res.error)
    psql(STORE, f"insert into omnispace_sync.allowed_user (user_id) values ('{SYNC_UID}');")
    # crash after page 3 of order lines, with a token expiry after page 2 and two 503s on the way
    lg = loader(wh_resume, "KPOP", proj, KEY_KPOP)
    before = proj.sign_ins

    def hook(entity, page):
        if entity == "order_lines" and page == 2:
            proj.expire_tokens(); proj.fail_next[:] = [503, 503]
        if entity == "order_lines" and page == 3:
            raise RuntimeError("simulated crash")
    lg.page_hook = hook
    until = store_now()
    try:
        lg.run(until_override=until); crashed = False
    except RuntimeError:
        crashed = True
    check("token expiry mid-batch: the loader signed in again by itself", proj.sign_ins - before == 2,
          proj.sign_ins - before)
    check("two HTTP 503 answers were retried and the batch carried on", crashed)
    open_b = wq(wh_resume, "select open_batch_id, open_after_key from omnispace_wh.sync_state where org_code='KPOP' "
                           "and entity='order_lines'")[0]
    check("after a crash the batch stays open with the cursor of the last committed page", open_b[0] is not None
          and open_b[1] is not None, open_b)
    lg.db.close()
    lg = loader(wh_resume, "KPOP", proj, KEY_KPOP)
    res = lg.run(until_override=store_now())
    b = {x.entity: x for x in res.batches}
    check("the next run resumes the same batch from its cursor", b["order_lines"].batch_id == open_b[0])
    check("after resume, warehouse order lines equal the adapter exactly",
          wh_records(wh_resume, "KPOP", "order_lines") == truth("order_lines", lg.run_until))
    check("the crashed run is marked failed 'interrupted', not left running",
          wq(wh_resume, "select count(*) from omnispace_wh.sync_run where org_code='KPOP' and status='running'")[0][0] == 0
          and wq(wh_resume, "select count(*) from omnispace_wh.sync_run where error = 'interrupted'")[0][0] == 1)
    # one loader per org
    with psycopg.connect(DSN(wh_resume)) as other:
        other.execute("select pg_advisory_lock(hashtext('omnispace_loader:KPOP'))")
        try:
            lg.run(until_override=store_now()); ok = False
        except SyncBusy:
            ok = True
        check("a second loader for the same org at the same time is refused", ok)
    # raw replay rebuilds the facts
    psql(wh_resume, "delete from omnispace_wh.order_line where org_code = 'KPOP';")
    r = lg.replay_raw("order_lines")
    check("replay-raw rebuilds deleted warehouse rows from stored pages, newest version winning",
          wh_records(wh_resume, "KPOP", "order_lines") == truth("order_lines", lg.run_until), r.status)
    r2 = lg.replay_raw("order_lines")
    check("replay-raw a second time changes nothing", all(x.inserted == 0 and x.updated == 0 for x in r2.batches))
    lg.db.close()


def t_psg(wh):
    print("\n-- PSG (reference server): isolation, same-millisecond updates, stale re-sends, tombstones,")
    print("   control-total mismatch, broken records, bad pages, 501, wrong org")
    base = datetime.now(timezone.utc).replace(microsecond=0) - timedelta(minutes=10)
    rows = psg_store(base)
    rows["control_totals"] = control_from_lines(rows["order_lines"], fmt_ts(base + timedelta(seconds=40)))
    ref = RefBackend(TC, json.loads(json.dumps(PSG_META)), rows)
    proj = FakeProject(ref, KEY_PSG, {SYNC_EMAIL: (SYNC_PW, "psg-sync")})
    now = lambda: fmt_ts(datetime.now(timezone.utc))
    lg = loader(wh, "PSG", proj, KEY_PSG, s=settings(wh, page_limit=3))
    kpop_before = {e: wh_records(wh, "KPOP", e) for e in TABLE}
    res = lg.run(until_override=now())
    check("PSG first sync: all seven entities ok, nothing quarantined, reconciliation clean",
          res.status == "ok" and all(b.status == "ok" for b in res.batches), (res.status, res.error,
                                                                               [(b.entity, b.status, b.error) for b in res.batches]))
    for e in TABLE:
        want = {TC.KEY[e](r): r for r in rows[e]}
        check(f"PSG {e}: warehouse equals what the store sent", wh_records(wh, "PSG", e) == want)
    kp = K.b64key(K.U("o4"), K.U("v_lgt"))
    check("isolation: the same line key and product id exist once per org, each with its own data",
          wq(wh, "select count(distinct org_code) from omnispace_wh.order_line where source_order_line_id = %s", (kp,))[0][0] == 2
          and wq(wh, "select count(*) from omnispace_wh.product where source_product_id = %s", (K.U("v_alb_std"),))[0][0] == 2)
    check("isolation: loading PSG changed nothing of KPOP's", {e: wh_records(wh, "KPOP", e) for e in TABLE} == kpop_before)

    def line_of(k):
        return next(r for r in rows["order_lines"] if r["source_order_line_id"] == k)
    # same-millisecond rewrite (same source_updated_at, new content) -> replaces (not older)
    l5 = line_of("L-0005"); l5["discount_amount"] = "1.00"
    # stale: an older version of L-0003 than the one stored
    l3 = line_of("L-0003"); stored3 = dict(l3)
    l3.update(quantity=99, source_updated_at=fmt_ts(parse_ts(l3["source_updated_at"]) - timedelta(seconds=1)))
    # tombstone
    l7 = line_of("L-0007"); l7.update(is_deleted=True, source_updated_at=fmt_ts(base + timedelta(seconds=50)))
    l8 = line_of("L-0008"); l8.update(is_deleted=True, source_updated_at=fmt_ts(base + timedelta(seconds=50)))  # Completed, 11 Dec
    rows["control_totals"] = control_from_lines([x for x in rows["order_lines"] if x is not l3] + [stored3],
                                                fmt_ts(base + timedelta(seconds=60)))
    # control-total differences: 9 Dec off by 5.00 (mismatch), 10 Dec off by 0.50 (inside PHP 1.00)
    for ct in rows["control_totals"]:
        if ct["control_date"] == "2026-12-09":
            ct["net_sales"] = f"{Decimal(ct['net_sales']) + 5:.2f}"
        if ct["control_date"] == "2026-12-10":
            ct["net_sales"] = f"{Decimal(ct['net_sales']) - Decimal('0.50'):.2f}"
    res = lg.run(until_override=now())
    b = {x.entity: x for x in res.batches}
    got = wh_records(wh, "PSG", "order_lines")
    check("same-millisecond update: a re-sent record with the same source_updated_at replaces the stored one",
          got.get("L-0005", {}).get("discount_amount") == "1.00")
    check("stale re-send: an older version is ignored and counted as stale", got.get("L-0003", {}) == stored3
          and b["order_lines"].stale == 1, (got.get("L-0003", {}).get("quantity"), b["order_lines"].stale))
    check("tombstone: the deleted line is kept with is_deleted true and leaves net sales",
          got.get("L-0007", {}).get("is_deleted") is True and wq(wh, "select count(*) from omnispace_wh.v_sales_line where "
                                                         "org_code='PSG' and source_order_line_id='L-0007'")[0][0] == 0)
    rc = recon(wh, "PSG")
    check("a tombstone on a completed line (11 Dec) leaves that day's net sales, and the day still matches",
          got.get("L-0008", {}).get("is_deleted") is True and rc["2026-12-11"]["status"] == "ok", rc["2026-12-11"])
    check("control-total mismatch: 9 Dec is reported as a mismatch of -5.00 (warehouse minus store)",
          rc["2026-12-09"]["status"] == "mismatch" and rc["2026-12-09"]["diff"] == Decimal("-5.00"), rc["2026-12-09"])
    check("control-total within tolerance: 10 Dec differs by 0.50 and passes, with the difference kept",
          rc["2026-12-10"]["status"] == "ok" and rc["2026-12-10"]["diff"] == Decimal("0.50"), rc["2026-12-10"])
    check("the run is marked attention because of the mismatch", res.status == "attention", res.status)

    # broken records next to valid ones in one page
    T = lambda s: fmt_ts(base + timedelta(seconds=s))
    bad = {
        "B-disc": (TC.line(source_order_line_id="B-disc", discount_amount="99999.00", source_updated_at=T(70)), "DISCOUNT_EXCEEDS_GROSS"),
        "B-org": (TC.line(source_order_line_id="B-org", organization_code="KPOP", source_updated_at=T(70)), "ORG_MISMATCH"),
        "B-num": (TC.line(source_order_line_id="B-num", unit_price=1500, source_updated_at=T(70)), "SCHEMA:unit_price:type"),
        "B-mail": (TC.line(source_order_line_id="B-mail", customer_ref="buyer@example.test", source_updated_at=T(70)), "SCHEMA:customer_ref:not"),
        "B-h24": (TC.line(source_order_line_id="B-h24", order_ts="2026-12-09T24:00:00.000Z", source_updated_at=T(70)), "SCHEMA:order_ts:format"),
        "B-nop": (TC.drop(TC.line(source_order_line_id="B-nop", source_updated_at=T(70)), "source_product_id"), "SCHEMA:-:required"),
        "B-card": (TC.line(source_order_line_id="B-card", payment_method="Visa ending 4242", source_updated_at=T(70)), "PERSONAL_DATA_SUSPECTED:payment_method"),
        "B-old": (TC.line(source_order_line_id="B-old", order_ts="2019-06-01T02:00:00.000Z", source_updated_at=T(70)), "DATE_OUTSIDE_CALENDAR:order_ts"),
        "B-cost": (TC.line(source_order_line_id="B-cost", cost_basis="not_tracked", unit_cost="0.00", source_updated_at=T(70)), "SCHEMA:unit_cost:type"),
    }
    good_new = TC.line(source_order_line_id="G-0001", source_updated_at=T(70))
    rows["order_lines"] += [r for r, _ in bad.values()] + [good_new]
    rows["products"].append(dict(rows["products"][1], source_product_id="V-phone", product_name="Call 0917 123 4567",
                                 source_updated_at=T(70)))
    res = lg.run(until_override=now())
    b = {x.entity: x for x in res.batches}
    qrows = {r[0]: r[1] for r in wq(wh, "select record_key, reasons from omnispace_wh.quarantine where org_code='PSG'")}
    check("broken records: each one is quarantined with its reason",
          all(k in qrows and any(x.startswith(why) for x in qrows[k]) for k, (_, why) in bad.items()),
          {k: qrows.get(k) for k in bad})
    check("broken records: none of them reached the warehouse tables",
          not set(bad) & set(wh_records(wh, "PSG", "order_lines")))
    check("broken records: the valid record on the same page still loaded", "G-0001" in wh_records(wh, "PSG", "order_lines"))
    check("broken product with a phone number in its name is quarantined", "V-phone" in qrows
          and "PERSONAL_DATA_SUSPECTED:product_name" in qrows["V-phone"], qrows.get("V-phone"))
    check("the watermark still advanced past the quarantined records (they are reported, not retried forever)",
          b["order_lines"].status == "ok")
    rc = recon(wh, "PSG")
    check("reconciliation shows how many quarantined lines fall on each date (9 Dec)",
          rc["2026-12-09"]["ql"] >= 6, rc["2026-12-09"])
    res = lg.run(until_override=now())
    check("re-sent broken records do not pile up: quarantine keeps one row per record and counts sightings",
          wq(wh, "select count(*), min(times_seen) from omnispace_wh.quarantine where org_code='PSG' and record_key='B-disc'")[0] == (1, 2))

    # page-level faults: the page is not loaded and the batch stays open
    faults = {
        "COUNT_MISMATCH": lambda e, env: dict(env, count=env["count"] + 1),
        "NOT_ASCENDING": lambda e, env: dict(env, data=list(reversed(env["data"]))),
        "NEXT_NOT_LAST_ROW": lambda e, env: dict(env, next={"updated_at": env["updated_until"], "key": "zzz"}) if env["data"] else env,
        "DUPLICATE_KEY_IN_PAGE": lambda e, env: dict(env, data=env["data"] + env["data"][:1], count=env["count"] + 1) if env["data"] else env,
        "ENTITY_MISMATCH": lambda e, env: dict(env, entity="products" if e != "products" else "order_lines"),
        "CONTRACT_VERSION_MISMATCH": lambda e, env: dict(env, contract_version="1.2"),
    }
    for code, fn in faults.items():
        rows["order_lines"].append(TC.line(source_order_line_id=f"F-{code[:8]}", source_updated_at=now()))
        ref.mutate = lambda e, env, fn=fn: fn(e, env) if e == "order_lines" else env
        wm0 = wq(wh, "select watermark from omnispace_wh.sync_state where org_code='PSG' and entity='order_lines'")[0][0]
        res = lg.run(until_override=now())
        bb = {x.entity: x for x in res.batches}
        check(f"bad page ({code}): the batch fails with that reason, the watermark stays, other entities still load",
              bb["order_lines"].status == "failed" and code in (bb["order_lines"].error or "")
              and wq(wh, "select watermark from omnispace_wh.sync_state where org_code='PSG' and entity='order_lines'")[0][0] == wm0
              and wq(wh, "select open_batch_id from omnispace_wh.sync_state where org_code='PSG' and entity='order_lines'")[0][0]
              == bb["order_lines"].batch_id
              and bb["products"].status == "ok" and res.status == "failed", (bb["order_lines"].error, res.status))
        ref.mutate = None
        res = lg.run(until_override=now())
        check(f"after the store fixes it ({code}), the next run resumes and loads the held-back rows",
              res.status in ("ok", "attention") and f"F-{code[:8]}" in wh_records(wh, "PSG", "order_lines"),
              (res.status, res.error))
    # 501 and unsupported-with-data
    ref.not_implemented.add("targets")
    res = lg.run(until_override=now())
    bb = {x.entity: x for x in res.batches}
    check("HTTP 501 ENTITY_NOT_IMPLEMENTED: recorded as not implemented, the run continues",
          bb["targets"].status == "not_implemented" and res.status != "failed"
          and wq(wh, "select implemented from omnispace_wh.entity_support where org_code='PSG' and entity='targets'")[0][0] is False)
    ref.not_implemented.clear()
    ref.meta_doc["supports"]["targets"] = False
    res = lg.run(until_override=now(), since_override=None)
    bb = {x.entity: x for x in res.batches}
    check("an entity declared unsupported that still returns data is refused (UNSUPPORTED_ENTITY_HAS_DATA)",
          bb["targets"].status == "failed" and "UNSUPPORTED_ENTITY_HAS_DATA" in (bb["targets"].error or ""),
          bb["targets"].error)
    ref.meta_doc["supports"]["targets"] = True
    lg.run(until_override=now())
    # wrong meta
    ref.meta_doc["contract_version"] = "1.2"
    res = lg.run(until_override=now())
    check("meta with another contract version stops the run before any page", res.status == "failed"
          and "CONTRACT_VERSION_MISMATCH" in res.error and not res.batches, res.error)
    ref.meta_doc["contract_version"] = "1.3"
    lg.db.close()
    proj.close()


def t_wrong_org(proj_kpop, wh):
    print("\n-- isolation: a connection registered as ZPU that reaches KPOP's project")
    before = wq(wh, "select count(*), max(loaded_at) from omnispace_wh.order_line")[0]
    lg = loader(wh, "ZPU", proj_kpop, KEY_KPOP)
    res = lg.run(until_override=store_now())
    check("meta says KPOP, the connection is ZPU: ORG_CODE_MISMATCH stops the run and nothing loads",
          res.status == "failed" and "ORG_CODE_MISMATCH" in res.error and not res.batches
          and wq(wh, "select count(*), max(loaded_at) from omnispace_wh.order_line")[0] == before, res.error)
    lg.db.close()


def t_cli(proj, wh):
    print("\n-- command line with environment variables")
    env = {"PATH": "/usr/bin:/bin", "OMNISPACE_WAREHOUSE_DSN": DSN(wh), "OMNISPACE_ORGS": "KPOP",
           "OMNISPACE_KPOP_URL": proj.url, "OMNISPACE_KPOP_PUBLISHABLE_KEY": KEY_KPOP,
           "OMNISPACE_KPOP_SYNC_EMAIL": SYNC_EMAIL, "OMNISPACE_KPOP_SYNC_PASSWORD": SYNC_PW,
           "OMNISPACE_ALLOW_INSECURE_LOCALHOST": "1", "OMNISPACE_PAGE_LIMIT": "50", "PYTHONPATH": str(Path(A.loader_dir).resolve())}
    run = lambda *args: subprocess.run([sys.executable, "-m", "omnispace_loader", *args], env=env,
                                       capture_output=True, text=True, cwd=tempfile.gettempdir())
    fresh_db(wh)
    last = q(STORE, "select extract(epoch from now() - max(t)) from (select max(omnispace_updated_at) t from public.orders "
                    "union all select max(omnispace_updated_at) from public.order_items union all "
                    "select max(deleted_at) from omnispace_api.deleted_row) x")
    wait = 62 - float(last)
    if wait > 0:
        print(f"(waiting {wait:.0f} s so the command line's default window, now minus 60 s, covers the last edit)", flush=True)
        time.sleep(wait)
    r1 = run("init-warehouse"); r2 = run("init-warehouse")
    check("init-warehouse runs twice without error", r1.returncode == 0 and r2.returncode == 0, r1.stderr + r2.stderr)
    r = run("check", "--org", "KPOP")
    out = json.loads(r.stdout) if r.returncode == 0 else {}
    check("check: read-only smoke test passes (meta and a page of every entity valid)", r.returncode == 0
          and out.get("meta", {}).get("organization_code") == "KPOP", (r.returncode, r.stderr[-300:]))
    n = wq(wh, "select count(*) from omnispace_wh.order_line where org_code='KPOP'")[0][0]
    r = run("sync")
    check("sync from the command line exits 2 (loaded, with the known 12 Dec difference to look at)",
          r.returncode == 2 and "2026-12-12 mismatch" in r.stdout, (r.returncode, r.stdout[-400:], r.stderr[-300:]))
    r = run("report")
    check("report lists the open reconciliation difference", r.returncode == 2 and "2026-12-12 mismatch" in r.stdout,
          r.stdout[-300:])
    check("no secret appears in any command output", all(SYNC_PW not in x for x in (r1.stdout, r.stdout, r.stderr)))


def main():
    t0 = time.time()
    t_config_and_keys()
    print("\nbuilding the KPOP store (corrected schema + 010 + 020 + 030, fictional data) ...", flush=True)
    build_kpop()
    built = time.time()
    proj = FakeProject(PgBackend(DSN(STORE)), KEY_KPOP, {SYNC_EMAIL: (SYNC_PW, SYNC_UID)})
    wh = f"{P}_wh"
    init_wh(wh)
    with psycopg.connect(DSN(wh)) as c:
        c.execute(SQL_WH.read_text())   # second run: idempotent
    check("warehouse DDL runs twice without error", True)
    if not A.fast:
        wait = 62 - (time.time() - built)
        if wait > 0:
            print(f"(waiting {wait:.0f} s so the gateway's default window, now minus 60 s, covers the fixture)", flush=True)
            time.sleep(wait)
    t_kpop_first_sync(proj, wh, A.fast)
    t_kpop_incremental(proj, wh)
    t_psg(wh)
    print("\nbuilding the ZPU store (final schema + 010 + 020 + 030, fictional data) ...", flush=True)
    build_zpu()
    t_zpu(wh)
    t_wrong_org(proj, wh)
    t_kpop_auth_and_resume(proj, f"{P}_wh_resume")
    if not A.fast:
        t_cli(proj, f"{P}_wh_cli")
    proj.close()
    for db in (f"{P}_wh_resume", f"{P}_wh_cli"):
        psql("postgres", f"drop database if exists {db} with (force);")
    print(f"\n{len(PASS)} passed, {len(FAIL)} failed  ({time.time() - t0:.0f} s)")
    if FAIL:
        print("FAILED:\n  " + "\n  ".join(FAIL))
    return 1 if FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
