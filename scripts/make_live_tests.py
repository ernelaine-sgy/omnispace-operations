#!/usr/bin/env python3
"""Generates supabase/tests/live/m{1,2,3,4,5,6,32,33,35,58,59}_live.sql from the local test files. A live variant has no transaction wrapper
and ends with a deliberate exception, so a SQL tool that runs it as one transaction rolls everything back and returns
'LIVE_Mx_RESULT passed=.. failed=.. failures=..' in the error text."""
import os, re
T = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "supabase", "tests")
def final(tag):
    return (f"do $$\ndeclare p int; f int; fl text;\nbegin\n  select count(*) filter (where ok), count(*) filter (where not ok), "
            f"coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;\n"
            f"  raise exception '{tag} passed=% failed=% failures=%', p, f, fl;\nend $$;\n")
hdr = ("-- LIVE variant (generated from {0}): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls "
       "everything back\n-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.\n")
def from_collecting(src, tag):
    s = open(os.path.join(T, src)).read().replace("begin;\n", "", 1)
    s = re.sub(r"do \$\$\ndeclare p int; f int; fl text;.*?end \$\$;\nrollback;\n", final(tag), s, flags=re.S)
    return hdr.format(src) + s
def m1():
    s = open(os.path.join(T, "m1_foundation.sql")).read()
    s = re.sub(r"^\\echo.*\n", "", s, flags=re.M)
    s = s.replace("begin if coalesce(cond, false) then raise notice 'PASS  %', msg; else raise exception 'FAIL  %', msg; end if; end $$;",
                  "begin insert into t_results values (coalesce(cond, false), msg); end $$;")
    s = s.replace("  if got then raise notice 'PASS  %', msg; else raise exception 'FAIL  %', msg; end if;",
                  "  insert into t_results values (got, msg);")
    s = s.replace("  if n = 0 then raise notice 'PASS  signed-in user with no profile sees 0 rows of %', t;\n"
                  "  else raise exception 'FAIL  signed-in user with no profile sees % rows of %', n, t; end if;",
                  "  insert into t_results values (n = 0, 'signed-in user with no profile sees 0 rows of ' || t);")
    assert "raise exception 'FAIL" not in s, "m1 helper not converted"
    return hdr.format("m1_foundation.sql") + "create temp table t_results (ok boolean, msg text);\n" + s + final("LIVE_M1_RESULT")
os.makedirs(os.path.join(T, "live"), exist_ok=True)
for name, text in [("m1_live.sql", m1()), ("m2_live.sql", from_collecting("m2_auth.sql", "LIVE_M2_RESULT")),
                   ("m3_live.sql", from_collecting("m3_sync.sql", "LIVE_M3_RESULT")),
                   ("m4_live.sql", from_collecting("m4_warehouse.sql", "LIVE_M4_RESULT")),
                   ("m5_live.sql", from_collecting("m5_reporting.sql", "LIVE_M5_RESULT")),
                   ("m6_live.sql", from_collecting("m6_runner.sql", "LIVE_M6_RESULT")),
                   ("m32_live.sql", from_collecting("m32_key_counters.sql", "LIVE_M32_RESULT")),
                   ("m33_live.sql", from_collecting("m33_approve_zpu.sql", "LIVE_M33_RESULT")),
                   ("m35_live.sql", from_collecting("m35_store_push.sql", "LIVE_M35_RESULT")),
                   ("m58_live.sql", from_collecting("m58_system_review.sql", "LIVE_M58_RESULT")),
                   ("m59_live.sql", from_collecting("m59_freshness.sql", "LIVE_M59_RESULT"))]:
    open(os.path.join(T, "live", name), "w").write(text); print("wrote", name)
