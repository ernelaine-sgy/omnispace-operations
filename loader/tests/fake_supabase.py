"""TEST ONLY: a local stand-in for one organization's Supabase Auth + Data API, on 127.0.0.1.

It speaks the same HTTP the loader uses against a real project:
  POST /auth/v1/token?grant_type=password   (header apikey)          -> access_token
  POST /rest/v1/rpc/meta | /rest/v1/rpc/get_page  (Content-Profile: omnispace_sync, Bearer token)
Errors follow PostgREST's mapping: SQLSTATE PT400 -> HTTP 400, PT410 -> 410, PT501 -> 501, 42501 -> 403, expired token -> 401.

Two backends:
  PgBackend   calls the store's real 030 gateway in a local PostgreSQL, as role authenticated with the
              sync user's id in request.jwt.claims (exactly what PostgREST does).
  RefBackend  serves in-memory records with the contract's own reference paging function serve(),
              plus switches to inject faults (bad pages, 501, wrong meta).
"""
from __future__ import annotations

import json
import secrets
import threading
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import psycopg


def _iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"


class RpcError(Exception):
    def __init__(self, status, code, message):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


class PgBackend:
    def __init__(self, dsn):
        self.dsn = dsn

    def call(self, uid, fn, body):
        claims = json.dumps({"sub": uid, "role": "authenticated"})
        try:
            with psycopg.connect(self.dsn, autocommit=False) as c, c.cursor() as cur:
                cur.execute("select set_config('request.jwt.claims', %s, true)", (claims,))
                cur.execute("set local role authenticated")
                if fn == "meta":
                    cur.execute("select omnispace_sync.meta()")
                else:
                    cur.execute('select omnispace_sync.get_page(entity => %s, updated_since => %s, after_key => %s,'
                                ' updated_until => %s, "limit" => %s)',
                                (body.get("entity"), body.get("updated_since"), body.get("after_key"),
                                 body.get("updated_until"), body.get("limit", 500)))
                out = cur.fetchone()[0]
                c.rollback()
                return out
        except psycopg.Error as e:
            st = e.sqlstate or ""
            msg = e.diag.message_primary or str(e)
            if st.startswith("PT"):
                raise RpcError(int(st[2:]), st, msg)
            if st == "42501":
                raise RpcError(403, st, msg)
            raise RpcError(500, st, msg)


class RefBackend:
    """Contract reference server over a list of records, with fault switches for tests."""

    def __init__(self, TC, meta, rows_by_entity):
        self.TC, self.meta_doc, self.rows = TC, meta, rows_by_entity
        self.not_implemented: set[str] = set()
        self.expire_when = None     # fn(entity, body) -> True to answer 410 WINDOW_EXPIRED (PT410), as 020 v3.3 does
        self.mutate = None          # fn(entity, env) -> env, applied to every page
        self.lock = threading.Lock()

    def call(self, uid, fn, body):
        with self.lock:
            if fn == "meta":
                return json.loads(json.dumps(self.meta_doc))
            e = body.get("entity")
            if e in self.not_implemented:
                raise RpcError(501, "PT501", "ENTITY_NOT_IMPLEMENTED")
            if self.expire_when and self.expire_when(e, body):
                raise RpcError(410, "PT410", "WINDOW_EXPIRED")
            if e not in self.TC.KEY:
                raise RpcError(400, "PT400", "UNKNOWN_ENTITY")
            limit = body.get("limit", 500)
            if not isinstance(limit, int) or not 1 <= limit <= 1000:
                raise RpcError(400, "PT400", "BAD_LIMIT")
            until = body.get("updated_until") or _iso(datetime.now(timezone.utc) - timedelta(seconds=60))
            env = self.TC.serve(json.loads(json.dumps(self.rows.get(e, []))), e, body["updated_since"],
                                body.get("after_key"), until, limit)
            env["generated_at"] = _iso(datetime.now(timezone.utc))
            if self.mutate:
                env = self.mutate(e, env)
            return env


class FakeProject:
    def __init__(self, backend, publishable_key, users: dict[str, tuple[str, str]], token_ttl=3600):
        self.backend, self.key, self.users, self.ttl = backend, publishable_key, users, token_ttl
        self.tokens: dict[str, tuple[str, datetime]] = {}
        self.calls: list[tuple[str, dict]] = []
        self.sign_ins = 0
        self.fail_next: list[int] = []     # HTTP statuses to return before serving (e.g. 503)
        project = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _send(self, status, obj):
                b = json.dumps(obj).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(b)))
                self.end_headers()
                self.wfile.write(b)

            def do_POST(self):
                n = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(n) or b"{}")
                u = urlparse(self.path)
                if project.fail_next:
                    return self._send(project.fail_next.pop(0), {"message": "injected failure"})
                if self.headers.get("apikey") != project.key:
                    return self._send(401, {"message": "Invalid API key"})
                if u.path == "/auth/v1/token" and parse_qs(u.query).get("grant_type") == ["password"]:
                    user = project.users.get(body.get("email"))
                    if not user or user[0] != body.get("password"):
                        return self._send(400, {"error": "invalid_grant",
                                                "error_description": "Invalid login credentials"})
                    tok = secrets.token_urlsafe(24)
                    project.tokens[tok] = (user[1], datetime.now(timezone.utc) + timedelta(seconds=project.ttl))
                    project.sign_ins += 1
                    return self._send(200, {"access_token": tok, "token_type": "bearer",
                                            "expires_in": project.ttl, "refresh_token": "unused"})
                if u.path.startswith("/rest/v1/rpc/"):
                    fn = u.path.rsplit("/", 1)[1]
                    if self.headers.get("Content-Profile") != "omnispace_sync":
                        return self._send(406, {"code": "PGRST106", "message": "schema must be omnispace_sync"})
                    auth = self.headers.get("Authorization", "")
                    tok = auth[7:] if auth.startswith("Bearer ") else None
                    entry = project.tokens.get(tok)
                    if entry is None or entry[1] < datetime.now(timezone.utc):
                        return self._send(401, {"code": "PGRST301", "message": "JWT expired"})
                    if fn not in ("meta", "get_page"):
                        return self._send(404, {"code": "PGRST202", "message": "function not found"})
                    project.calls.append((fn, body))
                    try:
                        return self._send(200, project.backend.call(entry[0], fn, body))
                    except RpcError as e:
                        return self._send(e.status, {"code": e.code, "message": e.message, "details": None,
                                                     "hint": None})
                return self._send(404, {"message": "not found"})

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def expire_tokens(self):
        self.tokens.clear()

    def close(self):
        self.server.shutdown()
