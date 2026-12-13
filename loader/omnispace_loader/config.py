"""Settings come only from environment variables. Nothing secret is ever read from or written to a file."""
from __future__ import annotations

import os
import re
from dataclasses import dataclass, field
from datetime import date


class ConfigError(Exception):
    pass


@dataclass(frozen=True)
class OrgConnection:
    org_code: str
    url: str
    publishable_key: str = field(repr=False)
    sync_email: str = field(repr=False)
    sync_password: str = field(repr=False)


@dataclass(frozen=True)
class Settings:
    warehouse_dsn: str = field(repr=False)
    orgs: tuple[str, ...]
    page_limit: int = 500
    overlap_minutes: int = 15
    initial_since: str = "2000-01-01T00:00:00.000Z"
    tolerance: str = "1.00"
    calendar_start: date = date(2020, 1, 1)
    calendar_end_days_ahead: int = 1
    allow_insecure_localhost: bool = False
    retries: int = 3
    backoff: float = 1.0


def _env(name: str, default: str | None = None, required: bool = False) -> str | None:
    v = os.environ.get(name, default)
    if required and not v:
        raise ConfigError(f"Environment variable {name} is not set.")
    return v


def load_settings() -> Settings:
    orgs = tuple(o.strip().upper() for o in (_env("OMNISPACE_ORGS", "KPOP,ZPU,PSG") or "").split(",") if o.strip())
    for o in orgs:
        if not re.fullmatch(r"[A-Z]{2,10}", o):
            raise ConfigError(f"Bad organization code in OMNISPACE_ORGS: {o!r}")
    since = _env("OMNISPACE_INITIAL_SINCE", "2000-01-01T00:00:00.000Z")
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z", since):
        raise ConfigError("OMNISPACE_INITIAL_SINCE must look like 2026-12-01T00:00:00.000Z")
    limit = int(_env("OMNISPACE_PAGE_LIMIT", "500"))
    if not 1 <= limit <= 1000:
        raise ConfigError("OMNISPACE_PAGE_LIMIT must be 1 to 1000")
    return Settings(
        warehouse_dsn=_env("OMNISPACE_WAREHOUSE_DSN", required=True),
        orgs=orgs,
        page_limit=limit,
        overlap_minutes=int(_env("OMNISPACE_OVERLAP_MINUTES", "15")),
        initial_since=since,
        tolerance=_env("OMNISPACE_RECON_TOLERANCE", "1.00"),
        calendar_start=date.fromisoformat(_env("OMNISPACE_CALENDAR_START", "2020-01-01")),
        calendar_end_days_ahead=int(_env("OMNISPACE_CALENDAR_DAYS_AHEAD", "1")),
        allow_insecure_localhost=_env("OMNISPACE_ALLOW_INSECURE_LOCALHOST", "0") == "1",
        retries=int(_env("OMNISPACE_HTTP_RETRIES", "3")),
        backoff=float(_env("OMNISPACE_HTTP_BACKOFF", "1.0")),
    )


def load_org(org: str) -> OrgConnection:
    p = f"OMNISPACE_{org}_"
    return OrgConnection(
        org_code=org,
        url=_env(p + "URL", required=True),
        publishable_key=_env(p + "PUBLISHABLE_KEY", required=True),
        sync_email=_env(p + "SYNC_EMAIL", required=True),
        sync_password=_env(p + "SYNC_PASSWORD", required=True),
    )
