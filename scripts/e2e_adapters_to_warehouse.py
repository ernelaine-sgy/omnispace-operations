#!/usr/bin/env python3
"""
End-to-end test, LOCAL Postgres only: real approved adapters -> contract v1.3 pages -> central warehouse loader.

For each store (ProSportsGear, KpopHAVEN) it builds the store database from a COPY of the approved baseline (schema,
010 change tracking, 020 adapter, sample seed), builds a fresh central database from every migration, then does what
the sync runner will do: for each entity, open a batch, page through omnispace_api.get_page with the composite cursor,
hand each page to integration.load_page as omnispace_worker, and close the batch. Then it checks:
  * every live order line the adapter sent is one fact row, except lines dated outside dim_date (2024-2028, 20.2),
    which must be quarantined as DATE_OUT_OF_RANGE (the ProGear test seed has synthetic orders dated 2000-01-03)
  * every day reconciles EXACTLY once the adapter's own withheld lines are accounted for: control total minus loaded
    equals, to the centavo and the line, the Completed lines the adapter withheld (its v_withheld diagnostics view).
    A day that matches with nothing withheld is a plain match; any other difference fails the test.
  * KpopHAVEN lines load with cost NULL (D22), ProSportsGear lines carry cost
  * a full replay (new batches, same data) changes nothing (idempotent, 22.6)
Usage: python3 -I scripts/e2e_adapters_to_warehouse.py <socket_dir> <port>     -> last line E2E_RESULT <passed>/<failed>
"""
import datetime, json, time, os, secrets, shutil, subprocess, sys, tempfile

SOCK, PORT = sys.argv[1], sys.argv[2]
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CENTRAL = "omnispace_e2e"
ENTITIES = ["products", "order_lines", "returns", "control_totals", "expenses", "targets"]
STORES = {"progear": ("PSG", "PSG_PROGEAR", "ProGear/migrations"), "kpop": ("KPOP", "KPOP_HAVEN", "KpopHAVEN")}
PAGE = 137                                         # deliberately not a round number, so pages split mid-day
results = []


