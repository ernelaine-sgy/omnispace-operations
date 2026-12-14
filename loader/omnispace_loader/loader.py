"""Sync one organization: meta, then each entity page by page, then reconciliation."""
from __future__ import annotations

import logging
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal

import psycopg
from psycopg.types.json import Jsonb

from . import __version__
from .contract import (ENTITIES, MANILA, entity_supported, envelope_errors, fmt_ts, manila_date, meta_errors,
                       parse_ts, record_errors, record_key)
from .gateway import (AccessDenied, AuthError, ContractRequestError, Gateway, GatewayError, NotImplementedEntity,
                      UnsafeKey)
from .warehouse import quarantine, upsert_records

log = logging.getLogger("omnispace_loader")


@dataclass
class BatchResult:
    entity: str
    status: str
    batch_id: int | None = None
    pages: int = 0
    received: int = 0
    inserted: int = 0
    updated: int = 0
    unchanged: int = 0
    stale: int = 0
    tombstones: int = 0
    quarantined: int = 0
    error: str | None = None


@dataclass
class RunResult:
    org: str
    run_id: int
    status: str
    error: str | None = None
    batches: list[BatchResult] = field(default_factory=list)
    reconciliation: list[dict] = field(default_factory=list)

    @property
    def mismatches(self):
        return [r for r in self.reconciliation if r["status"] != "ok"]


class SyncBusy(GatewayError):
    code = "SYNC_BUSY"


