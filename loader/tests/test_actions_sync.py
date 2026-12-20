#!/usr/bin/env python3
"""Tests for loader/actions_sync.py, the GitHub Actions entry point. LOCAL PostgreSQL only; every row is made up.

  OMNISPACE_TEST_PG="host=localhost port=5432 user=postgres password=postgres" \
      python3 -I loader/tests/test_actions_sync.py

What it runs: a made-up store ("PSG") served on 127.0.0.1 by tests/fake_supabase.py with the contract's own
reference paging function, and a throwaway warehouse database created here (dropped again at the end). The
wrapper is run as a subprocess, exactly as the workflow runs it, with environment variables in place of
repository secrets. It never touches a real project.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from pathlib import Path

HERE = Path(__file__).resolve().parent
LOADER = HERE.parent
REPO = LOADER.parent
CONTRACT = REPO / "baseline" / "approved_baseline" / "contract_v1.3"
for p in (LOADER, HERE, CONTRACT):
    sys.path.insert(0, str(p))

import psycopg  # noqa: E402
import test_contract_v1_3 as TC  # noqa: E402
import actions_sync as W  # noqa: E402
from fake_supabase import FakeProject, RefBackend  # noqa: E402

PG = os.environ.get("OMNISPACE_TEST_PG", "host=localhost port=5432 user=postgres password=postgres")
DB = "omnispace_actions_test_wh"
KEY = "sb_publishable_test_actions_0000"
EMAIL, PW = "actions-sync@example.test", "test-only-password-not-real-31"
WH_PASSWORD = "wh-test-password-not-real-77"
PASS, FAIL = [], []


def check(name, ok, detail=""):
    (PASS if ok else FAIL).append(name)
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok or not detail else f"\n      [{str(detail)[:600]}]"),
          flush=True)


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"


def wrapper(command, env_over, drop=()):
    env = {k: v for k, v in os.environ.items() if not k.startswith("OMNISPACE_") and k != "GITHUB_STEP_SUMMARY"}
    env.update(env_over)
    for d in drop:
        env.pop(d, None)
    p = subprocess.run([sys.executable, "-I", str(LOADER / "actions_sync.py"), command], env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=300)
    return p.returncode, p.stdout


def admin(sql):
    with psycopg.connect(PG + " dbname=postgres", autocommit=True) as c:
        c.execute(sql)


def wq(sql, args=()):
    with psycopg.connect(PG + f" dbname={DB}") as c, c.cursor() as cur:
        cur.execute(sql, args)
        return cur.fetchall()


def manila_date(ts):
    return (datetime.strptime(ts, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc)
            + timedelta(hours=8)).date().isoformat()


def control(lines, ts):
    by = {}
    for r in lines:
        if r["order_status"] != "Completed":
            continue
        d = manila_date(r["order_ts"])
        n, net = by.get(d, (0, Decimal("0")))
        by[d] = (n + 1, net + Decimal(r["unit_price"]) * r["quantity"] - Decimal(r["discount_amount"]))
    return [dict(control_date=d, order_lines=n, net_sales=f"{net:.2f}", source_updated_at=ts) for d, (n, net) in by.items()]


def leaks(out, *values):
    return [v for v in values if v and v in out]


# ---------------------------------------------------------------------------------------------- no database
print("-- settings and log filtering (no database)")
full = {"OMNISPACE_WAREHOUSE_DSN": "postgresql://u.ref:" + WH_PASSWORD + "@db-host.example.test:5432/postgres",
        "OMNISPACE_ORGS": "ZPU", "OMNISPACE_ZPU_URL": "https://zpu-ref-not-real.supabase.co",
        "OMNISPACE_ZPU_PUBLISHABLE_KEY": "sb_publishable_not_real_123456", "OMNISPACE_ZPU_SYNC_EMAIL": EMAIL,
        "OMNISPACE_ZPU_SYNC_PASSWORD": PW}
rc, out = wrapper("sync", {k: v for k, v in full.items() if k not in ("OMNISPACE_ZPU_SYNC_PASSWORD",
                                                                     "OMNISPACE_WAREHOUSE_DSN")})
check("missing secrets: exit 1 and each missing name listed",
      rc == 1 and "OMNISPACE_WAREHOUSE_DSN" in out and "OMNISPACE_ZPU_SYNC_PASSWORD" in out, out)
check("missing secrets: only the missing names, no stack trace, no value printed",
      "OMNISPACE_ZPU_URL" not in out and "Traceback" not in out
      and not leaks(out, *[v for v in full.values() if v != "ZPU"]), out)
rc, out = wrapper("sync", dict(full, OMNISPACE_ZPU_SYNC_PASSWORD=""))
check("an empty secret counts as missing", rc == 1 and "OMNISPACE_ZPU_SYNC_PASSWORD" in out, out)
rc, out = wrapper("sync", {}, )
check("nothing set: names the warehouse DSN and the org list", rc == 1 and "OMNISPACE_WAREHOUSE_DSN" in out
      and "OMNISPACE_ORGS" in out, out)

sample = "\n".join([
    "ZPU: run 41 attention",
    "  order_lines          ok              received 1200, new 4, changed 2, unchanged 0, stale 0, tombstones 0, quarantined 3  [x]",
    "  2026-12-12 mismatch: warehouse 61 lines / 98765.43, store 62 lines / 99999.99, 0 lines in quarantine",
    "2026-12-14 01:00:00 WARNING ZPU 2026-12-12: mismatch (warehouse 61 lines / 98765.43, store 62 lines / 99999.99)",
    "ZPU: run 42 failed (SIGN_IN_FAILED: ZPU: the sync user could not sign in (HTTP 400, Invalid login credentials).)",
    "Traceback (most recent call last):",
    '  File "x.py", line 1, in <module>',
    'psycopg.OperationalError: connection to server at "db-host.example.test" (10.1.2.3), port 5432 failed',
])
lines = W.summarize(sample, "sync")
text = "\n".join(lines)
check("public log keeps run and batch status", "ZPU: run 41 attention" in lines and "  order_lines ok" in lines, lines)
check("public log drops sales figures, row counts, dates and hosts",
      not leaks(text, "98765.43", "99999.99", "1200", "2026-12-12", "db-host", "10.1.2.3", "Invalid login"), lines)
check("public log counts reconciliation differences and names the error code",
      "  1 date(s) with a reconciliation difference" in lines and any("(SIGN_IN_FAILED)" in ln for ln in lines), lines)
check("a crash shows only the exception type and a hint",
      any("unexpected error (psycopg.OperationalError)" in ln and "Session pooler" in ln for ln in lines), lines)
masked = W.mask("x " + full["OMNISPACE_WAREHOUSE_DSN"] + " db-host.example.test " + WH_PASSWORD, full)
check("mask hides the DSN, its host and its password", not leaks(masked, WH_PASSWORD, "db-host.example.test"), masked)

kpop406 = "KPOP: run 7 failed (GATEWAY_ERROR: KPOP: HTTP 406 Invalid schema: omnispace_sync)"
lines = W.summarize(kpop406, "sync")
check("a store whose Data API does not expose omnispace_sync gets the Exposed schemas hint",
      any("(GATEWAY_ERROR)" in ln and "Exposed schemas" in ln for ln in lines), lines)
replay_env = dict(full, OMNISPACE_ORGS="ZPU,PSG")
args, why = W.replay_args(dict(replay_env, OMNISPACE_REPLAY_ORGS="psg", OMNISPACE_REPLAY_SINCE="2023-11-30T16:00:00.000Z"))
check("replay: builds a replay-window call for the named organization from the given time",
      args == ["replay-window", "--org", "PSG", "--since", "2023-11-30T16:00:00.000Z"] and why is None, (args, why))
for label, over in [("no organization named", {}),
                    ("an organization outside OMNISPACE_ORGS", {"OMNISPACE_REPLAY_ORGS": "KPOP"}),
                    ("a malformed organization code", {"OMNISPACE_REPLAY_ORGS": "PSG;drop"}),
                    ("a malformed start time", {"OMNISPACE_REPLAY_ORGS": "PSG", "OMNISPACE_REPLAY_SINCE": "2023-12-01"})]:
    over.setdefault("OMNISPACE_REPLAY_SINCE", "2023-11-30T16:00:00.000Z")
    args, why = W.replay_args(dict(replay_env, **over))
    check(f"replay refuses {label}", args is None and bool(why), (args, why))
rc, out = wrapper("replay", dict(full, OMNISPACE_REPLAY_ORGS="KPOP", OMNISPACE_REPLAY_SINCE="2023-11-30T16:00:00.000Z"))
check("replay with a bad request: exit 1 before connecting, nothing loaded",
      rc == 1 and "Not run: nothing was loaded." in out and "Warehouse database:" not in out, out)

# ---------------------------------------------------------------------------------------------- end to end
print("\n-- end to end against a made-up store and a throwaway warehouse")
admin(f"drop database if exists {DB}")
admin(f"create database {DB}")
role_dsn = PG + f" dbname={DB}"
now = datetime.now(timezone.utc)
T = lambda minutes: iso(now - timedelta(minutes=minutes))
d_old = iso((now - timedelta(days=3)).replace(hour=2, minute=0, second=0, microsecond=0))
d_new = iso((now - timedelta(days=2)).replace(hour=2, minute=0, second=0, microsecond=0))
since = T(120)  # the first-load start: records last changed before this stay out
old = [TC.line(source_order_id="O-OLD", source_order_line_id=f"OLD-{i}", line_no=i + 1, order_ts=d_old,
               source_updated_at=T(300)) for i in range(3)]
new = [TC.line(source_order_id="O-NEW", source_order_line_id=f"NEW-{i}", line_no=i + 1, order_ts=d_new,
               source_updated_at=T(60 - i)) for i in range(4)]
prods = [dict(source_product_id="V-2201", product_name="Made-up Ball", sku="SKU-1", category="Balls",
              subcategory=None, brand="Made-up", list_price="1500.00", unit_cost="900.00", cost_basis="standard",
              is_active=True, source_updated_at=T(300))]
rows = dict(products=prods, order_lines=old + new, returns=[], expenses=[], targets=[], inventory_snapshots=[],
            control_totals=control(old, T(300)) + control(new, T(55)))
meta = dict(organization_code="PSG", contract_version="1.3", timezone="Asia/Manila", currency_code="PHP",
            order_time_precision="datetime", tax_basis="not_tracked",
            supports=dict(returns=True, expenses=True, targets=True, inventory_history=True, channel=True))
ref = RefBackend(TC, meta, rows)
proj = FakeProject(ref, KEY, {EMAIL: (PW, "actions-sync")})

with psycopg.connect(role_dsn) as c:
    c.execute((LOADER / "sql" / "001_warehouse.sql").read_text())
env = {"OMNISPACE_WAREHOUSE_DSN": role_dsn, "OMNISPACE_ORGS": "PSG", "OMNISPACE_PSG_URL": proj.url,
       "OMNISPACE_PSG_PUBLISHABLE_KEY": KEY, "OMNISPACE_PSG_SYNC_EMAIL": EMAIL, "OMNISPACE_PSG_SYNC_PASSWORD": PW,
       "OMNISPACE_ALLOW_INSECURE_LOCALHOST": "1", "OMNISPACE_INITIAL_SINCE": since, "OMNISPACE_PAGE_LIMIT": "2"}
secrets = (PW, KEY, EMAIL)

try:
    rc, out = wrapper("check", env)
    check("check: exit 0, meta and every entity ok", rc == 0 and "PSG: meta ok" in out and "  order_lines ok" in out
          and "FAILED" not in out, out)
    check("check: no record contents in the log", not leaks(out, "Made-up", "NEW-0", "1500.00", "C-1042", *secrets), out)
    check("check loaded nothing", wq("select count(*) from omnispace_wh.order_line")[0][0] == 0)

    rc, out = wrapper("sync", env)
    got = {r[0] for r in wq("select source_order_line_id from omnispace_wh.order_line where org_code='PSG'")}
    check("first sync: exit 0 and the run is ok", rc == 0 and "PSG: run" in out and " ok" in out, out)
    check("first sync honours OMNISPACE_INITIAL_SINCE: only lines changed after it are loaded",
          got == {r["source_order_line_id"] for r in new}, sorted(got))
    rec = wq("select status from omnispace_wh.reconciliation where org_code='PSG'")
    check("first sync: reconciliation clean for the loaded date", rec == [("ok",)], rec)
    check("sync log shows status only: no counts, figures or secrets",
          "received" not in out and not leaks(out, "2900.00", "11600.00", *secrets), out)

    rows["order_lines"].append(TC.line(source_order_id="O-NEW", source_order_line_id="NEW-9", line_no=9,
                                       order_ts=d_new, source_updated_at=iso(datetime.now(timezone.utc)
                                                                             - timedelta(minutes=3))))
    rc, out = wrapper("sync", env)
    got2 = {r[0] for r in wq("select source_order_line_id from omnispace_wh.order_line where org_code='PSG'")}
    check("next sync picks up a new line from where the last one stopped", "NEW-9" in got2 and len(got2) == 5
          and rc in (0,), (rc, sorted(got2), out))
    check("after that the warehouse watermark ignores OMNISPACE_INITIAL_SINCE (as documented: first sync only)",
          wq("select watermark > %s from omnispace_wh.sync_state where org_code='PSG' and entity='order_lines'",
             (since,))[0][0] is True)

    wm = lambda: wq("select watermark from omnispace_wh.sync_state where org_code='PSG' and entity='order_lines'")[0][0]
    wm_before = wm()
    rc, out = wrapper("replay", dict(env, OMNISPACE_REPLAY_ORGS="PSG", OMNISPACE_REPLAY_SINCE=iso(now - timedelta(days=1))))
    got3 = {r[0] for r in wq("select source_order_line_id from omnispace_wh.order_line where org_code='PSG'")}
    check("replay: reads again from OMNISPACE_REPLAY_SINCE and loads the history the first load skipped",
          rc == 0 and {r["source_order_line_id"] for r in old} <= got3 and len(got3) == 8, (rc, sorted(got3), out))
    check("replay: the hourly watermark does not move", wm() == wm_before, (wm_before, wm()))
    check("replay log shows status only: no counts, figures or secrets",
          "PSG: run" in out and "received" not in out and not leaks(out, "2900.00", *secrets), out)

    rc, out = wrapper("sync", env)
    check("reconciliation difference (new line, old control total): warning, exit 0, no figures",
          rc == 0 and "::warning" in out and "date(s) with a reconciliation difference" in out
          and not leaks(out, "14500.00", "11600.00"), out)
    hist = lambda: wq("select count(*) from omnispace_wh.reconciliation_history where org_code='PSG'")[0][0]
    h_before = hist()
    rc, out = wrapper("sync", dict(env, OMNISPACE_ATTENTION_FAILS="true"))
    check("OMNISPACE_ATTENTION_FAILS=true turns that into a failure", rc == 1, out)
    check("reconciliation history: a run with the same results adds no history rows", hist() == h_before,
          (h_before, hist()))
    per_date = wq("select control_date, array_agg(status order by hist_id) from omnispace_wh.reconciliation_history "
                  "where org_code='PSG' group by 1")
    check("reconciliation history: still records each change of a date's result",
          any(s[0] == "ok" and s[-1] == "mismatch" for _, s in per_date), per_date)

    rc, out = wrapper("sync", dict(env, OMNISPACE_PSG_SYNC_PASSWORD="wrong-password-not-real-0001"))
    check("wrong sync password: exit 1, error code shown, password not shown",
          rc == 1 and "SIGN_IN_FAILED" in out and not leaks(out, "wrong-password-not-real-0001", PW), out)

    bad_dsn = f"host=127.0.0.1 port=1 user=nobody password={WH_PASSWORD} dbname=x connect_timeout=3"
    rc, out = wrapper("sync", dict(env, OMNISPACE_WAREHOUSE_DSN=bad_dsn))
    check("warehouse unreachable: exit 1, the likely cause in one line, no stack trace, no DSN or password",
          rc == 1 and "refused the connection" in out and "Traceback" not in out
          and not leaks(out, WH_PASSWORD, "127.0.0.1", "nobody"), out)
    rc, out = wrapper("check", dict(env, OMNISPACE_WAREHOUSE_DSN=bad_dsn))
    check("same failure inside the loader (check): exception type plus the likely cause, nothing else",
          rc == 1 and "psycopg.OperationalError" in out and "refused the connection" in out
          and "Traceback" not in out and not leaks(out, WH_PASSWORD, "127.0.0.1"), out)

    wrong_pw = PG.replace("password=postgres", f"password={WH_PASSWORD}") + f" dbname={DB}"
    rc, out = wrapper("sync", dict(env, OMNISPACE_WAREHOUSE_DSN=wrong_pw))
    check("wrong database password: says the password was refused, never shows it",
          rc == 1 and "password in OMNISPACE_WAREHOUSE_DSN was refused" in out and not leaks(out, WH_PASSWORD), out)
    rc, out = wrapper("sync", dict(env, OMNISPACE_WAREHOUSE_DSN="postgresql://u:p@exa mple.invalid:5432/x?bad"))
    check("a mangled connection string fails with a clear sentence, exit 1", rc == 1 and "Traceback" not in out
          and ("not a valid connection string" in out or "could not be found" in out), out)

    n_before = wq("select count(*) from omnispace_wh.order_line")[0][0]
    rc, out = wrapper("sync", dict(env, OMNISPACE_WAREHOUSE_DSN=role_dsn + "\n", OMNISPACE_PSG_URL=proj.url + "\n",
                                   OMNISPACE_PSG_SYNC_PASSWORD=" " + PW + "\n"))
    check("secrets pasted with a line break or spaces still work (values are trimmed)",
          rc == 0 and "PSG: run" in out and "Warehouse database:" in out, out)
    rc, out = wrapper("sync", dict(env, OMNISPACE_MAX_DB_MB="1"))
    check("size limit reached: loads nothing, fails with a clear error naming the limit",
          rc == 1 and "1 MB limit" in out and "nothing was loaded" in out and "PSG: run" not in out
          and wq("select count(*) from omnispace_wh.order_line")[0][0] == n_before, out)
    rc, out = wrapper("check", dict(env, OMNISPACE_MAX_DB_MB="1"))
    check("the read-only check still runs when the size limit is reached", rc == 0 and "PSG: meta ok" in out, out)

    rc, out = wrapper("check", dict(env, OMNISPACE_FULL_LOGS="true", OMNISPACE_WAREHOUSE_DSN=bad_dsn))
    check("full logs (private repos only): the stack trace shows, secrets still masked",
          rc == 1 and "Traceback" in out and not leaks(out, WH_PASSWORD, PW, KEY), out)
finally:
    proj.close()
    admin(f"drop database if exists {DB} with (force)")

print(f"\n{len(PASS)} passed, {len(FAIL)} failed")
sys.exit(1 if FAIL else 0)
