#!/usr/bin/env python3
"""
OmniSpace real-token authentication / RLS test (Milestones 2 and 3).

Runs on YOUR computer against the real Supabase project, through the real Auth server and the real Data API,
with real JWTs. It uses ONLY:
    SUPABASE_URL              e.g. https://<project-ref>.supabase.co
    SUPABASE_PUBLISHABLE_KEY  the publishable (sb_publishable_...) or legacy anon key
It never reads, asks for, or accepts a service-role / secret key; it refuses to run if given one.

Why there is an owner step: by design there is NO API path that can make an account active or a Super Admin
(that is exactly what this test proves). So the three temporary accounts are created and given their roles by
SQL that YOU paste into the Supabase SQL Editor (it runs as the database owner). The script generates that SQL;
it contains only a bcrypt hash, never the password. Deleting accounts likewise needs the owner, so cleanup is a
second SQL file. No e-mails are sent (accounts are created already confirmed), so no SMTP or rate limits apply.

Usage:
    pip install bcrypt                          # only needed for 'prepare'
    export SUPABASE_URL=...  SUPABASE_PUBLISHABLE_KEY=...
    python3 scripts/real_token_test.py prepare  # writes .omnispace-rt/setup_<run>.sql  -> paste into SQL Editor
    python3 scripts/real_token_test.py run      # the test; writes docs/evidence/real_token_<date>_<run>.md
    python3 scripts/real_token_test.py teardown # writes .omnispace-rt/teardown_<run>.sql -> paste into SQL Editor

Exit code 0 only when every check passed.
"""
import base64, datetime, hashlib, hmac, json, os, re, secrets, socket, struct, sys, time, urllib.error, urllib.request
from http.client import HTTPException   # imported by name: this script's own http() helper shadows the module name

STATE_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".omnispace-rt")
STATE_FILE = os.path.join(STATE_DIR, "state.json")
EVIDENCE_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "evidence")
DEFAULT_DOMAIN = "omnispace-rt.invalid"   # reserved TLD: can never receive mail
# Every value that is written into generated SQL must match one of these, so nothing can break out of a string literal
# or widen a LIKE pattern (no quotes, backslashes, spaces, '%' or '_' can pass).
DOMAIN_RE = re.compile(r"^(?=.{4,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$")
RUN_RE = re.compile(r"^[0-9a-f]{8}$")
BCRYPT_RE = re.compile(r"^\$2a\$[0-9]{2}\$[./A-Za-z0-9]{53}$")


def valid_domain(domain):
    d = (domain or "").strip().lower()
    if not DOMAIN_RE.fullmatch(d):
        sys.exit(f"REFUSED: '{domain}' is not a plain host name (letters, digits, hyphens and dots only, e.g. "
                 f"{DEFAULT_DOMAIN}). Nothing was written.")
    return d


def validate_state(st):
    """The state file is on disk and could be edited; check it before any of it reaches SQL."""
    if not isinstance(st, dict) or not RUN_RE.fullmatch(str(st.get("run", ""))):
        sys.exit("REFUSED: the saved run id is not 8 lowercase hex characters. Delete .omnispace-rt/ and run 'prepare' again.")
    if not DOMAIN_RE.fullmatch(str(st.get("domain", ""))):
        sys.exit("REFUSED: the saved e-mail domain is not a plain host name. Delete .omnispace-rt/ and run 'prepare' again.")
    return st
KINDS = ("pending", "exec", "admin")
TIMEOUT_SECONDS = 30


# ---------------------------------------------------------------- config and safety
def config():
    url = os.environ.get("SUPABASE_URL", "").rstrip("/")
    key = os.environ.get("SUPABASE_PUBLISHABLE_KEY") or os.environ.get("SUPABASE_ANON_KEY", "")
    if not url.startswith("https://") or not key:
        sys.exit("Set SUPABASE_URL (https://...) and SUPABASE_PUBLISHABLE_KEY (publishable or anon key).")
    if key.startswith("sb_secret_"):
        sys.exit("REFUSED: that is a secret key. Use the publishable key. Never share the secret key.")
    claims = jwt_claims(key)
    if claims and claims.get("role") not in (None, "anon"):
        sys.exit(f"REFUSED: that key has role '{claims.get('role')}'. Only the publishable/anon key is allowed.")
    return url, key