class OrgLoader:
    def __init__(self, settings, org: str, conn: psycopg.Connection, gateway: Gateway):
        self.s, self.org, self.db, self.gw = settings, org, conn, gateway
        self.run_until: str | None = None
        self.page_hook = None  # tests: called after each committed page

    # ---------------------------------------------------------------- helpers
    def _one(self, sql, args=()):
        with self.db.cursor() as cur:
            cur.execute(sql, args)
            return cur.fetchone()

    def _exec(self, sql, args=()):
        with self.db.cursor() as cur:
            cur.execute(sql, args)
        self.db.commit()

    def _calendar(self):
        today = datetime.now(MANILA).date()
        return self.s.calendar_start, today + timedelta(days=self.s.calendar_end_days_ahead)

    def _start_run(self, kind: str) -> int:
        row = self._one("select active from omnispace_wh.organization where org_code = %s", (self.org,))
        if row is None or not row[0]:
            raise GatewayError(f"{self.org} is not a registered, active organization in the warehouse.")
        # one loader per org at a time (session advisory lock, released in _finish_run)
        if not self._one("select pg_try_advisory_lock(hashtext('omnispace_loader:' || %s))", (self.org,))[0]:
            self.db.commit()
            raise SyncBusy(f"{self.org}: another sync for this organization is already running.")
        self._exec("update omnispace_wh.sync_run set status = 'failed', error = 'interrupted', finished_at = now() "
                   "where org_code = %s and status = 'running'", (self.org,))
        rid = self._one("insert into omnispace_wh.sync_run (org_code, kind, loader_version) values (%s, %s, %s) "
                        "returning run_id", (self.org, kind, __version__))[0]
        self.db.commit()
        return rid

    def _finish_run(self, res: RunResult):
        self._exec("update omnispace_wh.sync_run set finished_at = now(), status = %s, error = %s, run_until = %s "
                   "where run_id = %s", (res.status, res.error, self.run_until, res.run_id))
        self._exec("select pg_advisory_unlock(hashtext('omnispace_loader:' || %s))", (self.org,))

    def _meta(self, run_id):
        meta = self.gw.meta()
        errs = meta_errors(meta, self.org)
        self._exec("update omnispace_wh.sync_run set meta = %s where run_id = %s",
                   (Jsonb(meta) if isinstance(meta, (dict, list)) else None, run_id))
        if errs:
            raise GatewayError("meta rejected: " + ", ".join(errs))
        with self.db.cursor() as cur:
            for e in ENTITIES:
                cur.execute("insert into omnispace_wh.entity_support (org_code, entity, supported) values (%s, %s, %s) "
                            "on conflict (org_code, entity) do update set supported = excluded.supported, "
                            "updated_at = now()", (self.org, e, entity_supported(meta, e)))
        self.db.commit()
        return meta

    # ---------------------------------------------------------------- one entity
    def sync_entity(self, run_id: int, entity: str, meta: dict, *, since_override: str | None = None,
                    until_override: str | None = None, track_state: bool = True) -> BatchResult:
        supported = entity_supported(meta, entity)
        resume, watermark = None, None
        if track_state:
            self._exec("insert into omnispace_wh.sync_state (org_code, entity) values (%s, %s) on conflict do nothing",
                       (self.org, entity))
            st = self._one("select watermark, open_batch_id, open_since, open_after_key, open_until "
                           "from omnispace_wh.sync_state where org_code = %s and entity = %s", (self.org, entity))
            watermark, resume = st[0], (st[1:] if st[1] is not None else None)
        if resume:
            batch_id, since, after, until = resume
            self._exec("update omnispace_wh.sync_batch set run_id = %s, status = 'running', error = null "
                       "where batch_id = %s", (run_id, batch_id))
            log.info("%s %s: resuming batch %s", self.org, entity, batch_id)
        else:
            after = None
            until = until_override or self.run_until
            if since_override:
                since = since_override
            elif watermark is None:
                since = self.s.initial_since
            else:
                since = max(self.s.initial_since,
                            fmt_ts(parse_ts(watermark) - timedelta(minutes=self.s.overlap_minutes)))
            if until is not None and since > until:
                since = until
            batch_id = self._one("insert into omnispace_wh.sync_batch (run_id, org_code, entity, updated_since, "
                                 "updated_until) values (%s, %s, %s, %s, %s) returning batch_id",
                                 (run_id, self.org, entity, since, until))[0]
            self.db.commit()
            if track_state:
                self._set_open(entity, batch_id, since, after, until)
        res = BatchResult(entity, "running", batch_id)
        seen: set[str] = set()
        page_no = self._one("select pages from omnispace_wh.sync_batch where batch_id = %s", (batch_id,))[0]
        while True:
            req = dict(updated_since=since, after_key=after, updated_until=until,
                       limit=1 if not supported else self.s.page_limit)
            try:
                env = self.gw.get_page(entity, since, after, until, req["limit"])
            except NotImplementedEntity as e:
                self._exec("update omnispace_wh.entity_support set implemented = false, updated_at = now() "
                           "where org_code = %s and entity = %s", (self.org, entity))
                return self._close(res, "not_implemented", str(e), entity, track_state, watermark_to=None)
            except GatewayError as e:
                return self._close(res, "failed", f"{e.code}: {e}", entity, track_state, keep_open=True)
            page_no += 1
            errs = envelope_errors(env, entity, req)
            data = env.get("data") if isinstance(env, dict) and isinstance(env.get("data"), list) else []
            if not errs:
                keys = [record_key(entity, r) for r in data if isinstance(r, dict)]
                if any(k in seen for k in keys if k):
                    errs.append("REPEATED_ROW")
                nxt = env.get("next")
                if nxt and (nxt.get("updated_at"), nxt.get("key")) == (since, after):
                    errs.append("NO_PROGRESS")
                if not supported and data:
                    errs.append("UNSUPPORTED_ENTITY_HAS_DATA")
            if until is None and not errs:
                until = env["updated_until"]
                if self.run_until is None:
                    self.run_until = until
            with self.db.cursor() as cur:
                cur.execute("insert into omnispace_wh.raw_page (batch_id, org_code, entity, page_no, request, envelope, "
                            "page_errors) values (%s, %s, %s, %s, %s, %s, %s)",
                            (batch_id, self.org, entity, page_no, Jsonb(req),
                             Jsonb(env if isinstance(env, (dict, list)) else {"raw": str(env)}), errs))
                if errs:
                    cur.execute("update omnispace_wh.sync_batch set pages = %s where batch_id = %s", (page_no, batch_id))
                    self.db.commit()
                    return self._close(res, "failed", "page rejected: " + ", ".join(errs), entity, track_state,
                                       keep_open=True)
                good = []
                for rec in data:
                    reasons = record_errors(entity, rec, self.org, self._calendar())
                    if reasons:
                        quarantine(cur, self.org, entity, rec, reasons, batch_id)
                        res.quarantined += 1
                    else:
                        good.append(rec)
                counts = upsert_records(cur, self.org, entity, good, batch_id)
                for k, v in counts.items():
                    setattr(res, k, getattr(res, k) + v)
                res.received += len(data)
                res.pages = page_no
                seen.update(k for k in (record_key(entity, r) for r in data if isinstance(r, dict)) if k)
                nxt = env["next"]
                cur.execute("update omnispace_wh.sync_batch set pages = %s, received = received + %s, "
                            "inserted = inserted + %s, updated = updated + %s, unchanged = unchanged + %s, "
                            "stale = stale + %s, tombstones = tombstones + %s, quarantined = quarantined + %s, "
                            "updated_until = %s where batch_id = %s",
                            (page_no, len(data), counts["inserted"], counts["updated"], counts["unchanged"],
                             counts["stale"], counts["tombstones"],
                             len(data) - len(good), until, batch_id))
                if track_state and nxt is not None:
                    cur.execute("update omnispace_wh.sync_state set open_since = %s, open_after_key = %s, "
                                "open_until = %s, updated_at = now() where org_code = %s and entity = %s",
                                (nxt["updated_at"], nxt["key"], until, self.org, entity))
            self.db.commit()
            if self.page_hook:
                self.page_hook(entity, page_no)
            if nxt is None or not supported:
                return self._close(res, "ok" if supported else "unsupported", None, entity, track_state,
                                   watermark_to=until)
            since, after = nxt["updated_at"], nxt["key"]

    def _set_open(self, entity, batch_id, since, after, until):
        self._exec("update omnispace_wh.sync_state set open_batch_id = %s, open_since = %s, open_after_key = %s, "
                   "open_until = %s, updated_at = now() where org_code = %s and entity = %s",
                   (batch_id, since, after, until, self.org, entity))

    def _close(self, res: BatchResult, status: str, error, entity, track_state, keep_open=False, watermark_to=None):
        res.status, res.error = status, error
        with self.db.cursor() as cur:
            cur.execute("update omnispace_wh.sync_batch set status = %s, error = %s, finished_at = now() "
                        "where batch_id = %s", (status, error, res.batch_id))
            if track_state and not keep_open:
                cur.execute("update omnispace_wh.sync_state set open_batch_id = null, open_since = null, "
                            "open_after_key = null, open_until = null, "
                            "watermark = coalesce(%s, watermark), updated_at = now() "
                            "where org_code = %s and entity = %s", (watermark_to, self.org, entity))
        self.db.commit()
        log.info("%s %s: %s (received %s, inserted %s, updated %s, unchanged %s, stale %s, tombstones %s, "
                 "quarantined %s)%s", self.org, entity, status, res.received, res.inserted, res.updated,
                 res.unchanged, res.stale, res.tombstones, res.quarantined, f" {error}" if error else "")
        return res

    # ---------------------------------------------------------------- reconciliation
    def reconcile(self, run_id: int | None) -> list[dict]:
        tol = Decimal(self.s.tolerance)
        with self.db.cursor() as cur:
            cur.execute("select sales_date, count(*), coalesce(sum(quantity * unit_price - discount_amount), 0) "
                        "from omnispace_wh.order_line where org_code = %s and not is_deleted "
                        "and order_status = 'Completed' group by sales_date", (self.org,))
            wh = {d: (n, net) for d, n, net in cur.fetchall()}
            cur.execute("select control_date, order_lines, net_sales from omnispace_wh.control_total "
                        "where org_code = %s and not is_deleted", (self.org,))
            ct = {d: (n, net) for d, n, net in cur.fetchall()}
            cur.execute("select record->>'order_ts' from omnispace_wh.quarantine "
                        "where org_code = %s and entity = 'order_lines' and not resolved", (self.org,))
            qd: dict[date, int] = {}
            for (ts,) in cur.fetchall():
                try:
                    d = manila_date(ts)
                except Exception:
                    continue
                qd[d] = qd.get(d, 0) + 1
            # History keeps one row per change of a date's result, so repeated runs that find the same
            # result add nothing (a row per date per run would grow by about 0.1 MB a run per shop).
            cur.execute("select control_date, status, source_lines, source_net_sales, wh_lines, wh_net_sales, "
                        "net_diff, quarantined_lines from omnispace_wh.reconciliation where org_code = %s",
                        (self.org,))
            prev = {r[0]: tuple(r[1:]) for r in cur.fetchall()}
            out = []
            for d in sorted(set(wh) | set(ct)):
                wn, wnet = wh.get(d, (0, Decimal("0.00")))
                if d in ct:
                    sn, snet = ct[d]
                    diff = wnet - snet
                    status = "ok" if abs(diff) <= tol and wn == sn else "mismatch"
                else:
                    sn = snet = diff = None
                    status = "no_control_total"
                row = dict(control_date=d, status=status, source_lines=sn, source_net_sales=snet, wh_lines=wn,
                           wh_net_sales=wnet, net_diff=diff, quarantined_lines=qd.get(d, 0))
                out.append(row)
                vals = (self.org, d, status, sn, snet, wn, wnet, diff, row["quarantined_lines"], run_id)
                cur.execute("insert into omnispace_wh.reconciliation (org_code, control_date, status, source_lines, "
                            "source_net_sales, wh_lines, wh_net_sales, net_diff, quarantined_lines, run_id, checked_at) "
                            "values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, now()) "
                            "on conflict (org_code, control_date) do update set status = excluded.status, "
                            "source_lines = excluded.source_lines, source_net_sales = excluded.source_net_sales, "
                            "wh_lines = excluded.wh_lines, wh_net_sales = excluded.wh_net_sales, "
                            "net_diff = excluded.net_diff, quarantined_lines = excluded.quarantined_lines, "
                            "run_id = excluded.run_id, checked_at = now()", vals)
                if prev.get(d) != vals[2:9]:
                    cur.execute("insert into omnispace_wh.reconciliation_history (org_code, control_date, status, "
                                "source_lines, source_net_sales, wh_lines, wh_net_sales, net_diff, quarantined_lines, "
                                "run_id, checked_at) values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, now())", vals)
        self.db.commit()
        for r in out:
            if r["status"] != "ok":
                log.warning("%s %s: %s (warehouse %s lines / %s, store %s lines / %s, %s quarantined lines)",
                            self.org, r["control_date"], r["status"], r["wh_lines"], r["wh_net_sales"],
                            r["source_lines"], r["source_net_sales"], r["quarantined_lines"])
        return out

    # ---------------------------------------------------------------- runs
    def run(self, entities=None, *, kind="sync", since_override=None, until_override=None) -> RunResult:
        run_id = self._start_run(kind)
        res = RunResult(self.org, run_id, "running")
        track = kind == "sync"
        try:
            meta = self._meta(run_id)
        except (UnsafeKey, AuthError, AccessDenied, GatewayError) as e:
            res.status, res.error = "failed", f"{getattr(e, 'code', 'ERROR')}: {e}"
            self._finish_run(res)
            log.error("%s: %s", self.org, res.error)
            return res
        self.run_until = until_override
        try:
            for entity in entities or ENTITIES:
                res.batches.append(self.sync_entity(run_id, entity, meta, since_override=since_override,
                                                    until_override=until_override, track_state=track))
            res.reconciliation = self.reconcile(run_id)
        except BaseException:
            self.db.rollback()
            self._exec("select pg_advisory_unlock(hashtext('omnispace_loader:' || %s))", (self.org,))
            raise
        failed = [b for b in res.batches if b.status == "failed"]
        if failed:
            res.status = "failed"
            res.error = "; ".join(f"{b.entity}: {b.error}" for b in failed)
        elif res.mismatches or any(b.quarantined for b in res.batches):
            res.status = "attention"
        else:
            res.status = "ok"
        self._finish_run(res)
        return res

    def replay_raw(self, entity: str | None = None, from_page: int = 0) -> RunResult:
        """Re-apply stored pages (no network). Idempotent: a page already loaded changes nothing."""
        run_id = self._start_run("replay_raw")
        res = RunResult(self.org, run_id, "running")
        with self.db.cursor() as cur:
            cur.execute("select page_id, entity, envelope from omnispace_wh.raw_page where org_code = %s "
                        "and page_errors = '{}' and page_id >= %s and (%s::text is null or entity = %s) "
                        "order by page_id", (self.org, from_page, entity, entity))
            pages = cur.fetchall()
        by_entity: dict[str, BatchResult] = {}
        for page_id, ent, env in pages:
            b = by_entity.get(ent)
            if b is None:
                bid = self._one("insert into omnispace_wh.sync_batch (run_id, org_code, entity, updated_since) "
                                "values (%s, %s, %s, %s) returning batch_id", (run_id, self.org, ent, "replay"))[0]
                b = by_entity[ent] = BatchResult(ent, "running", bid)
            with self.db.cursor() as cur:
                good = []
                for rec in env["data"]:
                    reasons = record_errors(ent, rec, self.org, self._calendar())
                    if reasons:
                        quarantine(cur, self.org, ent, rec, reasons, b.batch_id)
                        b.quarantined += 1
                    else:
                        good.append(rec)
                for k, v in upsert_records(cur, self.org, ent, good, b.batch_id).items():
                    setattr(b, k, getattr(b, k) + v)
                b.received += len(env["data"])
                b.pages += 1
            self.db.commit()
        for b in by_entity.values():
            self._exec("update omnispace_wh.sync_batch set status = 'ok', finished_at = now(), pages = %s, received = %s,"
                       " inserted = %s, updated = %s, unchanged = %s, stale = %s, tombstones = %s, quarantined = %s"
                       " where batch_id = %s", (b.pages, b.received, b.inserted, b.updated, b.unchanged, b.stale,
                                                b.tombstones, b.quarantined, b.batch_id))
            b.status = "ok"
            res.batches.append(b)
        res.reconciliation = self.reconcile(run_id)
        res.status = "attention" if res.mismatches else "ok"
        self._finish_run(res)
        return res

    def check(self) -> dict:
        """Read-only smoke test of the gateway: meta plus one page of every entity. Loads nothing."""
        out = {"org": self.org, "meta_errors": None, "entities": {}}
        meta = self.gw.meta()
        out["meta_errors"] = meta_errors(meta, self.org)
        out["meta"] = meta
        if out["meta_errors"]:
            return out
        for e in ENTITIES:
            req = dict(updated_since=self.s.initial_since, after_key=None, updated_until=None, limit=5)
            try:
                env = self.gw.get_page(e, req["updated_since"], None, None, 5)
            except GatewayError as ex:
                out["entities"][e] = {"error": f"{ex.code}: {ex}"}
                continue
            bad = {record_key(e, r) or "?": record_errors(e, r, self.org, self._calendar())
                   for r in env.get("data", [])}
            out["entities"][e] = {"page_errors": envelope_errors(env, e, req), "count": env.get("count"),
                                  "has_more": env.get("next") is not None,
                                  "record_errors": {k: v for k, v in bad.items() if v},
                                  "supported": entity_supported(meta, e)}
        return out


def now_utc() -> datetime:
    return datetime.now(timezone.utc)
