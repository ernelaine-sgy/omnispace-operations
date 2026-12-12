#!/usr/bin/env python3
"""
OmniSpace gateway smoke test: the FIRST real HTTPS call to one organization's sync gateway.

Run on YOUR computer, after that organization has installed 010 + 020 + 030, created the sync account, added it to
omnispace_sync.allowed_user, and exposed ONLY omnispace_sync in its Data API settings.

It uses only:
    --org          psg | kpop            which organization (sets the expected code and the private tables to probe)
    --url          https://<ref>.supabase.co   the organization's project URL
    env ORG_PUBLISHABLE_KEY              the organization's publishable (sb_publishable_...) or legacy anon key
    --email        the sync account's e-mail
    the sync password, typed at a hidden prompt (never an argument, never an environment variable, never saved)

It refuses secret / service_role keys. It reads nothing but the gateway's meta() and two small pages, plus row
COUNTS from the organization's private tables (which must be 0 for the sync account). It writes no data rows to the
evidence file: only statuses, counts, error codes and field names. Tokens, the password and the key are redacted.

    export ORG_PUBLISHABLE_KEY=sb_publishable_...
    python3 scripts/gateway_smoke_test.py --org psg --url https://<ref>.supabase.co --email omnispace-sync@...

Writes docs/evidence/gateway_<org>_<UTC timestamp>.md. Exit code 0 only when every check passed.
"""
import argparse, base64, datetime, getpass, json, os, re, socket, sys, urllib.error, urllib.request
from http.client import HTTPException

TIMEOUT_SECONDS = 30
EVIDENCE_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "evidence")
URL_RE = re.compile(r"https://[a-z0-9]{20}\.supabase\.co")
EMAIL_RE = re.compile(r"[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,253}\.[A-Za-z]{2,63}")
ORGS = {
    # expected organization_code from meta(); private tables that must show 0 rows to the sync account;
    # one table the organization's own policy makes public (readable by design, recorded, not a failure)
    "psg":  {"name": "ProSportsGear PH", "code": "PSG",
             "private": ["sales", "sale_items", "customers", "returns"], "public": "products"},
    "kpop": {"name": "KpopHAVEN PH", "code": "KPOP",
             "private": ["orders", "order_items", "customers", "products", "inventory"], "public": None},
}
META_KEYS = {"organization_code", "contract_version", "timezone", "currency_code",
             "order_time_precision", "tax_basis", "supports"}
PAGE_KEYS = {"entity", "contract_version", "updated_since", "updated_until", "after_key", "count", "data", "next",
             "generated_at"}


# ---------------------------------------------------------------- safety
def jwt_claims(token):
    try:
        part = token.split(".")[1]
        return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    except Exception:
        return None


def check_key(key):
    if not key:
        sys.exit("Set ORG_PUBLISHABLE_KEY to the organization's publishable (or legacy anon) key.")
    if key.startswith("sb_secret_"):
        sys.exit("REFUSED: that is a secret key. Use the publishable key. Never share the secret key.")
    claims = jwt_claims(key)
    if claims and claims.get("role") not in (None, "anon"):
        sys.exit(f"REFUSED: that key has role '{claims.get('role')}'. Only the publishable/anon key is allowed.")
    if not (key.startswith("sb_publishable_") or (claims and claims.get("role") == "anon")):
        sys.exit("REFUSED: that does not look like a publishable key (sb_publishable_...) or a legacy anon key.")
    return key


