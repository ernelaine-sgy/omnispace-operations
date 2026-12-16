"""HTTPS client for one organization's 030 gateway (omnispace_sync.meta / get_page).

Signs in as the organization's sync user with the publishable key, then calls the two RPCs
through the Supabase Data API with Content-Profile: omnispace_sync. Never accepts a secret key.
"""
from __future__ import annotations

import base64
import json
import logging
import time
import urllib.error
import urllib.request
from urllib.parse import urlparse

log = logging.getLogger("omnispace_loader.gateway")


class GatewayError(Exception):
    code = "GATEWAY_ERROR"


class AuthError(GatewayError):
    code = "SIGN_IN_FAILED"


class AccessDenied(GatewayError):
    code = "ACCESS_DENIED"


class ContractRequestError(GatewayError):
    """HTTP 400 from the adapter: UNKNOWN_ENTITY, BAD_LIMIT, ..."""
    code = "REQUEST_REJECTED"


class NotImplementedEntity(GatewayError):
    code = "ENTITY_NOT_IMPLEMENTED"


class UnsafeKey(GatewayError):
    code = "UNSAFE_KEY"


class WindowExpired(GatewayError):
    """HTTP 410 WINDOW_EXPIRED: the store no longer keeps every version this window needs (RECOVERY.md section 3).
    The window must be discarded and a fresh one started from the last fully applied checkpoint."""
    code = "WINDOW_EXPIRED"


def check_publishable_key(key: str) -> None:
    """Refuse anything that is not a publishable / anon key (contract section 2)."""
    if not key:
        raise UnsafeKey("No publishable key configured.")
    if key.startswith("sb_secret_"):
        raise UnsafeKey("A secret key was supplied. OmniSpace only uses the publishable key.")
    parts = key.split(".")
    if len(parts) == 3:  # legacy JWT-style key: read its role claim
        try:
            payload = json.loads(base64.urlsafe_b64decode(parts[1] + "=" * (-len(parts[1]) % 4)))
        except Exception:
            payload = {}
        if payload.get("role") not in (None, "anon"):
            raise UnsafeKey(f"The supplied key has role {payload.get('role')!r}; only the anon/publishable key is accepted.")


class Gateway:
    def __init__(self, org: str, url: str, publishable_key: str, email: str, password: str, *,
                 allow_insecure_localhost: bool = False, timeout: float = 30.0,
                 retries: int = 3, backoff: float = 1.0):
        check_publishable_key(publishable_key)
        u = urlparse(url)
        local = u.hostname in ("localhost", "127.0.0.1", "::1")
        if u.scheme != "https" and not (allow_insecure_localhost and local and u.scheme == "http"):
            raise GatewayError(f"{org}: the project URL must use https.")
        self.org, self.base = org, url.rstrip("/")
        self._key, self._email, self._password = publishable_key, email, password
        self.timeout, self.retries, self.backoff = timeout, retries, backoff
        self._token: str | None = None
        self._token_expires = 0.0
        self.sign_ins = 0

    def __repr__(self):  # never show credentials
        return f"Gateway(org={self.org!r}, url={self.base!r})"

    # ---------------------------------------------------------------- http
    def _post(self, path: str, body: dict, headers: dict) -> tuple[int, object]:
        data = json.dumps(body).encode()
        attempt = 0
        while True:
            req = urllib.request.Request(self.base + path, data=data, method="POST",
                                         headers={"Content-Type": "application/json",
                                                  "Accept": "application/json", **headers})
            try:
                with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                    return resp.status, json.loads(resp.read() or b"null")
            except urllib.error.HTTPError as e:
                raw = e.read()
                try:
                    payload = json.loads(raw or b"null")
                except ValueError:
                    payload = {"message": raw[:200].decode(errors="replace")}
                if (e.code == 429 or (e.code >= 500 and e.code != 501)) and attempt < self.retries:
                    attempt += 1
                    time.sleep(self.backoff * 2 ** (attempt - 1))
                    continue
                return e.code, payload
            except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
                if attempt < self.retries:
                    attempt += 1
                    time.sleep(self.backoff * 2 ** (attempt - 1))
                    continue
                raise GatewayError(f"{self.org}: cannot reach the project ({e.__class__.__name__}).") from None

    # ---------------------------------------------------------------- auth
    def sign_in(self) -> None:
        status, body = self._post("/auth/v1/token?grant_type=password",
                                  {"email": self._email, "password": self._password}, {"apikey": self._key})
        if status != 200 or not isinstance(body, dict) or not body.get("access_token"):
            msg = body.get("error_description") or body.get("msg") or body.get("error") if isinstance(body, dict) else None
            raise AuthError(f"{self.org}: the sync user could not sign in (HTTP {status}{', ' + str(msg) if msg else ''}).")
        self._token = body["access_token"]
        self._token_expires = time.time() + float(body.get("expires_in") or 3600)
        self.sign_ins += 1
        log.info("%s: signed in as the sync user", self.org)

    def _rpc(self, fn: str, body: dict):
        for attempt in (1, 2):
            if self._token is None or time.time() > self._token_expires - 60:
                self.sign_in()
            status, payload = self._post(f"/rest/v1/rpc/{fn}", body, {
                "apikey": self._key, "Authorization": f"Bearer {self._token}",
                "Content-Profile": "omnispace_sync", "Accept-Profile": "omnispace_sync"})
            if status == 200:
                return payload
            message = payload.get("message") if isinstance(payload, dict) else None
            if status == 401 and attempt == 1 and "sync access denied" not in str(message):
                self._token = None  # expired or revoked session: sign in again once
                continue
            if status in (401, 403):
                raise AccessDenied(f"{self.org}: {message or 'access denied'} (HTTP {status}).")
            if status == 400:
                raise ContractRequestError(f"{self.org}: {message or 'bad request'}")
            if status == 410:
                raise WindowExpired(f"{self.org}: {message or 'WINDOW_EXPIRED'}")
            if status == 501:
                raise NotImplementedEntity(f"{self.org}: {message or 'ENTITY_NOT_IMPLEMENTED'}")
            raise GatewayError(f"{self.org}: HTTP {status} {message or ''}".strip())
        raise GatewayError(f"{self.org}: unreachable")

    def meta(self) -> dict:
        return self._rpc("meta", {})

    def get_page(self, entity: str, updated_since: str, after_key: str | None,
                 updated_until: str | None, limit: int) -> dict:
        return self._rpc("get_page", {"entity": entity, "updated_since": updated_since, "after_key": after_key,
                                      "updated_until": updated_until, "limit": limit})