def psql(db, sql):
    out = subprocess.run(["psql", "-h", SOCK, "-p", PORT, "-U", "postgres", "-d", db, "-X", "-At", "-q", "-v", "ON_ERROR_STOP=1"],
                         input=sql, capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(f"psql {db} failed: {out.stderr.strip()[:500]}")
    return out.stdout.strip()


def lit(s):
    tag = "j" + secrets.token_hex(6)
    return f"${tag}${s}${tag}$"


def check(name, ok, detail=""):
    results.append((bool(ok), name))
    print(("PASS  " if ok else "FAIL  ") + name + ("" if ok else f"   [{detail}]"))


def build_central():
    psql("postgres", f"drop database if exists {CENTRAL}; create database {CENTRAL};")
    subprocess.run(["psql", "-h", SOCK, "-p", PORT, "-U", "postgres", "-d", CENTRAL, "-X", "-q", "-v", "ON_ERROR_STOP=1",
                    "-f", os.path.join(ROOT, "supabase/tests/local_stubs.sql")], check=True, capture_output=True)
    for f in sorted(os.listdir(os.path.join(ROOT, "supabase/migrations"))):
        r = subprocess.run(["psql", "-h", SOCK, "-p", PORT, "-U", "postgres", "-d", CENTRAL, "-X", "-q", "-v", "ON_ERROR_STOP=1",
                            "-f", os.path.join(ROOT, "supabase/migrations", f)], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError(f"migration {f} failed: {r.stderr[:400]}")


def run_sync(store, until):
    """One full pull of every entity for one store. Returns {entity: totals}."""
    org_code, system_code, _ = STORES[store]
    totals = {}
    for entity in ENTITIES:
        batch = psql(CENTRAL, f"""
          insert into integration.sync_batch (org_key, source_system_key, entity, run_type, updated_since, updated_until)
          select o.org_key, s.source_system_key, '{entity}', 'incremental', '2000-01-01T00:00:00Z', '{until}'
            from org.organization o join org.source_system s using (org_key)
           where o.org_code = '{org_code}' and s.system_code = '{system_code}' returning batch_id;""").splitlines()[0]
        psql(CENTRAL, f"update integration.sync_batch set status = 'running', started_at = now() where batch_id = '{batch}';")
        t = {"pages": 0, "received": 0, "loaded": 0, "unchanged": 0, "deleted": 0, "rejected": 0, "sent_live": 0}
        since, after = "2000-01-01T00:00:00.000Z", None
        while True:
            a = "null" if after is None else lit(after)
            page = psql(store, f"select omnispace_api.get_page('{entity}', '{since}', {a}, '{until}', {PAGE})::text;")
            p = json.loads(page)
            t["sent_live"] += sum(1 for r in p["data"] if not r.get("is_deleted"))
            summary = psql(CENTRAL, f"""begin; grant omnispace_worker to postgres; set local role omnispace_worker;
              select integration.load_page('{batch}', {lit(page)}::jsonb)::text;
              reset role; revoke omnispace_worker from postgres; commit;""")
            s = json.loads(summary.splitlines()[-1])
            t["pages"] += 1
            for k in ("received", "loaded", "unchanged", "deleted", "rejected"):
                t[k] += s[k]
            if not p.get("next"):
                break
            since, after = p["next"]["updated_at"], p["next"]["key"]
        psql(CENTRAL, f"""update integration.sync_batch set finished_at = now(),
              status = case when records_rejected > 0 then 'partial' else 'succeeded' end where batch_id = '{batch}';""")
        totals[entity] = t
    return totals


def q1(sql):
    return psql(CENTRAL, sql)


def main():
    work = tempfile.mkdtemp()
    try:
        shutil.copytree(os.path.join(ROOT, "baseline"), os.path.join(work, "baseline"))
        B = os.path.join(work, "baseline/approved_baseline"); S = os.path.join(work, "baseline/source_schema_references")
        for store, (_, _, src) in STORES.items():
            r = subprocess.run(["bash", os.path.join(B, f"task2_{store}_v1.3/run_all.sh"), os.path.join(S, src),
                                os.path.join(B, "contract_v1.3"), SOCK, PORT], capture_output=True, text=True)
            last = r.stdout.strip().splitlines()[-1] if r.stdout.strip() else r.stderr[-300:]
            check(f"{store}: source database built from the approved baseline, adapter tests pass ({last})", r.returncode == 0, last)
        build_central()
        check("central database built from all migrations", True)

        # The adapters serve only rows last changed more than 60 s ago (in-flight writes settle first), and the stores
        # were just seeded, so wait that window out, then pull up to one minute before now, as the runner will.
        print("   waiting 65 s for the adapters' 60-second settle window ...", flush=True)
        time.sleep(65)
        until = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=1)).strftime("%Y-%m-%dT%H:%M:%S.") + "000Z"
        first = {store: run_sync(store, until) for store in STORES}
        for store, (code, _, _) in STORES.items():
            t = first[store]
            ol, ret = t["order_lines"], t["returns"]
            print(f"   {store}: " + ", ".join(f"{e} {v['received']} recv/{v['loaded']} loaded/{v['rejected']} rejected in {v['pages']} pages"
                                         for e, v in t.items()))
            facts = int(q1(f"select count(*) from core.fact_sales_line f join org.organization o using (org_key) where o.org_code = '{code}'"))
            q_reasons = q1(f"""select coalesce(string_agg(distinct q.entity || '=' || (q.reasons ->> 0), ','), '') from integration.quarantine_record q
                              join integration.sync_batch b using (batch_id) join org.organization o on o.org_key = q.org_key
                              where o.org_code = '{code}'""")
            out_of_range = int(q1(f"""select count(distinct q.source_record_key) from integration.quarantine_record q join org.organization o using (org_key)
                                    where o.org_code = '{code}' and q.entity = 'order_lines' and q.reasons = '["DATE_OUT_OF_RANGE"]'
                                      and left(q.payload ->> 'order_ts', 4)::int not between 2024 and 2028"""))
            check(f"{store}: every live order line is one fact row or quarantined as out of date range "
                  f"({ol['sent_live']} sent = {facts} facts + {out_of_range} out of range)",
                  facts + out_of_range == ol["sent_live"] and ol["rejected"] == out_of_range, f"{ol}")
            check(f"{store}: the only quarantine reason is DATE_OUT_OF_RANGE (synthetic year-2000 test orders), or nothing",
                  q_reasons in ("", "order_lines=DATE_OUT_OF_RANGE", "control_totals=DATE_OUT_OF_RANGE,order_lines=DATE_OUT_OF_RANGE"), q_reasons)
            rfacts = int(q1(f"select count(*) from core.fact_returns f join org.organization o using (org_key) where o.org_code = '{code}'"))
            check(f"{store}: every live return line is one fact row ({ret['sent_live']} sent, {rfacts} facts)",
                  rfacts == ret["sent_live"] and ret["rejected"] == 0, f"sent {ret['sent_live']} facts {rfacts}")
            prods = int(q1(f"select count(*) from core.dim_product p join org.organization o using (org_key) where o.org_code = '{code}' and not is_placeholder"))
            check(f"{store}: products loaded ({prods}), none rejected", prods == t["products"]["loaded"] and t["products"]["rejected"] == 0,
                  f"{prods} vs {t['products']}")
            # withheld Completed lines per Manila day, from the adapter's own diagnostics
            if store == "progear":
                wsql = """select ((x.order_date at time zone 'Asia/Manila')::date)::text, count(*), sum((x.gross_c - x.alloc_c) / 100.0)::numeric(16,2)
                          from omnispace_api.v_line_costed x join omnispace_api.status_map m on m.source_status = x.status
                          where x.refusal is not null and m.order_status = 'Completed' group by 1"""
            else:
                wsql = "select null, 0, 0 where false"
                check("kpop: adapter withholds nothing", psql(store, "select count(*) from omnispace_api.v_withheld") == "0")
            withheld = {}
            for row in filter(None, psql(store, wsql).splitlines()):
                d, n, amt = row.split("|"); withheld[d] = (int(n), amt)
            rows = q1(f"""select control_date || '|' || status || '|' || (control_lines - loaded_lines) || '|' || diff_net_sales
                         from integration.reconciliation r join org.organization o using (org_key) where o.org_code = '{code}' order by 1""").splitlines()
            ctl = int(q1(f"""select count(*) from core.source_control_total c join org.organization o using (org_key) where o.org_code = '{code}'"""))
            plain = explained = bad = 0; bad_rows = []
            for row in rows:
                d, st, dl, diff = row.split("|")
                n, amt = withheld.get(d, (0, "0.00"))
                if st == "match" and int(dl) == 0 and diff == "0.00" and n == 0:
                    plain += 1
                elif int(dl) == n and diff == amt and n > 0:
                    explained += 1
                else:
                    bad += 1; bad_rows.append(row)
            check(f"{store}: all {len(rows)} days reconcile exactly ({plain} plain matches, {explained} differences fully explained by "
                  f"{sum(v[0] for v in withheld.values())} withheld lines, {bad} unexplained)",
                  bad == 0 and len(rows) == ctl and ctl > 0 and explained == len(withheld), bad_rows[:3])
        # ---- reporting layer (M5): what the dashboards will show ----
        psql(CENTRAL, "begin; grant omnispace_worker to postgres; set local role omnispace_worker; select reporting.refresh_changed(); reset role; revoke omnispace_worker from postgres; commit;")
        for store, (code, _, _) in STORES.items():
            same = q1(f"""select (select coalesce(sum(net_sales_php), 0) from reporting.daily_org_channel oc join org.organization o using (org_key) where o.org_code = '{code}')
                          = (select coalesce(sum(f.net_sales_php), 0) from core.fact_sales_line f join core.dim_order_status s using (status_key)
                             join org.organization o using (org_key) where o.org_code = '{code}' and s.status_name = 'Completed')""")
            check(f"{store}: daily summaries equal the Completed fact lines", same == "t")
            # every KPI day equals the store's own control total, minus exactly what the adapter withheld that day
            bad = q1(f"""select count(*) from integration.reconciliation r join org.organization o using (org_key)
                         left join reporting.v_daily_kpis k on k.org_key = r.org_key and k.full_date = r.control_date
                         where o.org_code = '{code}' and coalesce(k.net_sales_php, 0) <> r.loaded_net_sales""")
            check(f"{store}: dashboard net sales (v_daily_kpis) equal reconciled loaded net sales on every day", bad == "0", bad)
            # the OLAP function, called as a signed-in active Executive (temporary user, rolled back)
            out = psql(CENTRAL, f"""begin;
              insert into auth.users (id, email) values ('eeeeeeee-0000-0000-0000-00000000e2e1', 'e2e@olap.test');
              update app.profiles set is_active = true where id = 'eeeeeeee-0000-0000-0000-00000000e2e1';
              select set_config('request.jwt.claims', '{{"sub":"eeeeeeee-0000-0000-0000-00000000e2e1","role":"authenticated","aal":"aal1"}}', true);
              set local role authenticated;
              select (select sum((r ->> 'net_sales')::numeric) from jsonb_array_elements(api.olap('{{organization,month}}', '{{net_sales}}', 'rollup',
                        '2024-01-01', '2028-12-31', '{{"organization":["{code}"]}}', 5000) -> 'rows') r
                      where (r ->> 'month_is_total')::boolean and not (r ->> 'organization_is_total')::boolean)::text;
              reset role;
              select (select sum(f.net_sales_php) from core.fact_sales_line f join core.dim_order_status s using (status_key)
                      join org.organization o using (org_key) where o.org_code = '{code}' and s.status_name = 'Completed')::text;
              rollback;""").splitlines()
            check(f"{store}: OLAP rollup total (as a signed-in Executive) equals the Completed fact total ({out[-1]})",
                  len(out) >= 2 and out[-2] == out[-1], out[-2:])
        kp = q1("""select count(*) filter (where unit_cost is null and cogs is null and gross_profit is null) || '|' || count(*)
                   from core.fact_sales_line f join org.organization o using (org_key) where o.org_code = 'KPOP'""").split("|")
        check(f"kpop: all {kp[1]} lines loaded with cost NULL, never 0 (D22)", kp[0] == kp[1] and int(kp[1]) > 0, kp)
        pg = q1("""select count(*) filter (where cost_basis <> 'not_tracked' and cogs is not null) || '|' || count(*)
                   from core.fact_sales_line f join org.organization o using (org_key) where o.org_code = 'PSG'""").split("|")
        check(f"progear: lines with a cost carry COGS ({pg[0]} of {pg[1]})", int(pg[0]) > 0, pg)
        check("every batch closed as succeeded, or partial exactly when it quarantined something",
              q1("""select count(*) from integration.sync_batch where not ((status = 'succeeded' and records_rejected = 0)
                      or (status = 'partial' and records_rejected > 0))""") == "0")

        snap = "select md5(string_agg(row(org_key, source_order_line_id, date_key, product_key, channel_key, customer_key, quantity, net_sales_php, cogs_php)::text, ',' order by org_key, source_order_line_id)) from core.fact_sales_line"
        before = q1(snap); counts = q1("select (select count(*) from core.fact_sales_line) || '|' || (select count(*) from core.fact_returns) || '|' || (select count(*) from core.dim_product) || '|' || (select count(*) from core.dim_customer)")
        recsnap = "select md5(string_agg(row(org_key, control_date, status, loaded_lines, loaded_net_sales)::text, ',' order by org_key, control_date)) from integration.reconciliation"
        rec_before = q1(recsnap)
        second = {store: run_sync(store, until) for store in STORES}
        check("full replay with new batches: same facts, same dimensions, no duplicates",
              q1(snap) == before and q1("select (select count(*) from core.fact_sales_line) || '|' || (select count(*) from core.fact_returns) || '|' || (select count(*) from core.dim_product) || '|' || (select count(*) from core.dim_customer)") == counts,
              "changed")
        check("replay rejects exactly what the first run rejected, and reconciliation is unchanged",
              all(second[st][e]["rejected"] == first[st][e]["rejected"] for st in STORES for e in ENTITIES)
              and q1(recsnap) == rec_before)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    passed = sum(ok for ok, _ in results)
    print(f"E2E_RESULT {passed}/{len(results) - passed}")
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
