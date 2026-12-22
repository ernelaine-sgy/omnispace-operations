"""Contract v1.3 (revision 1.3-rev1) rules the loader checks on every page and record.

The binding schema file is bundled in contract/ unchanged. Rules that need more than one field
or row follow the contract document and the reference functions in test_contract_v1_3.py.
"""
from __future__ import annotations

import json
import re
from datetime import date, datetime, timezone
from decimal import Decimal
from functools import lru_cache
from pathlib import Path
from zoneinfo import ZoneInfo

from jsonschema import Draft202012Validator, FormatChecker

CONTRACT_VERSION = "1.3"
SCHEMA_REVISION = "1.3-rev1"
MANILA = ZoneInfo("Asia/Manila")

SCHEMA = json.loads((Path(__file__).parent / "contract" / "omnispace-contract-v1.3.schema.json").read_text())
if SCHEMA.get("x-revision") != SCHEMA_REVISION:
    raise RuntimeError(f"Bundled contract schema is revision {SCHEMA.get('x-revision')!r}, expected {SCHEMA_REVISION!r}")
DEFS = SCHEMA["$defs"]

ENTITIES = ("products", "order_lines", "returns", "inventory_snapshots", "expenses", "targets", "control_totals")
OPTIONAL = {"returns": "returns", "expenses": "expenses", "targets": "targets"}  # entity -> meta.supports flag
RECORD_DEF = {"order_lines": "order_line", "returns": "return_line", "products": "product",
              "inventory_snapshots": "inventory_snapshot", "expenses": "expense", "targets": "target",
              "control_totals": "control_total"}
KEY = {
    "order_lines": lambda r: r["source_order_line_id"],
    "returns": lambda r: r["source_return_line_id"],
    "products": lambda r: r["source_product_id"],
    "inventory_snapshots": lambda r: f'{r["snapshot_date"]}|{r["source_product_id"]}',
    "expenses": lambda r: r["source_expense_id"],
    "targets": lambda r: r["source_target_id"],
    "control_totals": lambda r: r["control_date"],
}

FORMATS = FormatChecker()


@FORMATS.checks("omni-instant")
def _omni_instant(value):
    if not isinstance(value, str):
        return True
    try:
        datetime.strptime(value, "%Y-%m-%dT%H:%M:%S.%fZ")
    except ValueError:
        return False
    return True


@lru_cache(maxsize=None)
def validator(name: str) -> Draft202012Validator:
    return Draft202012Validator({"$defs": DEFS, "$ref": f"#/$defs/{name}"}, format_checker=FORMATS)


def parse_ts(s: str) -> datetime:
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc)


def fmt_ts(t: datetime) -> str:
    t = t.astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"


def manila_date(s: str) -> date:
    return parse_ts(s).astimezone(MANILA).date()


def record_key(entity: str, rec) -> str | None:
    try:
        k = KEY[entity](rec)
        return k if isinstance(k, str) else None
    except (KeyError, TypeError):
        return None


# ---------------------------------------------------------------- meta
def meta_errors(meta, expected_org: str) -> list[str]:
    errs = [f"META_SCHEMA:{'/'.join(map(str, e.absolute_path)) or '-'}:{e.validator}"
            for e in validator("meta").iter_errors(meta)]
    if isinstance(meta, dict):
        if meta.get("organization_code") != expected_org:
            errs.append("ORG_CODE_MISMATCH")
        if meta.get("contract_version") != CONTRACT_VERSION:
            errs.append("CONTRACT_VERSION_MISMATCH")
    return errs


def entity_supported(meta: dict, entity: str) -> bool:
    flag = OPTIONAL.get(entity)
    return True if flag is None else bool(meta["supports"][flag])


# ---------------------------------------------------------------- records
MONEY = re.compile(r"\d{1,12}\.\d{2}")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
PH_MOBILE = re.compile(r"(?<!\d)(?:\+?63|0)\s?9\d{2}[\s-]?\d{3}[\s-]?\d{4}(?!\d)")
# A customer's name may only arrive already masked by the store: each word one letter and 1-9 stars, at most five
# words ("E******** S*"). Anything else (a real name, initials, digits) is held back as suspected personal data.
MASKED_NAME = re.compile(r"[^\W\d_]\*{1,9}(?: [^\W\d_]\*{1,9}){0,4}")
FREE_TEXT = ("product_name", "category", "subcategory", "brand", "description", "reason", "platform",
             "region", "province", "city", "source_status", "sku")
DATE_FIELDS = {"order_lines": ("order_ts",), "returns": ("returned_at",), "inventory_snapshots": ("snapshot_date",),
               "expenses": ("expense_date",), "targets": ("target_month",), "control_totals": ("control_date",)}


def _schema_code(e) -> str:
    path = "/".join(map(str, e.absolute_path)) or "-"
    return f"SCHEMA:{path}:{e.validator}"


