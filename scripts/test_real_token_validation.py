"""Offline checks for the input validation in real_token_test.py (no network, no database).
Run: python3 -I scripts/test_real_token_validation.py   -> last line VALIDATION_RESULT <passed>/<failed>"""
import importlib.util, pathlib, sys

spec = importlib.util.spec_from_file_location("rt", pathlib.Path(__file__).with_name("real_token_test.py"))
rt = importlib.util.module_from_spec(spec); spec.loader.exec_module(rt)

def refused(fn, *a):
    try:
        fn(*a)
    except SystemExit as e:
        return str(e).startswith("REFUSED")
    return False

good = {"run": "abcd1234", "domain": "example.com"}
cases = [
    ("valid state accepted", not refused(rt.validate_state, dict(good))),
    ("run id with trailing newline refused", refused(rt.validate_state, dict(good, run="abcd1234\n"))),
    ("domain with trailing newline refused", refused(rt.validate_state, dict(good, domain="example.com\n"))),
    ("run id with extra text refused", refused(rt.validate_state, dict(good, run="abcd1234x"))),
    ("SQL in saved domain refused", refused(rt.validate_state, dict(good, domain="x.com'); drop table t; --"))),
    ("SQL in --email-domain refused", refused(rt.valid_domain, "x.com' or '1'='1")),
    ("plain --email-domain accepted", rt.valid_domain("Example.COM") == "example.com"),
    ("bcrypt hash with trailing newline rejected", rt.BCRYPT_RE.fullmatch("$2a$10$" + "a" * 53 + "\n") is None),
    ("well-formed bcrypt hash accepted", rt.BCRYPT_RE.fullmatch("$2a$10$" + "a" * 53) is not None),
]
for name, ok in cases:
    print(("PASS  " if ok else "FAIL  ") + name)
passed = sum(ok for _, ok in cases)
print(f"VALIDATION_RESULT {passed}/{len(cases) - passed}")
sys.exit(0 if passed == len(cases) else 1)
