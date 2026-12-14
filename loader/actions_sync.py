#!/usr/bin/env python3
"""Run the warehouse loader from GitHub Actions without leaking anything into the job log.

  python3 loader/actions_sync.py sync     # incremental sync of every org in OMNISPACE_ORGS (the hourly run)
  python3 loader/actions_sync.py check    # read-only: sign in, meta and one page per entity; loads nothing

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
}


def orgs_from_env(env) -> list[str]:
    return [o.strip().upper() for o in (env.get("OMNISPACE_ORGS") or "").split(",") if o.strip()]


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
            code = f" ({m[4]})" + (f". {HINTS[m[4]]}" if m[4] in HINTS else "") if m[4] else ""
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
        out.append(f"The loader stopped with an unexpected error ({exc})." + (f" {HINTS[name]}" if name in HINTS else ""))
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


def github_summary(lines, code_meaning):
    p = os.environ.get("GITHUB_STEP_SUMMARY")
    if not p:
        return
    with open(p, "a", encoding="utf-8") as f:
        f.write("### Warehouse loader\n\n" + code_meaning + "\n\n```\n" + "\n".join(lines) + "\n```\n")


def main(argv=None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    command = argv[0] if argv else "sync"
    if command not in ("sync", "check"):
        print("usage: actions_sync.py sync|check")
        return 1
    env = dict(os.environ)
    full = env.get("OMNISPACE_FULL_LOGS", "").lower() == "true"

    missing = missing_settings(env)
    if missing:
        print("These repository secrets or variables are not set, so nothing was loaded:")
        for n in missing:
            print(f"  {n}")
        print("Add them in GitHub: Settings > Secrets and variables > Actions.")
        github_summary(missing, "Not run: settings missing (names below).")
        return 1

    cmd = [sys.executable, "-m", "omnispace_loader", command]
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

    lines = mask(output, env).splitlines() if full else [mask(ln, env) for ln in summarize(output, command)]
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
