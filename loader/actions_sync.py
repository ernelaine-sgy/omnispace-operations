#!/usr/bin/env python3
"""Run the warehouse loader from GitHub Actions without leaking anything into the job log.

  python3 loader/actions_sync.py sync     # incremental sync of every org in OMNISPACE_ORGS (the hourly run)
  python3 loader/actions_sync.py check    # read-only: sign in, meta and one page per entity; loads nothing
  python3 loader/actions_sync.py replay   # read again from OMNISPACE_REPLAY_SINCE for the orgs in
                                          # OMNISPACE_REPLAY_ORGS (history that a first load skipped);
                                          # the hourly watermark is not moved

Why a wrapper:
  * Missing secrets are listed by NAME before anything starts, so a run with a secret not yet added fails
    with one clear line instead of a stack trace.
  * In a public repository anyone can read the job log. By default this prints only each organization's run
    status and each entity's batch status: no row counts, sales figures, dates, record contents, hostnames or
    connection strings. Set OMNISPACE_FULL_LOGS=true (the workflow only allows it in a private repository) to
    see the loader's full output, with every secret value still masked.
  * Exit code: 0 ok, 1 failed. A run that loaded but needs a look (reconciliation difference or quarantined
    records, the loader's exit code 2) is reported as a warning and exits 0, so a known difference does not
    turn every hourly run red. Set OMNISPACE_ATTENTION_FAILS=true to make it fail instead.

  * Before a sync it checks the warehouse database size and loads nothing once it reaches OMNISPACE_MAX_DB_MB
    (default 400), so part of the free plan's 500 MB always stays free.
  * Spaces and line breaks around every OMNISPACE_ value are trimmed (pasted secrets often end with one), and a
    failed warehouse connection is explained with a fixed sentence naming the likely cause.

Nothing here reads or writes a file other than $GITHUB_STEP_SUMMARY.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ORG_RE = re.compile(r"[A-Z]{2,10}")
PER_ORG = ("URL", "PUBLISHABLE_KEY", "SYNC_EMAIL", "SYNC_PASSWORD")
SECRET_NAMES = ("OMNISPACE_WAREHOUSE_DSN",)
TIMEOUT_S = int(os.environ.get("OMNISPACE_RUN_TIMEOUT_S", "2400"))

HINTS = {
    "OperationalError": "Could not connect to the warehouse. Check the OMNISPACE_WAREHOUSE_DSN secret: on GitHub's "
                        "runners use Supabase's Session pooler connection string (port 5432), not the direct one.",
    "SIGN_IN_FAILED": "The sync user could not sign in: check the org's URL, PUBLISHABLE_KEY, SYNC_EMAIL and "
                      "SYNC_PASSWORD secrets.",
    "ACCESS_DENIED": "The store refused the sync user: it is not in the store's OmniSpace allow-list.",
    "WINDOW_EXPIRED": "A read window was older than the store keeps; it was discarded and not used as a checkpoint.",
    "INVALID_SCHEMA": "The store's Data API does not expose the omnispace_sync schema. In the store's Supabase project, "
                      "add omnispace_sync under Project Settings > Data API > Exposed schemas (the gateway script "
                      "must be installed there too), then run the sync again.",
}
SINCE_RE = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z")


# Known causes of a failed warehouse connection. Matched against the loader's hidden output; only the fixed
# sentence on the right is printed, never the matched text.
DB_CAUSES = [
    (re.compile(r"password authentication failed", re.I),
     "The database password in OMNISPACE_WAREHOUSE_DSN was refused. Check that [YOUR-PASSWORD] was replaced with "
     "the database password, without the square brackets."),
    (re.compile(r"Tenant or user not found", re.I),
     "The pooler did not recognise the user name. In the Session pooler string it is postgres.<project id>."),
    (re.compile(r"Network is unreachable|No route to host|Cannot assign requested address", re.I),
     "The warehouse address can only be reached over IPv6, which means the direct connection string was used. "
     "Use the Session pooler string instead."),
    (re.compile(r"could not translate host name|Name or service not known|nodename nor servname", re.I),
     "The host name in OMNISPACE_WAREHOUSE_DSN could not be found. Check for a typo, and if the password has "
     "characters such as @ # / ? or %, they break the address: reset the password to letters and digits only."),
    (re.compile(r"timeout expired|timed out", re.I),
     "The connection to the warehouse timed out. Check the host and port (Session pooler uses port 5432)."),
    (re.compile(r"Connection refused", re.I),
     "The warehouse refused the connection. Check the host and port (Session pooler uses port 5432)."),
    (re.compile(r"invalid dsn|invalid connection option|missing \"=\"|invalid URI", re.I),
     "OMNISPACE_WAREHOUSE_DSN is not a valid connection string. Paste the Session pooler string as it is, starting "
     "with postgresql://, with only the password changed."),
    (re.compile(r"SSL", re.I),
     "The secure connection to the warehouse failed. Paste the Session pooler string again as Supabase shows it."),
]


def db_cause(output: str) -> str | None:
    for rx, sentence in DB_CAUSES:
        if rx.search(output):
            return sentence
    return None


def clean_env(environ) -> dict:
    """Copy of the environment with spaces and line breaks trimmed from every OMNISPACE_ setting. A value pasted
    into a GitHub secret often ends with a line break, which would break a URL or a connection string."""
    return {k: (v.strip() if k.startswith("OMNISPACE_") else v) for k, v in environ.items()}


def orgs_from_env(env) -> list[str]:
    return [o.strip().upper() for o in (env.get("OMNISPACE_ORGS") or "").split(",") if o.strip()]


def replay_args(env) -> tuple[list[str] | None, str | None]:
    """Loader arguments for `replay`, or a fixed sentence saying what is wrong. Only organizations that are also in
    OMNISPACE_ORGS can be read again, because only those have their connection secrets checked."""
    orgs = [o.strip().upper() for o in (env.get("OMNISPACE_REPLAY_ORGS") or "").split(",") if o.strip()]
    since = env.get("OMNISPACE_REPLAY_SINCE") or ""
    if not orgs:
        return None, "Name the organization(s) to read again in OMNISPACE_REPLAY_ORGS, for example PSG."
    if not all(ORG_RE.fullmatch(o) for o in orgs):
        return None, "OMNISPACE_REPLAY_ORGS must be organization codes separated by commas, for example PSG,KPOP."
    configured = orgs_from_env(env)
    outside = [o for o in orgs if o not in configured]
    if outside:
        return None, ("Only organizations in OMNISPACE_ORGS can be read again; not in it: " + ", ".join(outside)
                      + ".")
    if not SINCE_RE.fullmatch(since):
        return None, "OMNISPACE_REPLAY_SINCE must look like 2023-11-30T16:00:00.000Z."
    args = ["replay-window"]
    for o in orgs:
        args += ["--org", o]
    return args + ["--since", since], None


def missing_settings(env) -> list[str]:
    """Names (never values) of required settings that are empty or absent."""
    missing = [n for n in SECRET_NAMES if not env.get(n)]
    orgs = orgs_from_env(env)
    if not orgs:
        missing.append("OMNISPACE_ORGS")
    for o in orgs:
        if not ORG_RE.fullmatch(o):
            continue  # the loader reports a bad code itself
        missing += [f"OMNISPACE_{o}_{k}" for k in PER_ORG if not env.get(f"OMNISPACE_{o}_{k}")]
    return missing


def secret_values(env) -> list[str]:
    vals = [env.get(n, "") for n in SECRET_NAMES]
    for o in orgs_from_env(env):
        vals += [env.get(f"OMNISPACE_{o}_{k}", "") for k in PER_ORG]
    # also mask the pieces of the DSN (host, user, password) that GitHub would not mask on their own
    dsn = env.get("OMNISPACE_WAREHOUSE_DSN", "")
    vals += re.split(r"[\s:/@?&=]+", dsn.split("://", 1)[-1]) if dsn else []
    vals += [v.split("://", 1)[-1] for v in vals if "://" in v]
    common = {"postgres", "postgresql", "sslmode", "require", "verify-full", "verify-ca", "prefer", "disable",
              "password", "dbname", "connect_timeout", "options", "application_name"}
    return sorted({v for v in vals if len(v) >= 6 and not v.isdigit() and v.lower() not in common},
                  key=len, reverse=True)


def mask(text: str, env) -> str:
    for v in secret_values(env):
        text = text.replace(v, "***")
    return text


_RUN = re.compile(r"^([A-Z]{2,10}): run (\d+) ([a-z_]+)(?: \(([A-Z][A-Z_]{2,40}):)?")
_BATCH = re.compile(r"^  ([a-z_]+)\s+([a-z_]+)\s+received \d+")
_MISMATCH = re.compile(r"^  \d{4}-\d{2}-\d{2} (mismatch|no_control_total):")
_ENVVAR = re.compile(r"^(?:([A-Z]{2,10}): )?(Environment variable OMNISPACE_[A-Z_]+ is not set\.)$")
_CODE = re.compile(r"^([A-Z]{2,10}): ([A-Z][A-Z_]{2,}):")
_CONFIG = re.compile(r"^Configuration error: (.{1,200})$")
_EXC = re.compile(r"^([A-Za-z_][\w.]*(?:Error|Exception|Interrupt|Exit)):?")


def summarize(output: str, command: str) -> list[str]:
    """The lines that are safe to show in a public log."""
    out, hidden, diffs = [], 0, 0
    lines = output.splitlines()
    if command == "check":
        return summarize_check(output)
    for ln in lines:
        if m := _RUN.match(ln):
            hint_key = "INVALID_SCHEMA" if m[4] == "GATEWAY_ERROR" and "Invalid schema" in ln else m[4]
            code = f" ({m[4]})" + (f". {HINTS[hint_key]}" if hint_key in HINTS else "") if m[4] else ""
            out.append(f"{m[1]}: run {m[2]} {m[3]}{code}")
        elif m := _BATCH.match(ln):
            out.append(f"  {m[1]} {m[2]}")
        elif _MISMATCH.match(ln):
            diffs += 1
        elif m := _ENVVAR.match(ln):
            out.append((f"{m[1]}: " if m[1] else "") + m[2])
        elif m := _CODE.match(ln):
            out.append(f"{m[1]}: {m[2]}" + (f". {HINTS[m[2]]}" if m[2] in HINTS else ""))
        elif m := _CONFIG.match(ln):
            out.append(f"Configuration error: {m[1]}")
        elif ln.strip():
            hidden += 1
    if diffs:
        out.append(f"  {diffs} date(s) with a reconciliation difference")
    exc = unexpected_error(lines)
    if exc:
        name = exc.rsplit(".", 1)[-1]
        cause = db_cause(output) if exc.startswith("psycopg.") else None
        hint = cause or HINTS.get(name)
        out.append(f"The loader stopped with an unexpected error ({exc})." + (f" {hint}" if hint else ""))
    if hidden:
        out.append(f"({hidden} more line(s) hidden. Full logs can be turned on in a private repository.)")
    return out


def unexpected_error(lines) -> str | None:
    if not any(ln.startswith("Traceback (most recent call last)") for ln in lines):
        return None
    for ln in reversed(lines):
        if m := _EXC.match(ln):
            return m[1]
    return "unknown"


def summarize_check(output: str) -> list[str]:
    """`check` prints one JSON document per org; show only pass or fail per entity."""
    out, dec, i = [], json.JSONDecoder(), 0
    text = output
    while True:
        j = text.find("{", i)
        if j < 0:
            break
        try:
            doc, end = dec.raw_decode(text, j)
        except ValueError:
            i = j + 1
            continue
        i = end
        if not isinstance(doc, dict) or "org" not in doc:
            continue
        org = str(doc.get("org"))[:10]
        if doc.get("meta_errors"):
            out.append(f"{org}: meta FAILED ({len(doc['meta_errors'])} problem(s))")
            continue
        out.append(f"{org}: meta ok")
        for e, v in (doc.get("entities") or {}).items():
            if not re.fullmatch(r"[a-z_]{1,30}", str(e)):
                continue
            if v.get("error"):
                code = str(v["error"]).split(":", 1)[0]
                out.append(f"  {e} FAILED ({code if re.fullmatch(r'[A-Z_]{3,40}', code) else 'error'})")
            elif v.get("page_errors") or v.get("record_errors"):
                out.append(f"  {e} FAILED (page or record checks)")
            else:
                out.append(f"  {e} ok")
    rest = [ln for ln in output.splitlines() if not ln.lstrip().startswith(("{", "}", '"', "]", "["))]
    for ln in summarize("\n".join(rest), "sync"):
        if not ln.startswith("("):
            out.append(ln)
    return out


def database_mb(dsn: str) -> tuple[float | None, str | None]:
    """Size of the warehouse database in MB, or None and a safe reason when it cannot be read."""
    try:
        import psycopg
        with psycopg.connect(dsn, connect_timeout=20) as c:
            return c.execute("select pg_database_size(current_database()) / 1048576.0").fetchone()[0], None
    except Exception as e:  # the message may hold the host or user, so only a fixed sentence comes back
        cause = db_cause(f"{type(e).__name__}: {e}")
        if not cause and type(e).__name__ == "ProgrammingError":  # psycopg could not parse the connection string
            cause = DB_CAUSES[6][1]
        return None, cause or f"Could not connect to the warehouse ({type(e).__name__})."


def github_summary(lines, code_meaning):
    p = os.environ.get("GITHUB_STEP_SUMMARY")
    if not p:
        return
    with open(p, "a", encoding="utf-8") as f:
        f.write("### Warehouse loader\n\n" + code_meaning + "\n\n```\n" + "\n".join(lines) + "\n```\n")


def main(argv=None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    command = argv[0] if argv else "sync"
    if command not in ("sync", "check", "replay"):
        print("usage: actions_sync.py sync|check|replay")
        return 1
    env = clean_env(os.environ)
    full = env.get("OMNISPACE_FULL_LOGS", "").lower() == "true"

    missing = missing_settings(env)
    if missing:
        print("These repository secrets or variables are not set, so nothing was loaded:")
        for n in missing:
            print(f"  {n}")
        print("Add them in GitHub: Settings > Secrets and variables > Actions.")
        github_summary(missing, "Not run: settings missing (names below).")
        return 1

    loader_args = [command]
    if command == "replay":
        loader_args, why = replay_args(env)
        if why:
            print(why)
            print("Not run: nothing was loaded.")
            github_summary([why], "Not run: nothing was loaded.")
            return 1

    if command in ("sync", "replay"):
        limit = float(env.get("OMNISPACE_MAX_DB_MB") or 400)
        size, why = database_mb(env["OMNISPACE_WAREHOUSE_DSN"])
        if size is None:
            print(why)
            print("Failed: nothing was loaded.")
            github_summary([why], "Failed: nothing was loaded.")
            return 1
        print(f"Warehouse database: {size:.0f} MB (loads stop at {limit:.0f} MB).")
        if size >= limit:
            msg = (f"The warehouse database is {size:.0f} MB, at or over the {limit:.0f} MB limit set for loads, so "
                   "nothing was loaded and the rest of the free 500 MB stays free. Make room, or raise the "
                   "repository variable OMNISPACE_MAX_DB_MB.")
            print(f"::error title=Warehouse loader::{msg}")
            github_summary([msg], "Stopped: database size limit reached.")
            return 1

    cmd = [sys.executable, "-m", "omnispace_loader", *loader_args]
    if full:
        cmd.append("-v")
    try:
        p = subprocess.run(cmd, cwd=HERE, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=TIMEOUT_S)
        output, rc = p.stdout, p.returncode
    except subprocess.TimeoutExpired as e:
        output = e.stdout if isinstance(e.stdout, str) else (e.stdout or b"").decode(errors="replace")
        output += "\n"
        rc = 1
        print(f"The loader did not finish within {TIMEOUT_S} seconds and was stopped. "
              "The next run resumes from the last committed page.")

    shown_as = "sync" if command == "replay" else command  # a replay prints the same run and batch lines
    lines = mask(output, env).splitlines() if full else [mask(ln, env) for ln in summarize(output, shown_as)]
    for ln in lines:
        print(ln)

    meaning = {0: "Finished: all good.",
               2: "Finished, but something needs a look (a reconciliation difference or quarantined records).",
               }.get(rc, f"Failed (loader exit code {rc}).")
    print(meaning)
    github_summary(lines, meaning)
    if rc == 2:
        print("::warning title=Warehouse loader::Loaded, but a reconciliation difference or quarantined records "
              "need a look. Run `report` from a computer that can reach the warehouse for details.")
        return 1 if env.get("OMNISPACE_ATTENTION_FAILS", "").lower() == "true" else 0
    return 0 if rc == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
