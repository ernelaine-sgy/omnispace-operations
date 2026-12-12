"""Offline tests for gateway_smoke_test.py against a FAKE Supabase server on 127.0.0.1 (no real project, no network).

The fake answers the way Supabase Auth and the Data API (PostgREST) do for a correct install of 010+020+030:
anon is refused with 401, omnispace_api is unexposed (406 PGRST106), the allow-listed sync account gets meta() and
pages, private tables return [] under RLS, a tampered token gets 401. Each "broken install" scenario flips one of
those; the smoke test must FAIL for every one of them and PASS only for the correct install.
Run: python3 -I scripts/test_gateway_smoke.py   -> last line SMOKE_HARNESS_RESULT <passed>/<failed>
"""
import base64, contextlib, importlib.util, io, json, os, pathlib, sys, tempfile, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

spec = importlib.util.spec_from_file_location("smoke", pathlib.Path(__file__).with_name("gateway_smoke_test.py"))
smoke = importlib.util.module_from_spec(spec); spec.loader.exec_module(smoke)

KEY = "sb_publishable_FAKEfakeFAKEfake0123456789"
EMAIL, PASSWORD = "omnispace-sync@test.invalid", "correct horse battery staple 42"


def b64(d):
    return base64.urlsafe_b64encode(json.dumps(d, separators=(",", ":")).encode()).decode().rstrip("=")


TOKEN = f"{b64({'alg': 'HS256'})}.{b64({'sub': '0a5c5e11-0000-0000-0000-000000000001', 'role': 'authenticated'})}.c2lnbmF0dXJl"
META = {"organization_code": "PSG", "contract_version": "1.3", "timezone": "Asia/Manila", "currency_code": "PHP",
        "order_time_precision": "datetime", "tax_basis": "not_tracked",
        "supports": {"returns": True, "expenses": False, "targets": False, "inventory_history": False, "channel": False}}


def page(entity, args):
    rows = [{"source_product_id": f"P{i}", "source_updated_at": "2026-12-01T00:00:00.000Z"} for i in range(2)]
    return {"entity": entity, "contract_version": "1.3", "updated_since": args.get("updated_since"),
            "updated_until": args.get("updated_until"), "after_key": None, "count": len(rows), "data": rows,
            "next": None, "generated_at": "2026-12-13T00:00:00.000Z"}


def make_handler(broken):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def send(self, status, body=None):
            data = b"" if body is None else json.dumps(body).encode()
            self.send_response(status); self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)

        def who(self):
            if self.headers.get("apikey") != KEY:
                return "nokey"
            auth = self.headers.get("Authorization", "")
            if not auth:
                return "anon"
            return "sync" if auth == f"Bearer {TOKEN}" else "bad"

        def do_GET(self):
            w = self.who()
            if self.path == "/auth/v1/health":
                return self.send(200, {"name": "GoTrue"}) if w != "nokey" else self.send(401, {"msg": "no apikey"})
            if w == "bad":
                return self.send(401, {"code": "PGRST301", "message": "JWSError"})
            table = self.path.split("/rest/v1/")[1].split("?")[0]
            if table in ("sales", "sale_items", "customers", "returns"):
                return self.send(200, [{"id": 1}] if broken == "private_rows_visible" else [])
            if table == "products":
                return self.send(200, [{"id": 1}])
            return self.send(404, {"code": "PGRST205", "message": "not found"})

        def do_POST(self):
            w = self.who()
            n = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(n) or b"{}")
            if self.path.startswith("/auth/v1/token"):
                ok = body.get("email") == EMAIL and body.get("password") == PASSWORD and broken != "login_fails"
                return self.send(200, {"access_token": TOKEN}) if ok else self.send(400, {"error_description": "Invalid login credentials"})
            if self.path.startswith("/auth/v1/logout"):
                return self.send(204) if w == "sync" else self.send(401, {"msg": "no session"})
            if w == "bad":
                return self.send(401, {"code": "PGRST301", "message": "JWSError"})
            schema = self.headers.get("Content-Profile")
            if schema == "omnispace_api" and broken != "adapter_exposed":
                return self.send(406, {"code": "PGRST106", "message": "The schema must be one of the following: public, omnispace_sync"})
            fn = self.path.rsplit("/", 1)[1]
            allowed = w == "sync" or broken == "anon_allowed"
            if not allowed:
                return self.send(401, {"code": "42501", "message": "permission denied for schema omnispace_sync"})
            if fn == "meta":
                return self.send(200, dict(META, organization_code="KPOP") if broken == "wrong_org" else META)
            if fn == "get_page":
                if body.get("limit") == 0 and broken != "validation_swallowed":
                    return self.send(400, {"code": "PT400", "message": "BAD_LIMIT"})
                p = page(body.get("entity") or body.get("p_entity"), body)
                if broken == "limit_ignored":
                    p["data"] = p["data"] * 4; p["count"] = len(p["data"])
                return self.send(200, p)
            return self.send(404, {"code": "PGRST202", "message": "function not found"})
    return H