def record_errors(entity: str, rec, org: str, calendar: tuple[date, date]) -> list[str]:
    """All reasons a record cannot be loaded. Empty list = valid."""
    if not isinstance(rec, dict):
        return ["NOT_AN_OBJECT"]
    errs = sorted({_schema_code(e) for e in validator(RECORD_DEF[entity]).iter_errors(rec)})
    if "organization_code" in rec and rec["organization_code"] != org:
        errs.append("ORG_MISMATCH")
    try:
        if all(k in rec for k in ("quantity", "unit_price", "discount_amount")):
            if Decimal(rec["discount_amount"]) > Decimal(rec["unit_price"]) * rec["quantity"]:
                errs.append("DISCOUNT_EXCEEDS_GROSS")
    except Exception:
        pass  # already a schema error
    # Personal data (contract 7.7): e-mail anywhere; phone numbers in free text; digits in payment method.
    for k, v in rec.items():
        if isinstance(v, str) and EMAIL.search(v):
            errs.append(f"PERSONAL_DATA_SUSPECTED:{k}")
        elif isinstance(v, str) and k in FREE_TEXT and PH_MOBILE.search(v):
            errs.append(f"PERSONAL_DATA_SUSPECTED:{k}")
    mn = rec.get("customer_name_masked")
    if mn is not None and not (isinstance(mn, str) and MASKED_NAME.fullmatch(mn)):
        errs.append("PERSONAL_DATA_SUSPECTED:customer_name_masked")
    pm = rec.get("payment_method")
    if isinstance(pm, str) and re.search(r"\d{4}", pm):
        errs.append("PERSONAL_DATA_SUSPECTED:payment_method")
    # Warehouse calendar.
    lo, hi = calendar
    for f in DATE_FIELDS.get(entity, ()):
        v = rec.get(f)
        try:
            d = manila_date(v) if f.endswith(("_ts", "_at")) else date.fromisoformat(v)
        except Exception:
            continue  # already a schema error
        if not (lo <= d <= hi):
            errs.append(f"DATE_OUTSIDE_CALENDAR:{f}")
    # Optional loader extension on control totals: how many of the counted lines the adapter withholds, and the
    # net sales the control total counts for them. Both or neither; checked like any other contract field.
    if entity == "control_totals" and ("withheld_lines" in rec or "withheld_net_sales" in rec):
        wl, wn = rec.get("withheld_lines"), rec.get("withheld_net_sales")
        if not (isinstance(wl, int) and not isinstance(wl, bool) and wl >= 0):
            errs.append("WITHHELD_LINES_INVALID")
        elif isinstance(rec.get("order_lines"), int) and wl > rec["order_lines"]:
            errs.append("WITHHELD_LINES_EXCEED_ORDER_LINES")
        if not (isinstance(wn, str) and MONEY.fullmatch(wn)):
            errs.append("WITHHELD_NET_SALES_INVALID")
    if record_key(entity, rec) is None:
        errs.append("KEY_MISSING")
    return sorted(set(errs))


# ---------------------------------------------------------------- pages
def envelope_errors(env, entity: str, request: dict) -> list[str]:
    """Page-level problems. Any of these stops the batch: the page cannot be trusted."""
    if not isinstance(env, dict):
        return ["ENVELOPE_NOT_OBJECT"]
    shell = dict(env, data=[])
    errs = [f"ENVELOPE_SCHEMA:{'/'.join(map(str, e.absolute_path)) or '-'}:{e.validator}"
            for e in validator("envelope").iter_errors(shell)]
    data = env.get("data")
    if not isinstance(data, list):
        return errs + ["DATA_NOT_ARRAY"]
    if env.get("contract_version") != CONTRACT_VERSION:
        errs.append("CONTRACT_VERSION_MISMATCH")
    if env.get("entity") != entity:
        errs.append("ENTITY_MISMATCH")
    if env.get("count") != len(data):
        errs.append("COUNT_MISMATCH")
    if env.get("updated_since") != request["updated_since"] or env.get("after_key") != request.get("after_key"):
        errs.append("WINDOW_MISMATCH")
    if request.get("updated_until") is not None and env.get("updated_until") != request["updated_until"]:
        errs.append("WINDOW_MISMATCH")
    if len(data) > request["limit"]:
        errs.append("PAGE_OVER_LIMIT")
    keyed = [(r.get("source_updated_at"), record_key(entity, r)) for r in data if isinstance(r, dict)]
    keyed = [(t, k) for t, k in keyed if isinstance(t, str) and k is not None]
    keys = [k for _, k in keyed]
    if len(set(keys)) != len(keys):
        errs.append("DUPLICATE_KEY_IN_PAGE")
    order = [(t, k.encode()) for t, k in keyed]
    if order != sorted(order):
        errs.append("NOT_ASCENDING")
    since, until = env.get("updated_since"), env.get("updated_until")
    if isinstance(since, str) and isinstance(until, str):
        if any(not (since <= t <= until) for t, _ in keyed):
            errs.append("OUTSIDE_WINDOW")
        after = env.get("after_key")
        if after is not None and any((t, k.encode()) <= (since, after.encode()) for t, k in keyed):
            errs.append("PAGE_STARTS_AT_OR_BEFORE_CURSOR")
    nxt = env.get("next")
    if nxt is not None:
        last = data[-1] if data else None
        if not isinstance(last, dict) or nxt != {"updated_at": last.get("source_updated_at"),
                                                 "key": record_key(entity, last)}:
            errs.append("NEXT_NOT_LAST_ROW")
    return sorted(set(errs))