def jwt_claims(token):
    """Reads (does not verify) a JWT payload. The server verifies; this only lets the test inspect claims."""
    try:
        part = token.split(".")[1]
        return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    except Exception:
        return None


def forge(token, **changes):
    """Same header and signature, edited payload: a forged token the server must reject."""
    h, p, s = token.split(".")
    claims = jwt_claims(token); claims.update(changes)
    p2 = base64.urlsafe_b64encode(json.dumps(claims, separators=(",", ":")).encode()).decode().rstrip("=")
    return f"{h}.{p2}.{s}"


def load_state():
    if not os.path.exists(STATE_FILE):
        sys.exit("No prepared run. Run 'prepare' first.")
    with open(STATE_FILE) as f:
        try:
            return validate_state(json.load(f))
        except ValueError:
            sys.exit("REFUSED: .omnispace-rt/state.json is not valid JSON. Delete .omnispace-rt/ and run 'prepare' again.")


def emails(st):
    return {k: f"rt-{st['run']}-{k}@{st['domain']}" for k in KINDS}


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
        return (self.json or {}).get("code") if isinstance(self.json, dict) else None

    @property
    def message(self):
        if isinstance(self.json, dict):
            return self.json.get("message") or self.json.get("msg") or self.json.get("error_description") or ""
        return ""

    def __repr__(self):
        return f"HTTP {self.status} {self.code or ''} {self.message[:120]}".strip()