def run_against(broken):
    srv = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(broken))
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{srv.server_address[1]}"
    results, notes = [], {}
    with contextlib.redirect_stdout(io.StringIO()):
        smoke.run_checks("psg", url, KEY, EMAIL, PASSWORD, results, notes)
    srv.shutdown()
    return results, notes


def all_pass(results):
    return bool(results) and all(ok for ok, _, _ in results)


cases = []
good, notes = run_against(None)
cases.append(("correct install: every smoke check passes", all_pass(good)))
cases.append(("correct install: ran the full set (>= 20 checks)", len(good) >= 20))
cases.append(("correct install: public catalog recorded as readable, not a failure",
              "readable by the sync account: True" in notes.get("public_catalog", "")))
for broken in ("anon_allowed", "adapter_exposed", "private_rows_visible", "wrong_org", "login_fails",
               "validation_swallowed", "limit_ignored"):
    res, _ = run_against(broken)
    cases.append((f"broken install '{broken}' is caught", not all_pass(res)))

# network down: closed port -> a FAIL result, no exception
res = []
with contextlib.redirect_stdout(io.StringIO()):
    smoke.run_checks("psg", "http://127.0.0.1:9", KEY, EMAIL, PASSWORD, res, {})
cases.append(("network down produces a FAIL, not a crash", res and not res[0][0] and "NETWORK_ERROR" in res[0][2]))

# evidence file never contains the password, the key or the token
with tempfile.TemporaryDirectory() as d:
    smoke.EVIDENCE_DIR = d
    path, _ = smoke.write_evidence("psg", "https://abcdefghijklmnopqrst.supabase.co",
                                   good + [(False, "echo", f"{PASSWORD} {KEY} {TOKEN}")], notes, [PASSWORD, KEY])
    text = open(path).read()
cases.append(("evidence contains no password, key or token",
              PASSWORD not in text and KEY not in text and TOKEN not in text and "<jwt redacted>" in text))


def refused_main(argv, env_key):
    os.environ["ORG_PUBLISHABLE_KEY"] = env_key
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            smoke.main(argv)
    except SystemExit as e:
        return str(e).startswith("REFUSED")
    return False


ok_args = ["--org", "psg", "--url", "https://abcdefghijklmnopqrst.supabase.co", "--email", EMAIL]
cases.append(("secret key refused before anything is sent", refused_main(ok_args, "sb_secret_abc")))
svc = f"{b64({'alg': 'HS256'})}.{b64({'role': 'service_role'})}.c2ln"
cases.append(("service_role JWT refused", refused_main(ok_args, svc)))
cases.append(("non-Supabase URL refused", refused_main(["--org", "psg", "--url", "https://evil.example.com", "--email", EMAIL], KEY)))
cases.append(("http (not https) URL refused", refused_main(["--org", "psg", "--url", "http://abcdefghijklmnopqrst.supabase.co", "--email", EMAIL], KEY)))
cases.append(("e-mail with a newline refused", refused_main(["--org", "psg", "--url", "https://abcdefghijklmnopqrst.supabase.co", "--email", EMAIL + "\nx"], KEY)))

for name, ok in cases:
    print(("PASS  " if ok else "FAIL  ") + name)
passed = sum(bool(ok) for _, ok in cases)
print(f"SMOKE_HARNESS_RESULT {passed}/{len(cases) - passed}")
sys.exit(0 if passed == len(cases) else 1)
