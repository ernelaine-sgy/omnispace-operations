#!/usr/bin/env python3
"""Mutation check: break the loader on purpose, one way at a time, and confirm the test suite notices.
Each mutant is a copy of the loader in a temporary folder; the real files are never changed.
Usage: python3 -I tests/run_mutants.py <the same arguments as run_loader_tests.py, without --loader-dir>"""
import shutil, subprocess, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MUTANTS = [
    ("stale check removed in Python and SQL (older versions overwrite newer)", "omnispace_loader/warehouse.py",
     [("where excluded.source_updated_at >= t.source_updated_at", "where true"),
      ("            if row[\"source_updated_at\"] < old[0]:", "            if False:")], None),
    ("stale records counted as updates (Python check removed, SQL guard kept)", "omnispace_loader/warehouse.py",
     "            if row[\"source_updated_at\"] < old[0]:", "            if False:"),
    ("same-millisecond updates ignored (> instead of >=)", "omnispace_loader/warehouse.py",
     "where excluded.source_updated_at >= t.source_updated_at", "where excluded.source_updated_at > t.source_updated_at"),
    ("no overlap window on incremental syncs", "omnispace_loader/loader.py",
     "timedelta(minutes=self.s.overlap_minutes)", "timedelta(minutes=0)"),
    ("cursor ignores after_key (restarts each page at the timestamp)", "omnispace_loader/loader.py",
     "env = self.gw.get_page(entity, since, after, until, req[\"limit\"])",
     "env = self.gw.get_page(entity, since, None, until, req[\"limit\"])"),
    ("reconciliation counts deleted lines", "omnispace_loader/loader.py",
     "where org_code = %s and not is_deleted \"\n                        \"and order_status = 'Completed'",
     "where org_code = %s \"\n                        \"and order_status = 'Completed'"),
    ("quarantine skipped (broken records loaded)", "omnispace_loader/loader.py",
     "                    if reasons:\n                        quarantine(", "                    if False:\n                        quarantine("),
    ("reconciliation tolerance ignored", "omnispace_loader/loader.py",
     "abs(diff) <= tol and", "diff == 0 and"),
    ("organization check on records removed", "omnispace_loader/contract.py",
     "rec[\"organization_code\"] != org", "False"),
    ("page errors not enforced", "omnispace_loader/loader.py",
     "                if errs:\n                    cur.execute(\"update omnispace_wh.sync_batch set pages",
     "                if False:\n                    cur.execute(\"update omnispace_wh.sync_batch set pages"),
    ("failed batch closed instead of kept open for resume", "omnispace_loader/loader.py",
     "            if track_state and not keep_open:", "            if track_state:"),
    ("rejected page still moves the watermark", "omnispace_loader/loader.py",
     "return self._close(res, \"failed\", \"page rejected: \" + \", \".join(errs), entity, track_state,\n                                       keep_open=True)",
     "return self._close(res, \"failed\", \"page rejected: \" + \", \".join(errs), entity, track_state,\n                                       watermark_to=until)"),
    ("store's organization code in meta not checked", "omnispace_loader/contract.py",
     'if meta.get("organization_code") != expected_org:', "if False:"),
    ("stored-version lookup not scoped to the organization", "omnispace_loader/warehouse.py",
     'f"where org_code = %s and ({', 'f"where (org_code = %s or true) and ({'),
]


def main():
    args = sys.argv[1:]
    caught = 0
    real = MUTANTS
    for i, (name, rel, old, new) in enumerate(real, 1):
        pairs = old if isinstance(old, list) else [(old, new)]
        tmp = Path(tempfile.mkdtemp(prefix="mut_"))
        shutil.copytree(ROOT / "omnispace_loader", tmp / "omnispace_loader")
        shutil.copytree(ROOT / "sql", tmp / "sql")
        f = tmp / rel
        src = f.read_text()
        for o, n in pairs:
            if o not in src:
                print(f"SETUP ERROR  mutant {i} ({name}): pattern not found")
                shutil.rmtree(tmp); return 2
            src = src.replace(o, n, 1)
        f.write_text(src)
        p = subprocess.run([sys.executable, "-I", str(ROOT / "tests" / "run_loader_tests.py"), "--loader-dir", str(tmp),
                            "--fast", "--quiet", "--db-prefix", f"mut{i}", *args], capture_output=True, text=True)
        killed = p.returncode != 0
        caught += killed
        last = (p.stdout.strip().splitlines() or ["(no output)"])
        summary = next((l for l in last if " passed, " in l), "test run stopped with an error")
        print(f"{'CAUGHT ' if killed else 'MISSED '} mutant {i}: {name}  -> {summary}")
        shutil.rmtree(tmp)
    print(f"\n{caught} of {len(real)} mutants caught")
    return 0 if caught == len(real) else 1


if __name__ == "__main__":
    sys.exit(main())