def http(method, url, key, token=None, body=None, headers=None):
    h = {"apikey": key, "Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    elif jwt_claims(key):                 # legacy anon JWT keys are also sent as the bearer token
        h["Authorization"] = f"Bearer {key}"
    h.update(headers or {})
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SECONDS) as r:
            return Resp(r.status, r.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as e:                     # the server answered with an error status
        try:
            body_text = e.read().decode("utf-8", "replace")
        except (OSError, HTTPException):
            body_text = ""
        return Resp(e.code, body_text)
    except (urllib.error.URLError, socket.timeout, TimeoutError, ConnectionError,
            HTTPException, OSError) as e:       # no usable answer: DNS, refused, timeout, TLS, dropped
        reason = getattr(e, "reason", e)
        return Resp(0, json.dumps({"code": "NETWORK_ERROR", "message": f"{type(e).__name__}: {reason}"}))


class Api:
    def __init__(self, url, key):
        self.url, self.key = url, key

    def rpc(self, fn, args=None, token=None, schema="api"):
        return http("POST", f"{self.url}/rest/v1/rpc/{fn}", self.key, token, args or {}, {"Content-Profile": schema})

    def get(self, rel, token=None, schema="api", query="select=*"):
        return http("GET", f"{self.url}/rest/v1/{rel}?{query}", self.key, token, None, {"Accept-Profile": schema})

    def patch(self, rel, body, token=None, schema="api", query=""):
        return http("PATCH", f"{self.url}/rest/v1/{rel}?{query}", self.key, token, body, {"Content-Profile": schema})

    def post_row(self, rel, body, token=None, schema="api"):
        return http("POST", f"{self.url}/rest/v1/{rel}", self.key, token, body, {"Content-Profile": schema})

    def auth(self, method, path, body=None, token=None):
        return http(method, f"{self.url}/auth/v1/{path}", self.key, token, body)


# ---------------------------------------------------------------- TOTP (RFC 6238, stdlib only)
def totp(secret_b32, at=None, step=30, digits=6):
    key = base64.b32decode(secret_b32.upper() + "=" * (-len(secret_b32) % 8))
    counter = int((at or time.time()) // step)
    mac = hmac.new(key, struct.pack(">Q", counter), hashlib.sha1).digest()
    off = mac[-1] & 0x0F
    return str((struct.unpack(">I", mac[off:off + 4])[0] & 0x7FFFFFFF) % (10 ** digits)).zfill(digits)


# ---------------------------------------------------------------- commands
def cmd_prepare(args):
    try:
        import bcrypt
    except ImportError:
        sys.exit("Install bcrypt first: pip install bcrypt")
    domain = DEFAULT_DOMAIN
    if "--email-domain" in args:
        i = args.index("--email-domain")
        if i + 1 >= len(args):
            sys.exit("--email-domain needs a value, e.g. --email-domain omnispace-rt.invalid")
        domain = args[i + 1]
    domain = valid_domain(domain)          # validated BEFORE anything is written to disk
    os.makedirs(STATE_DIR, exist_ok=True)
    if os.path.exists(STATE_FILE):
        sys.exit(f"A run is already prepared ({STATE_FILE}). Run 'teardown' for it first.")
    st = {"run": secrets.token_hex(4), "domain": domain, "password": secrets.token_urlsafe(24),
          "prepared_at": datetime.datetime.now(datetime.timezone.utc).isoformat()}
    # Supabase Auth writes $2a$ bcrypt hashes; $2b$ is the same algorithm, so emit the form Auth itself produces.
    pw_hash = bcrypt.hashpw(st["password"].encode(), bcrypt.gensalt(rounds=10)).decode().replace("$2b$", "$2a$", 1)
    if not BCRYPT_RE.fullmatch(pw_hash):
        sys.exit("Unexpected bcrypt hash format; nothing was written.")
    validate_state(st)
    with open(STATE_FILE, "w") as f:
        json.dump(st, f)
    os.chmod(STATE_FILE, 0o600)
    e = emails(st)
    sql = f"""-- OmniSpace real-token test SETUP, run {st['run']}. Paste into the Supabase SQL Editor (runs as the database owner).
-- Creates 3 TEMPORARY, already-confirmed accounts (no e-mail is sent) and gives them their test roles:
--   {e['pending']}  -> inactive Executive (the default for every new account)
--   {e['exec']}     -> active Executive
--   {e['admin']}    -> active Super Admin (temporary; while it exists, app.bootstrap_super_admin() will refuse to run)
-- Contains a bcrypt hash only, never the password. Remove the accounts afterwards with the teardown file.
do $$
declare v_run text := '{st['run']}'; v_hash text := '{pw_hash}'; v_kind text; v_email text; v_id uuid;
begin
  if exists (select 1 from auth.users where email like 'rt-' || v_run || '-%') then
    raise exception 'run % is already set up', v_run;
  end if;
  foreach v_kind in array array['pending','exec','admin'] loop
    v_id := gen_random_uuid();
    v_email := 'rt-' || v_run || '-' || v_kind || '@{domain}';
    insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                            raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                            confirmation_token, recovery_token, email_change_token_new, email_change,
                            email_change_token_current, phone_change, phone_change_token, reauthentication_token,
                            is_sso_user, is_anonymous)
    values ('00000000-0000-0000-0000-000000000000', v_id, 'authenticated', 'authenticated', v_email, v_hash, now(),
            '{{"provider":"email","providers":["email"]}}', '{{"omnispace_real_token_test":true}}', now(), now(),
            '', '', '', '', '', '', '', '', false, false);
    insert into auth.identities (id, user_id, provider_id, provider, identity_data, created_at, updated_at)
    values (gen_random_uuid(), v_id, v_id::text, 'email',
            jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true, 'phone_verified', false), now(), now());
  end loop;
  -- The signup trigger has already created inactive Executive profiles. Only the owner can change that:
  update app.profiles p set is_active = true
    from auth.users u where u.id = p.id and u.email = 'rt-' || v_run || '-exec@{domain}';
  update app.profiles p set is_active = true, role = 'super_admin'
    from auth.users u where u.id = p.id and u.email = 'rt-' || v_run || '-admin@{domain}';
  perform audit.write_event('test.real_token.setup', 'auth.users', v_run, null, 'success',
                            '{{"accounts":3,"temporary":true}}'::jsonb, 'system');
end $$;
select u.email, p.role, p.is_active from auth.users u join app.profiles p on p.id = u.id
 where u.email like 'rt-{st['run']}-%' order by u.email;
"""
    path = os.path.join(STATE_DIR, f"setup_{st['run']}.sql")
    with open(path, "w") as f:
        f.write(sql)
    print(f"Run {st['run']} prepared.\n1. Open Supabase -> SQL Editor, paste the contents of:\n   {os.path.abspath(path)}\n"
          f"   and run it. It should list 3 accounts.\n2. Then: python3 scripts/real_token_test.py run")


def cmd_teardown(args):
    st = load_state()
    sql = f"""-- OmniSpace real-token test TEARDOWN, run {st['run']}. Paste into the Supabase SQL Editor.
-- Deletes the 3 temporary accounts. Their profiles, identities, sessions and MFA factors are removed by cascade.
-- Audit events written during the test stay (the audit log is append-only by design); they are tagged with the run.
do $$
declare n int;
begin
  delete from auth.users where email like 'rt-{st['run']}-%@{st['domain']}';
  get diagnostics n = row_count;
  perform audit.write_event('test.real_token.teardown', 'auth.users', '{st['run']}', null, 'success',
                            jsonb_build_object('deleted', n), 'system');
end $$;
select (select count(*) from auth.users where email like 'rt-%@{st['domain']}') as remaining_test_accounts,
       (select count(*) from app.profiles p where not exists (select 1 from auth.users u where u.id = p.id)) as orphan_profiles;
"""
    path = os.path.join(STATE_DIR, f"teardown_{st['run']}.sql")
    with open(path, "w") as f:
        f.write(sql)
    os.remove(STATE_FILE)   # the password is gone from this computer now
    print(f"Paste into the SQL Editor and run:\n   {os.path.abspath(path)}\n"
          f"Expect remaining_test_accounts = 0 and orphan_profiles = 0. The local password has been deleted.")


def redact(text, password):
    """Never let a token or the test password reach the console or the evidence file."""
    text = re.sub(r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*", "<jwt redacted>", str(text))
    return text.replace(password, "<password redacted>") if password else text


def cmd_run(args):
    url, key = config()
    st = load_state()
    results = []
    try:
        run_checks(url, key, st, results)
    except KeyboardInterrupt:
        results.append((False, "test run interrupted by the user", ""))
        print("\nInterrupted.")
    except Exception as ex:                                  # any other failure still produces an evidence file
        detail = redact(f"{type(ex).__name__}: {ex}", st.get("password"))[:160]
        results.append((False, "test run stopped by an unexpected error", detail))
        print(f"FAIL  test run stopped by an unexpected error   [{detail}]")
    finish(st, url, results)


def run_checks(url, key, st, results):
    api, e = Api(url, key), emails(st)

    def check(name, cond, got=""):
        got = redact(got, st.get("password"))[:160]
        results.append((bool(cond), name, got))
        print(("PASS  " if cond else "FAIL  ") + name + ("" if cond else f"   [{got}]"))
        return bool(cond)

    def denied(r, code=None, message=None):
        return r.status in (401, 403) and (code is None or r.code == code) and (message is None or r.message == message)

    print(f"== OmniSpace real-token test, run {st['run']}, project {url}")

    # 0. Can this computer reach the project at all?
    r = api.auth("GET", "health")
    if not check("Supabase project is reachable from this computer", r.status != 0, r):
        print("\nCould not reach the project (see the error above). Check SUPABASE_URL, your internet connection,\n"
              "VPN/firewall, and that the project is not paused. Nothing else was tested.")
        return

    # 1. Data API exposure: verified with real requests, not the repo config
    r = api.rpc("whoami")
    exposed = r.code != "PGRST106"
    check("api schema is exposed through the Data API (no PGRST106)", exposed, r)
    if not exposed:
        print("\nThe api schema is NOT exposed. In Supabase: Project Settings -> Data API -> Exposed schemas, add 'api',\n"
              "save, then run this again. (Remaining API checks skipped; this run counts as failed.)")
    hint = ""
    for internal in ("app", "org", "integration", "audit", "core", "reporting"):
        r2 = api.get("anything", schema=internal)
        if not hint and isinstance(r2.json, dict):
            hint = r2.json.get("hint") or ""
        check(f"internal schema '{internal}' is NOT exposed", r2.status == 406 and r2.code == "PGRST106", r2)
    if hint:
        print(f"      exposed schemas reported by the Data API: {hint}")
    if exposed:
        check("anonymous call to api.whoami is refused", denied(r, "42501"), r)
        check("anonymous read of api.v_organizations is refused", denied(api.get("v_organizations"), "42501"),
              api.get("v_organizations"))

    # 2. Real sign-in through Supabase Auth
    tok, uid = {}, {}
    for k in KINDS:
        r = api.auth("POST", "token?grant_type=password", {"email": e[k], "password": st["password"]})
        ok = r.status == 200 and "access_token" in (r.json or {})
        check(f"{k}: real password sign-in returns a JWT", ok, r)
        if ok:
            tok[k] = r.json["access_token"]; c = jwt_claims(tok[k]); uid[k] = c.get("sub")
            check(f"{k}: JWT claims role=authenticated, aal=aal1", c.get("role") == "authenticated" and c.get("aal") == "aal1", c)
    r = api.auth("POST", "token?grant_type=password", {"email": e["exec"], "password": st["password"] + "x"})
    check("wrong password is refused by Supabase Auth", r.status == 400 and "access_token" not in (r.json or {}), r)
    if len(tok) < 3 or not exposed:
        return

    # 3. Pending (inactive) user
    r = api.rpc("whoami", token=tok["pending"])
    check("pending: whoami says inactive", r.status == 200 and r.json.get("is_active") is False, r.json)
    check("pending: sees no organizations", api.get("v_organizations", tok["pending"]).json == [])
    check("pending: sees no sync batches", api.get("v_sync_batches", tok["pending"]).json == [])
    check("pending: cannot list users", denied(api.rpc("list_users", token=tok["pending"]), "PT403", "FORBIDDEN"))

    # 4. Active Executive
    r = api.rpc("whoami", token=tok["exec"])
    check("exec: whoami says active Executive", r.json.get("role") == "executive" and r.json.get("is_active") is True, r.json)
    orgs = api.get("v_organizations", tok["exec"]).json or []
    check("exec: sees 3 organizations incl. ZPU as pending",
          len(orgs) == 3 and any(o["org_code"] == "ZPU_PENDING" and o["registry_status"] == "pending" for o in orgs), orgs)
    conns = api.get("v_org_connections", tok["exec"]).json or []
    check("exec: sees 2 connections, none exposing endpoint or secret reference",
          len(conns) == 2 and not any(("endpoint" in c or "vault_secret_id" in c) for c in conns), conns)
    check("exec: sees the 2 source systems", len(api.get("v_source_systems", tok["exec"]).json or []) == 2)
    check("exec: sees no operational sync log", api.get("v_sync_log", tok["exec"]).json == [])
    check("exec: sees no quarantined records", api.get("v_quarantine", tok["exec"]).json == [])
    check("exec: sees no activity log (Super Admin only)", api.get("v_audit_log", tok["exec"]).json == [])
    check("exec: can list users", api.rpc("list_users", token=tok["exec"]).status == 200)
    check("exec: cannot activate a user", denied(api.rpc("admin_set_user_active", {"p_user": uid["pending"], "p_active": True}, tok["exec"]), "PT403", "FORBIDDEN"))
    check("exec: cannot review quarantine", denied(api.rpc("admin_review_quarantine", {"p_quarantine_id": 1, "p_action": "request_replay"}, tok["exec"]), "PT403", "FORBIDDEN"))
    r = api.rpc("update_my_preferences", {"p_theme": "dark"}, tok["exec"])
    check("exec: can change own preferences", r.status in (200, 204), r)
    r = api.patch("v_organizations", {"org_name": "hacked"}, tok["exec"], query="org_key=gt.0")
    check("exec: cannot update organizations through the API", denied(r), r)
    r = api.post_row("v_audit_log", {"action": "forged"}, tok["exec"])
    check("exec: cannot write to the audit log through the API", denied(r), r)
    r = api.auth("PUT", "user", {"data": {"role": "super_admin", "is_active": True}}, tok["exec"])
    check("exec: may edit own user_metadata (Supabase allows it) ...", r.status == 200, r)
    r = api.rpc("whoami", token=tok["exec"])
    check("... but is still an Executive: role comes from profiles, not metadata", r.json.get("role") == "executive", r.json)
    r = api.rpc("whoami", token=forge(tok["exec"], aal="aal2", role="service_role"))
    check("a forged (edited) JWT is rejected by the Data API", r.status == 401, r)

    # 5. Super Admin without MFA
    r = api.rpc("whoami", token=tok["admin"])
    check("admin: whoami says Super Admin at aal1", r.json.get("role") == "super_admin" and r.json.get("aal") == "aal1", r.json)
    check("admin aal1: admin action refused with MFA_REQUIRED",
          denied(api.rpc("admin_set_user_active", {"p_user": uid["pending"], "p_active": True}, tok["admin"]), "PT403", "MFA_REQUIRED"))
    r = api.rpc("admin_set_user_active", {"p_user": uid["pending"], "p_active": True}, forge(tok["admin"], aal="aal2"))
    check("admin: a JWT edited to claim aal2 is rejected", r.status == 401, r)
    check("admin aal1: can read the sync log (read access needs no MFA)", api.get("v_sync_log", tok["admin"]).status == 200)

    # M7 Data Integration overview (migration 30). Until migration 30 is applied (D26) PostgREST answers 404 PGRST202:
    # the three checks are then reported as skipped, not passed.
    r = api.rpc("admin_connection_overview", token=tok["admin"])
    if r.status == 404:
        print("SKIP  M7 Data Integration overview not installed yet (migration 30, D26): 3 checks not run")
    else:
        ov = r.json if isinstance(r.json, list) else []
        flat = json.dumps(ov)
        check("admin aal1: Data Integration overview readable without MFA, all 3 organizations", r.status == 200 and len(ov) == 3, r)
        check("overview exposes no Vault id, password or full publishable key",
              "vault_secret_id" not in flat and "password\"" not in flat.replace("password_stored", "")
              and not re.search(r"sb_publishable_[A-Za-z0-9_-]{20,}", flat), flat[:160])
        check("exec: Data Integration overview refused (FORBIDDEN)", denied(api.rpc("admin_connection_overview", token=tok["exec"]), "PT403", "FORBIDDEN"))

    # 6. Real TOTP enrolment and verification
    r = api.auth("POST", "factors", {"factor_type": "totp", "friendly_name": f"rt-{st['run']}"}, tok["admin"])
    if not check("admin: TOTP factor enrolment", r.status == 200 and (r.json or {}).get("totp", {}).get("secret"), r):
        return
    fid, secret = r.json["id"], r.json["totp"]["secret"]
    ch = api.auth("POST", f"factors/{fid}/challenge", {}, tok["admin"])
    check("admin: TOTP challenge issued", ch.status == 200 and "id" in (ch.json or {}), ch)
    bad = str((int(totp(secret)) + 1) % 1000000).zfill(6)
    r = api.auth("POST", f"factors/{fid}/verify", {"challenge_id": ch.json["id"], "code": bad}, tok["admin"])
    check("admin: wrong TOTP code is refused", r.status >= 400 and "access_token" not in (r.json or {}), r)
    ch = api.auth("POST", f"factors/{fid}/challenge", {}, tok["admin"])
    r = api.auth("POST", f"factors/{fid}/verify", {"challenge_id": ch.json["id"], "code": totp(secret)}, tok["admin"])
    ok = r.status == 200 and "access_token" in (r.json or {})
    check("admin: correct TOTP code returns a new JWT", ok, r)
    if not ok:
        return
    admin2, refresh2 = r.json["access_token"], r.json.get("refresh_token")
    c = jwt_claims(admin2)
    check("admin: new JWT is aal2 with totp in amr",
          c.get("aal") == "aal2" and any((m.get("method") if isinstance(m, dict) else m) == "totp" for m in c.get("amr", [])), c)

    # 7. Super Admin with MFA
    r = api.rpc("admin_set_user_active", {"p_user": uid["pending"], "p_active": True}, admin2)
    check("admin aal2: activates the pending user", r.status in (200, 204), r)
    r = api.rpc("whoami", token=tok["pending"])
    check("activation takes effect immediately, on the user's existing token", r.json.get("is_active") is True, r.json)
    check("... who can now see the organizations", len(api.get("v_organizations", tok["pending"]).json or []) == 3)
    check("admin aal2: cannot deactivate self", denied(api.rpc("admin_set_user_active", {"p_user": uid["admin"], "p_active": False}, admin2), "PT403", "CANNOT_MODIFY_SELF"))
    r = api.rpc("admin_set_user_role", {"p_user": uid["exec"], "p_role": "owner"}, admin2)
    check("admin aal2: unknown role refused", r.status == 400 and r.message == "INVALID_ROLE", r)
    r = api.rpc("admin_update_setting", {"p_key": "sync_interval_minutes", "p_value": 4}, admin2)
    check("admin aal2: invalid setting value refused (nothing changed)", r.status == 400 and r.message == "INVALID_SETTING", r)
    r = api.rpc("admin_review_quarantine", {"p_quarantine_id": -1, "p_action": "request_replay"}, admin2)
    check("admin aal2: unknown quarantine record -> 404", r.status == 404 and r.message == "QUARANTINE_NOT_FOUND", r)
    r = api.rpc("admin_set_user_active", {"p_user": uid["exec"], "p_active": False}, admin2)
    check("admin aal2: deactivates the Executive", r.status in (200, 204), r)
    check("deactivation is immediate: the Executive's still-valid token now sees nothing",
          api.get("v_organizations", tok["exec"]).json == [] and api.rpc("whoami", token=tok["exec"]).json.get("is_active") is False)
    log = api.get("v_audit_log", admin2, query=f"select=action,actor_id,entity_id&entity_id=in.({uid['pending']},{uid['exec']})").json or []
    check("both changes are in the audit log, attributed to the admin",
          {a["action"] for a in log if a["actor_id"] == uid["admin"]} >= {"user.activated", "user.deactivated"}, log)

    # 8. Sign-out revokes the refresh token
    r = api.auth("POST", "logout", None, admin2)
    check("admin: sign-out accepted", r.status in (200, 204), r)
    r = api.auth("POST", "token?grant_type=refresh_token", {"refresh_token": refresh2})
    check("after sign-out the refresh token no longer works", r.status >= 400 and "access_token" not in (r.json or {}), r)
    return


def finish(st, url, results):
    passed = sum(1 for ok, _, _ in results if ok); failed = len(results) - passed
    when = datetime.datetime.now(datetime.timezone.utc)
    ref = url.split("//")[1].split(".")[0]
    lines = [f"# Real-token test, run {st['run']}", "",
             f"- When (UTC): {when.isoformat(timespec='seconds')}", f"- Project: {ref}",
             "- Method: real Supabase Auth sign-in, real TOTP, real Data API requests with the publishable key only",
             f"- Result: **{passed} passed, {failed} failed**", "", "| Result | Check | Detail on failure |", "|---|---|---|"]
    for ok, name, got in results:
        lines.append(f"| {'PASS' if ok else 'FAIL'} | {name} | {'' if ok else got.replace('|', '/')} |")
    lines += ["", "No tokens, passwords or keys are recorded in this file."]
    os.makedirs(EVIDENCE_DIR, exist_ok=True)
    path = os.path.join(EVIDENCE_DIR, f"real_token_{when:%Y%m%d}_{st['run']}.md")
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")
    print(f"\n{passed} passed, {failed} failed. Evidence: {os.path.abspath(path)}")
    print("Next: python3 scripts/real_token_test.py teardown   (then run the SQL it writes)")
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    cmds = {"prepare": cmd_prepare, "run": cmd_run, "teardown": cmd_teardown}
    if len(sys.argv) < 2 or sys.argv[1] not in cmds:
        sys.exit(__doc__)
    cmds[sys.argv[1]](sys.argv[2:])