def redact(text, secrets_):
    text = re.sub(r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*", "<jwt redacted>", str(text))
    text = re.sub(r"sb_(publishable|secret)_[A-Za-z0-9_-]+", r"sb_\1_<redacted>", text)
    for s in secrets_:
        if s:
            text = text.replace(s, "<redacted>")
    return text


def ts(dt):
    return dt.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.") + f"{dt.microsecond // 1000:03d}Z"


# ---------------------------------------------------------------- HTTP
class Resp:
    def __init__(self, status, body):
        self.status, self.raw = status, body
        try:
            self.json = json.loads(body) if body else None
        except ValueError:
            self.json = None

    @property
    def code(self):
        return self.json.get("code") if isinstance(self.json, dict) else None

    @property
    def message(self):
        if isinstance(self.json, dict):
            return str(self.json.get("message") or self.json.get("msg") or self.json.get("error_description") or "")
        return ""

    def __repr__(self):
        return f"HTTP {self.status} {self.code or ''} {self.message[:120]}".strip()


def http(method, url, key, token=None, body=None, headers=None):
    h = {"apikey": key, "Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    elif jwt_claims(key):
        h["Authorization"] = f"Bearer {key}"
    h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as r:
            return Resp(r.status, r.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as e:
        try:
            body_text = e.read().decode("utf-8", "replace")
        except (OSError, HTTPException):
            body_text = ""
        return Resp(e.code, body_text)
    except (urllib.error.URLError, socket.timeout, TimeoutError, ConnectionError, HTTPException, OSError) as e:
        return Resp(0, json.dumps({"code": "NETWORK_ERROR", "message": f"{type(e).__name__}: {getattr(e, 'reason', e)}"}))


# ---------------------------------------------------------------- checks
def run_checks(org, url, key, email, password, results, notes):
    secrets_ = [password, key]
    cfg = ORGS[org]

    def check(name, cond, got=""):
        got = redact(got, secrets_)[:160]
        results.append((bool(cond), name, got))
        print(("PASS  " if cond else "FAIL  ") + name + ("" if cond else f"   [{got}]"))
        return bool(cond)

    def refused(r):
        return r.status in (401, 403)

    def rpc(fn, args, token=None, schema="omnispace_sync"):
        return http("POST", f"{url}/rest/v1/rpc/{fn}", key, token, args, {"Content-Profile": schema})

    def count_rows(table, token):
        return http("GET", f"{url}/rest/v1/{table}?select=*&limit=1", key, token, None, {"Accept-Profile": "public"})

    until = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=1)
    window = {"updated_since": ts(until - datetime.timedelta(days=45)), "updated_until": ts(until)}
    print(f"== OmniSpace gateway smoke test: {cfg['name']} ({url})")

    r = http("GET", f"{url}/auth/v1/health", key)
    if not check("project reachable (Auth health)", r.status == 200, repr(r)):
        return                                                # nothing else can work; stop here

    # ---- without signing in (publishable key only) ----
    r = rpc("meta", {})
    check("anon: gateway meta() refused", refused(r), repr(r))
    r = rpc("get_page", dict(entity="products", limit=1, **window))
    check("anon: gateway get_page() refused", refused(r), repr(r))
    r = rpc("get_page", dict(p_entity="products", p_updated_since=window["updated_since"]), schema="omnispace_api")
    check("anon: adapter schema omnispace_api is not exposed (PGRST106)",
          r.status == 406 and r.code == "PGRST106", repr(r))

    # ---- sign in as the sync account ----
    r = http("POST", f"{url}/auth/v1/token?grant_type=password", key, None, {"email": email, "password": password})
    token = (r.json or {}).get("access_token") if isinstance(r.json, dict) else None
    if not check("sync account signs in", r.status == 200 and token, repr(r)):
        return
    claims = jwt_claims(token) or {}
    check("sync token has role authenticated", claims.get("role") == "authenticated", f"role={claims.get('role')}")
    secrets_.append(token)

    # ---- the two calls OmniSpace makes ----
    r = rpc("meta", {}, token)
    m = r.json if isinstance(r.json, dict) else {}
    check("sync: meta() answers 200", r.status == 200, repr(r))
    check("sync: meta() has every contract field", META_KEYS <= set(m), f"missing {sorted(META_KEYS - set(m))}")
    check("sync: contract_version is 1.3", m.get("contract_version") == "1.3", f"got {m.get('contract_version')}")
    check(f"sync: organization_code is {cfg['code']}", m.get("organization_code") == cfg["code"],
          f"got {m.get('organization_code')}")
    notes["meta"] = m                                         # capability flags only; no business data

    for entity in ("products", "order_lines"):
        r = rpc("get_page", dict(entity=entity, after_key=None, limit=5, **window), token)
        p = r.json if isinstance(r.json, dict) else {}
        ok = check(f"sync: get_page({entity}) answers 200", r.status == 200, repr(r))
        if ok:
            check(f"sync: {entity} page has the contract envelope", PAGE_KEYS <= set(p),
                  f"missing {sorted(PAGE_KEYS - set(p))}")
            check(f"sync: {entity} page respects limit 5",
                  isinstance(p.get("data"), list) and len(p["data"]) <= 5 and p.get("count") == len(p["data"]),
                  f"count={p.get('count')}")
            notes[entity] = {"count": p.get("count"), "has_next": p.get("next") is not None,
                             "fields": sorted(p["data"][0]) if p.get("data") else []}

    r = rpc("get_page", dict(entity="products", limit=0, **window), token)
    check("sync: adapter validation reaches the caller (limit 0 -> 400 BAD_LIMIT)",
          r.status == 400 and "BAD_LIMIT" in r.message, repr(r))
    r = rpc("get_page", dict(p_entity="products", p_updated_since=window["updated_since"]), token, schema="omnispace_api")
    check("sync: adapter schema not reachable directly either", r.status == 406 and r.code == "PGRST106", repr(r))

    # ---- the sync account sees none of the organization's private rows ----
    for table in cfg["private"]:
        r = count_rows(table, token)
        n = r.raw.strip() if r.status == 200 else None
        # 200 with [] (RLS hides every row) or 401/403 (no grant) both mean no access. 404 is a FAIL: it means
        # the table name is wrong, so nothing was actually probed.
        check(f"sync: private table {table} shows no rows", (r.status == 200 and n == "[]") or refused(r),
              repr(r) if r.status != 200 else "rows visible")
    if cfg["public"]:
        r = count_rows(cfg["public"], token)
        visible = r.status == 200 and r.raw.strip() not in ("", "[]")
        notes["public_catalog"] = (f"{cfg['public']} readable by the sync account: {visible} "
                                   "(the organization's own public policy; not opened by the gateway)")

    # ---- a tampered token is rejected ----
    h, pl, s = token.split(".")
    forged = jwt_claims(token); forged["sub"] = "00000000-0000-0000-0000-000000000000"
    pl2 = base64.urlsafe_b64encode(json.dumps(forged, separators=(",", ":")).encode()).decode().rstrip("=")
    r = rpc("meta", {}, f"{h}.{pl2}.{s}")
    check("tampered token rejected", r.status == 401, repr(r))

    # ---- sign out (revokes this session's refresh token) ----
    r = http("POST", f"{url}/auth/v1/logout?scope=local", key, token)
    check("sync account signs out", r.status in (200, 204), repr(r))


def write_evidence(org, url, results, notes, secrets_):
    os.makedirs(EVIDENCE_DIR, exist_ok=True)
    now = datetime.datetime.now(datetime.timezone.utc)
    path = os.path.join(EVIDENCE_DIR, f"gateway_{org}_{now.strftime('%Y%m%dT%H%M%SZ')}.md")
    passed = sum(ok for ok, _, _ in results)
    lines = [f"# Gateway smoke test: {ORGS[org]['name']}", "",
             f"- Run (UTC): {now.isoformat(timespec='seconds')}",
             f"- Project: {url}", "- Credentials: publishable key + sync account (both redacted); no secret key used",
             f"- Result: **{passed} passed, {len(results) - passed} failed**", "",
             "| Result | Check | Detail |", "|---|---|---|"]
    for ok, name, got in results:
        lines.append(f"| {'PASS' if ok else 'FAIL'} | {name} | {'' if ok else got.replace('|', '/')} |")
    lines += ["", "## Observations (no business data)", "", "```json", json.dumps(notes, indent=2), "```", ""]
    with open(path, "w") as f:
        f.write(redact("\n".join(lines), secrets_))
    return path, passed


def main(argv=None):
    ap = argparse.ArgumentParser(description="First real HTTPS call to an organization's OmniSpace sync gateway.")
    ap.add_argument("--org", required=True, choices=sorted(ORGS))
    ap.add_argument("--url", required=True)
    ap.add_argument("--email", required=True)
    a = ap.parse_args(argv)
    url = a.url.strip().rstrip("/").lower()
    if not URL_RE.fullmatch(url):
        sys.exit("REFUSED: --url must be https://<20-character project ref>.supabase.co")
    if not EMAIL_RE.fullmatch(a.email.strip()):
        sys.exit("REFUSED: --email is not a plain e-mail address.")
    key = check_key(os.environ.get("ORG_PUBLISHABLE_KEY", "").strip())
    password = getpass.getpass(f"Sync account password for {a.email.strip()} (hidden): ")
    if not password:
        sys.exit("No password given; nothing was sent.")
    results, notes = [], {}
    try:
        run_checks(a.org, url, key, a.email.strip(), password, results, notes)
    except KeyboardInterrupt:
        results.append((False, "test run interrupted by the user", ""))
    except Exception as ex:                                   # still write evidence, without secrets
        results.append((False, "test run stopped by an unexpected error",
                        redact(f"{type(ex).__name__}: {ex}", [password, key])[:160]))
        print(f"FAIL  test run stopped by an unexpected error   [{results[-1][2]}]")
    path, passed = write_evidence(a.org, url, results, notes, [password, key])
    print(f"\n{passed} of {len(results)} checks passed. Evidence: {os.path.abspath(path)}")
    return 0 if results and passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
