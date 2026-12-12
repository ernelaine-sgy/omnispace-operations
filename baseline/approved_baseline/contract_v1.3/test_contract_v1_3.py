"""Task 1 tests, contract v1.3 (revision 1): v1.1 checks plus nullable cost and
cost_basis not_tracked, and the reporting rules that depend on them.

Run:  python3 -I test_contract.py   (keep this file next to omnispace-contract-v1.3.schema.json)

Random tests use fixed seeds so every run is identical: SEED_ALLOC=11, SEED_TAX=5,
SEED_PAGING=7. Change a seed only to explore, and record the change.
Sample records are constructed from the column shapes in the three SQL packages.
They are not data read from the live databases.
"""
import json
import random
import sys
from datetime import datetime, timedelta, timezone
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path

from jsonschema import Draft202012Validator, FormatChecker

HERE = Path(__file__).resolve().parent
SCHEMA = json.loads((HERE / "omnispace-contract-v1.3.schema.json").read_text())
EXPECTED_REVISION = "1.3-rev1"
if SCHEMA.get("x-revision") != EXPECTED_REVISION:
    sys.exit(f"STALE SCHEMA: found revision {SCHEMA.get('x-revision')!r}, this test needs "
             f"{EXPECTED_REVISION!r}. Use the schema file delivered with this test.")
DEFS = SCHEMA["$defs"]
C = Decimal("0.01")
SEED_ALLOC, SEED_TAX, SEED_PAGING = 11, 5, 7

FORMATS = FormatChecker()


@FORMATS.checks("omni-instant")
def _omni_instant(value):
    """A real calendar instant in UTC with exactly 3 millisecond digits."""
    if not isinstance(value, str):
        return True
    try:
        datetime.strptime(value, "%Y-%m-%dT%H:%M:%S.%fZ")
    except ValueError:
        return False
    return True


def validator(name):
    return Draft202012Validator({"$defs": DEFS, "$ref": f"#/$defs/{name}"}, format_checker=FORMATS)


def money(x):
    return str(Decimal(x).quantize(C, rounding=ROUND_HALF_UP))


# =====================================================================
# Row rules that JSON Schema cannot express
# =====================================================================
def row_errors(rec, conn_org):
    errs = []
    if "organization_code" in rec and rec["organization_code"] != conn_org:
        errs.append("ORG_MISMATCH")
    if all(k in rec for k in ("quantity", "unit_price", "discount_amount")):
        if Decimal(rec["discount_amount"]) > Decimal(rec["unit_price"]) * rec["quantity"]:
            errs.append("DISCOUNT_EXCEEDS_GROSS")
    return errs


# =====================================================================
# Order-level discount allocation (largest remainder, whole centavos)
# =====================================================================
class AllocationError(ValueError):
    pass


def _cents(x, what):
    x = Decimal(x)
    if x != x.quantize(C):
        raise AllocationError(f"NOT_CENTAVOS:{what}")
    return int(x * 100)


def allocate(total, grosses):
    """Split an order-level amount over lines in proportion to line gross.

    Whole centavos, largest remainder first (ties go to the earlier line), so the
    parts always add up exactly, are never negative, and never exceed a line's gross.
    Raises AllocationError instead of guessing when the input cannot be split.
    """
    if not grosses:
        raise AllocationError("NO_LINES")
    t = _cents(total, "total")
    g = [_cents(x, "gross") for x in grosses]
    if t < 0 or any(x < 0 for x in g):
        raise AllocationError("NEGATIVE_INPUT")
    base = sum(g)
    if t == 0:
        return ["0.00"] * len(g)
    if base == 0:
        raise AllocationError("ZERO_GROSS_WITH_AMOUNT")
    if t > base:
        raise AllocationError("AMOUNT_EXCEEDS_GROSS")
    floors = [t * x // base for x in g]
    rems = [t * x % base for x in g]
    left = t - sum(floors)
    for i in sorted(range(len(g)), key=lambda i: (-rems[i], i))[:left]:
        floors[i] += 1
    return [f"{p // 100}.{p % 100:02d}" for p in floors]


def assert_allocation_valid(parts, total, grosses):
    """Raise AllocationError if an allocation is negative, over a line's gross or does not sum."""
    p = [Decimal(x) for x in parts]
    if any(x < 0 for x in p):
        raise AllocationError("NEGATIVE_PART")
    if sum(p) != Decimal(total):
        raise AllocationError("SUM_MISMATCH")
    if any(x > Decimal(g) for x, g in zip(p, grosses)):
        raise AllocationError("PART_EXCEEDS_GROSS")


def allocate_v10(total, grosses):
    """The first version, kept only to prove its defects."""
    total = Decimal(total)
    base = sum(Decimal(g) for g in grosses)
    parts = [(total * Decimal(g) / base).quantize(C, rounding=ROUND_HALF_UP) for g in grosses[:-1]]
    parts.append(total - sum(parts))
    return [money(p) for p in parts]


# =====================================================================
# Tax-inclusive normalization (done by the adapter before sending)
# =====================================================================
def normalize_inclusive(price_incl, quantity, discount_incl, rate):
    """Convert tax-inclusive prices into the contract's tax-exclusive fields.

    unit_price and discount_amount are the inclusive values divided by (1 + rate),
    rounded to the centavo. tax_amount is whatever is left, so that
    (quantity x unit_price - discount_amount) + tax_amount equals the customer's
    inclusive total exactly. Net sales may differ from the exact value by under
    one centavo per line.
    """
    r = Decimal(rate)
    p, d = Decimal(price_incl), Decimal(discount_incl)
    unit = (p / (1 + r)).quantize(C, rounding=ROUND_HALF_UP)
    disc = (d / (1 + r)).quantize(C, rounding=ROUND_HALF_UP)
    gross = unit * quantity
    if disc > gross:
        disc = gross
    collected = p * quantity - d
    tax = collected - (gross - disc)
    if tax < 0:
        raise ValueError("NEGATIVE_TAX")
    return dict(unit_price=money(unit), discount_amount=money(disc), tax_amount=money(tax))


# =====================================================================
# Paging: reference server, client and checks
# =====================================================================
KEY = {
    "order_lines": lambda r: r["source_order_line_id"],
    "returns": lambda r: r["source_return_line_id"],
    "products": lambda r: r["source_product_id"],
    "inventory_snapshots": lambda r: f'{r["snapshot_date"]}|{r["source_product_id"]}',
    "expenses": lambda r: r["source_expense_id"],
    "targets": lambda r: r["source_target_id"],
    "control_totals": lambda r: r["control_date"],
}
SUPPORT_FLAG = {"returns": "returns", "expenses": "expenses", "targets": "targets"}
NOW = "2026-12-09T16:00:00.000Z"


def sort_key(entity, r):
    return (r["source_updated_at"], KEY[entity](r).encode())


def serve(rows, entity, since, after_key, until, limit):
    """Reference implementation of the paging rule in the contract."""
    def ok(r):
        t, k = r["source_updated_at"], KEY[entity](r)
        if t > until:
            return False
        return t >= since if after_key is None else (t, k.encode()) > (since, after_key.encode())
    rows = sorted((r for r in rows if ok(r)), key=lambda r: sort_key(entity, r))
    page, rest = rows[:limit], rows[limit:]
    nxt = ({"updated_at": page[-1]["source_updated_at"], "key": KEY[entity](page[-1])}
           if rest else None)
    return dict(contract_version="1.3", entity=entity, generated_at=NOW,
                updated_since=since, after_key=after_key, updated_until=until,
                count=len(page), next=nxt, data=page)


def pull_all(rows, entity, since, until, limit):
    envs, after = [], None
    while True:
        env = serve(rows, entity, since, after, until, limit)
        envs.append(env)
        if env["next"] is None or len(envs) > 1000:
            return envs
        since, after = env["next"]["updated_at"], env["next"]["key"]


def naive_pull(rows, entity, since, until, limit):
    """Version 1.0: timestamp-only cursor, strictly greater than."""
    out = []
    while True:
        page = sorted((r for r in rows if since < r["source_updated_at"] <= until),
                      key=lambda r: r["source_updated_at"])[:limit]
        if not page:
            return out
        out += page
        since = page[-1]["source_updated_at"]


def page_errors(env):
    errs = []
    key = KEY[env["entity"]]
    data = env["data"]
    if env["count"] != len(data):
        errs.append("COUNT_MISMATCH")
    seen = [key(r) for r in data]
    if len(set(seen)) != len(seen):
        errs.append("DUPLICATE_KEY_IN_PAGE")
    order = [sort_key(env["entity"], r) for r in data]
    if order != sorted(order):
        errs.append("NOT_ASCENDING")
    if any(not (env["updated_since"] <= r["source_updated_at"] <= env["updated_until"]) for r in data):
        errs.append("OUTSIDE_WINDOW")
    if env["next"] is not None:
        last = data[-1] if data else None
        if not last or env["next"] != {"updated_at": last["source_updated_at"], "key": key(last)}:
            errs.append("NEXT_NOT_LAST_ROW")
    return errs


def sequence_errors(envs):
    """Checks that hold across the pages of one batch."""
    errs = []
    entity = envs[0]["entity"]
    key = KEY[entity]
    if len({e["updated_until"] for e in envs}) > 1:
        errs.append("UPDATED_UNTIL_CHANGED")
    seen = set()
    for i, e in enumerate(envs):
        for r in e["data"]:
            k = key(r)
            if k in seen:
                errs.append("REPEATED_ROW")
            seen.add(k)
        if i > 0:
            prev = envs[i - 1]["next"]
            if prev is None or (e["updated_since"], e["after_key"]) != (prev["updated_at"], prev["key"]):
                errs.append("CURSOR_NOT_CONTINUOUS")
            elif e["data"] and sort_key(entity, e["data"][0]) <= (prev["updated_at"], prev["key"].encode()):
                errs.append("PAGE_STARTS_AT_OR_BEFORE_CURSOR")
    if envs[-1]["next"] is not None:
        errs.append("UNFINISHED")
    return sorted(set(errs))


def request_errors(p):
    errs = sorted({str((list(e.absolute_path) or [e.message.split("'")[1]])[0])
                   for e in validator("request").iter_errors(p)})
    if not errs and "updated_until" in p and p["updated_until"] < p["updated_since"]:
        errs.append("UNTIL_BEFORE_SINCE")
    return errs


def unsupported_errors(meta, env):
    flag = SUPPORT_FLAG.get(env["entity"])
    if flag and not meta["supports"][flag] and env["data"]:
        return ["UNSUPPORTED_ENTITY_HAS_DATA"]
    return []


def upsert(store, entity, rows):
    """Idempotent load: a row replaces the stored one unless it is older."""
    changed = 0
    for r in rows:
        k = KEY[entity](r)
        old = store.get(k)
        if old is None or r["source_updated_at"] >= old["source_updated_at"]:
            changed += old != r
            store[k] = r
    return changed


def shift(ts, minutes):
    t = datetime.strptime(ts, "%Y-%m-%dT%H:%M:%S.%fZ") + timedelta(minutes=minutes)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"


# =====================================================================
# Samples
# =====================================================================
def line(**kw):
    base = dict(
        source_order_id="PSG-20261209-0007", source_order_line_id="481", line_no=1,
        order_ts="2026-12-09T02:00:00.000Z", order_status="Completed",
        source_status="Completed", channel_type="Online", platform=None,
        region="NCR", province=None, city="Quezon City", payment_method="GCash",
        customer_ref="C-1042", source_product_id="V-2201", quantity=2,
        unit_price="1500.00", discount_amount="100.00", tax_amount="0.00",
        shipping_fee="50.00", unit_cost="900.00", cost_basis="standard",
        discount_basis="tracked", currency_code="PHP", source_updated_at="2026-12-09T02:05:00.000Z")
    base.update(kw)
    return base


def ret(**kw):
    base = dict(source_return_id="RET-9", source_return_line_id="77",
                source_order_id="PSG-20261209-0007", source_order_line_id="481",
                source_product_id="V-2201", return_quantity=1, refund_amount="700.00",
                tax_refunded="0.00", reason="Wrong size", restocked=True,
                returned_at="2026-12-12T03:00:00.000Z", currency_code="PHP",
                source_updated_at="2026-12-12T03:01:00.000Z")
    base.update(kw)
    return base


def drop(rec, *names):
    return {k: v for k, v in rec.items() if k not in names}


def meta(**kw):
    base = dict(organization_code="ORG-003", contract_version="1.3", timezone="Asia/Manila",
                currency_code="PHP", order_time_precision="datetime", tax_basis="exclusive",
                supports=dict(returns=True, expenses=True, targets=True,
                              inventory_history=True, channel=True))
    base.update(kw)
    return base


def envelope(entity, data, **kw):
    base = dict(contract_version="1.3", entity=entity, generated_at=NOW,
                updated_since="2026-12-09T00:00:00.000Z", after_key=None,
                updated_until="2026-12-09T15:59:00.000Z", count=len(data), next=None, data=data)
    base.update(kw)
    return base


ZPU_MS = int(datetime(2026, 12, 9, 2, 0, tzinfo=timezone.utc).timestamp() * 1000)
ZPU_TS = datetime.fromtimestamp(ZPU_MS / 1000, timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
KPH_TS = (datetime(2026, 12, 9, tzinfo=timezone(timedelta(hours=8)))
          .astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"))

RECORD_CASES = [
    ("ProGear-style line", "order_line", line(), []),
    ("KpopHAVEN-style line (date-only order, null channel)", "order_line",
     line(source_order_id="#KPH-1049", source_order_line_id="3310", order_ts=KPH_TS,
          order_status="Processing", source_status="Paid", channel_type=None, customer_ref=None,
          source_product_id="3", quantity=1, unit_price="580.00", discount_amount="0.00",
          shipping_fee="0.00", unit_cost=None, cost_basis="not_tracked", discount_basis="not_tracked"), []),
    ("ZPU-style line (JSON item, epoch ms converted)", "order_line",
     line(source_order_id="100231", source_order_line_id="100231-1", order_ts=ZPU_TS,
          source_product_id="1001", unit_price="4490.00", quantity=1, discount_amount="0.00",
          shipping_fee="0.00", unit_cost="3100.00"), []),
    ("ZPU custom PC build uses the placeholder product", "order_line",
     line(source_order_id="100232", source_order_line_id="100232-1",
          source_product_id="ZPU-CUSTOM-BUILD", unit_price="52000.00", quantity=1,
          discount_amount="0.00", shipping_fee="0.00", unit_cost="41000.00"), []),
    ("Unknown extra field is allowed", "order_line", line(loyalty_tier="gold"), []),
    ("Tombstone row", "order_line", line(is_deleted=True), []),
    ("Money as JSON number", "order_line", line(unit_price=1500.0), ["unit_price"]),
    ("Money with 1 decimal place", "order_line", line(unit_price="1500.0"), ["unit_price"]),
    ("Quantity 0", "order_line", line(quantity=0), ["quantity"]),
    ("Status outside the standard set", "order_line", line(order_status="Shipped"), ["order_status"]),
    ("Missing unit_cost", "order_line", drop(line(), "unit_cost"), ["unit_cost"]),
    ("Missing cost_basis", "order_line", drop(line(), "cost_basis"), ["cost_basis"]),
    ("Missing source_order_line_id", "order_line", drop(line(), "source_order_line_id"), ["source_order_line_id"]),
    ("Timestamp with +08:00 offset", "order_line", line(order_ts="2026-12-09T10:00:00+08:00"), ["order_ts"]),
    ("Timestamp without milliseconds", "order_line", line(order_ts="2026-12-09T02:00:00Z"), ["order_ts"]),
    ("Impossible date: 30 February in order_ts", "order_line", line(order_ts="2026-02-30T02:00:00.000Z"), ["order_ts"]),
    ("Impossible date: 29 February in a non-leap year", "order_line", line(order_ts="2026-02-29T02:00:00.000Z"), ["order_ts"]),
    ("Valid date: 29 February in a leap year", "order_line", line(order_ts="2028-02-29T02:00:00.000Z", source_updated_at="2028-02-29T02:05:00.000Z"), []),
    ("Impossible time: hour 24", "order_line", line(order_ts="2026-12-09T24:00:00.000Z"), ["order_ts"]),
    ("Impossible month 13 in source_updated_at", "order_line", line(source_updated_at="2026-13-09T02:00:00.000Z"), ["source_updated_at"]),
    ("Impossible snapshot_date 30 February", "inventory_snapshot",
     dict(snapshot_date="2026-02-30", source_product_id="3", quantity_on_hand=1, unit_cost="1.00",
          cost_basis="standard", currency_code="PHP", source_updated_at="2026-12-09T15:59:00.000Z"), ["snapshot_date"]),
    ("Impossible control_date 31 April", "control_total",
     dict(control_date="2026-04-31", order_lines=1, net_sales="1.00", source_updated_at="2026-12-09T15:59:00.000Z"), ["control_date"]),
    ("Impossible target_month 2026-13-01", "target",
     dict(source_target_id="T-2", target_month="2026-13-01", metric="net_sales", target_amount="1.00",
          currency_code="PHP", source_updated_at="2026-11-30T00:00:00.000Z"), ["target_month"]),
    ("Lower-case currency", "order_line", line(currency_code="php"), ["currency_code"]),
    ("Email used as customer_ref", "order_line", line(customer_ref="mika@email.com"), ["customer_ref"]),
    ("Phone number used as customer_ref", "order_line", line(customer_ref="09171234567"), ["customer_ref"]),
    ("Payload names another organization", "order_line", line(organization_code="ORG-002"), ["ORG_MISMATCH"]),
    ("Discount larger than gross", "order_line", line(discount_amount="3000.01"), ["DISCOUNT_EXCEEDS_GROSS"]),
    ("Cost not tracked: null cost with basis not_tracked", "order_line", line(unit_cost=None, cost_basis="not_tracked"), []),
    ("not_tracked but a cost is sent", "order_line", line(unit_cost="350.00", cost_basis="not_tracked"), ["unit_cost"]),
    ("Null cost but basis says standard", "order_line", line(unit_cost=None, cost_basis="standard"), ["unit_cost"]),
    ("Null cost but basis says at_sale", "order_line", line(unit_cost=None, cost_basis="at_sale"), ["unit_cost"]),
    ("A real zero cost with basis standard is valid", "order_line", line(unit_cost="0.00", cost_basis="standard"), []),
    ("Cost as empty string", "order_line", line(unit_cost="", cost_basis="standard"), ["unit_cost"]),
    ("Cost basis outside the set", "order_line", line(cost_basis="unknown"), ["cost_basis"]),
    ("Product with cost not tracked", "product",
     dict(source_product_id="3", sku=None, product_name="BLACKPINK Photocard Set", category="Collectibles",
          subcategory="BLACKPINK", brand=None, list_price="580.00", unit_cost=None, cost_basis="not_tracked",
          is_active=True, source_updated_at="2026-12-01T00:00:00.000Z"), []),
    ("Product null cost with basis standard", "product",
     dict(source_product_id="3", product_name="X", list_price="580.00", unit_cost=None, cost_basis="standard",
          is_active=True, source_updated_at="2026-12-01T00:00:00.000Z"), ["unit_cost"]),
    ("Inventory snapshot with cost not tracked", "inventory_snapshot",
     dict(snapshot_date="2026-12-09", source_product_id="3", quantity_on_hand=4, unit_cost=None,
          cost_basis="not_tracked", currency_code="PHP", source_updated_at="2026-12-09T15:59:00.000Z"), []),
    ("Discount basis not_tracked with discount 0.00", "order_line", line(discount_basis="not_tracked", discount_amount="0.00"), []),
    ("Discount basis not_tracked but a discount amount is sent", "order_line", line(discount_basis="not_tracked", discount_amount="100.00"), ["discount_amount"]),
    ("Discount basis tracked with a real discount", "order_line", line(discount_basis="tracked", discount_amount="100.00"), []),
    ("Discount basis tracked with zero discount (verified zero)", "order_line", line(discount_basis="tracked", discount_amount="0.00"), []),
    ("Discount basis missing", "order_line", {k: v for k, v in line().items() if k != "discount_basis"}, ["discount_basis"]),
    ("Discount basis outside the set", "order_line", line(discount_basis="estimated"), ["discount_basis"]),
    ("Discount basis null", "order_line", line(discount_basis=None), ["discount_basis"]),
    ("Deleted-product line marked deleted_or_unknown", "order_line", line(source_product_id="KPOP-DELETED-PRODUCT", product_identity="deleted_or_unknown"), []),
    ("product_identity outside the set", "order_line", line(product_identity="missing"), ["product_identity"]),
    ("Return line", "return_line", ret(), []),
    ("Return line without its own line ID (v1.0 shape)", "return_line", drop(ret(), "source_return_line_id"), ["source_return_line_id"]),
    ("Product with no SKU and no brand (KpopHAVEN shape)", "product",
     dict(source_product_id="3", sku=None, product_name="BLACKPINK Photocard Set",
          category="Collectibles", subcategory="BLACKPINK", brand=None, list_price="580.00",
          unit_cost="350.00", cost_basis="standard", is_active=True,
          source_updated_at="2026-12-01T00:00:00.000Z"), []),
    ("Inventory snapshot, negative on hand is allowed", "inventory_snapshot",
     dict(snapshot_date="2026-12-09", source_product_id="3", quantity_on_hand=-2,
          unit_cost="350.00", cost_basis="standard", currency_code="PHP",
          source_updated_at="2026-12-09T15:59:00.000Z"), []),
    ("Control total", "control_total",
     dict(control_date="2026-12-09", order_lines=412, net_sales="1250433.50",
          source_updated_at="2026-12-09T15:59:00.000Z"), []),
    ("Target for a month that is not the 1st", "target",
     dict(source_target_id="T-1", target_month="2026-12-15", metric="net_sales",
          target_amount="500000.00", currency_code="PHP",
          source_updated_at="2026-11-30T00:00:00.000Z"), ["target_month"]),
    ("Meta, exclusive prices, no rate needed", "meta", meta(), []),
    ("Meta, org with no returns, tax not tracked", "meta",
     meta(tax_basis="not_tracked", supports=dict(returns=False, expenses=False, targets=False,
                                                inventory_history=False, channel=False)), []),
    ("Meta, inclusive prices with a rate", "meta", meta(tax_basis="inclusive", tax_rate="0.12"), []),
    ("Meta, inclusive prices WITHOUT a rate", "meta", meta(tax_basis="inclusive"), ["tax_rate"]),
    ("Meta, rate written as a percentage", "meta", meta(tax_basis="inclusive", tax_rate="12"), ["tax_rate"]),
    ("Meta with a timezone other than Manila", "meta", meta(timezone="UTC"), ["timezone"]),
]


def record_got(d, rec):
    got = set()
    for e in validator(d).iter_errors(rec):
        if e.validator == "required":
            got.add(e.message.split("'")[1])
        elif e.validator == "then" or not list(e.absolute_path):
            got.add("tax_rate")
        else:
            got.add(str(list(e.absolute_path)[0]))
    if not got and d == "order_line":
        got = set(row_errors(rec, "ORG-001"))
    return sorted(got)


# =====================================================================
# Runner
# =====================================================================
RESULTS = []


def check(name, ok, detail=""):
    RESULTS.append(ok)
    print(f"{'PASS' if ok else 'FAIL':5} {name}" + ("" if ok else f"   <-- {detail}"))


def section(title):
    print(f"\n== {title}")


def env_got(env):
    errs = sorted({"/".join(str(x) for x in list(e.absolute_path)[:1]) or e.message[:30]
                   for e in validator("envelope").iter_errors(env)})
    return errs


# =====================================================================
# Reporting rules for cost availability (reference implementation).
# The warehouse must produce the same numbers from the same lines.
# =====================================================================
def _net(r):
    return Decimal(r["unit_price"]) * r["quantity"] - Decimal(r["discount_amount"])


def product_ranking(lines):
    """Revenue by product for rankings. Placeholder products are not real products."""
    out = {}
    for r in lines:
        if r.get("product_identity", "known") != "known":
            continue
        out[r["source_product_id"]] = out.get(r["source_product_id"], Decimal(0)) + _net(r)
    return sorted(out.items(), key=lambda kv: (-kv[1], kv[0]))


def cost_report(lines_by_org):
    """Per organization and company-wide. A missing cost is never treated as zero."""
    orgs = {}
    for org, lines in lines_by_org.items():
        rev = sum((_net(r) for r in lines), Decimal(0))
        costed = [r for r in lines if r["unit_cost"] is not None]
        crev = sum((_net(r) for r in costed), Decimal(0))
        cogs = sum((Decimal(r["unit_cost"]) * r["quantity"] for r in costed), Decimal(0)) if costed else None
        profit = crev - cogs if costed else None
        orgs[org] = dict(
            revenue=rev, units=sum(r["quantity"] for r in lines),
            orders=len({r["source_order_id"] for r in lines}),
            costed_revenue=crev, cogs=cogs, gross_profit=profit,
            gross_margin=(profit / crev if costed and crev > 0 else None),
            cost_coverage=(crev / rev if rev > 0 else None),
            cost_status=("not_tracked" if not costed else "full" if len(costed) == len(lines) else "partial"),
            discount_status=("tracked" if all(r["discount_basis"] == "tracked" for r in lines) else
                             "not_tracked" if all(r["discount_basis"] == "not_tracked" for r in lines) else "partial"),
            net_sales_label=("verified_net" if all(r["discount_basis"] == "tracked" for r in lines) else "before_discount_estimate"))
    known = [o for o in orgs.values() if o["gross_profit"] is not None]
    crev = sum((o["costed_revenue"] for o in known), Decimal(0))
    prof = sum((o["gross_profit"] for o in known), Decimal(0)) if known else None
    rev = sum((o["revenue"] for o in orgs.values()), Decimal(0))
    return dict(
        orgs=orgs, revenue=rev, units=sum(o["units"] for o in orgs.values()),
        orders=sum(o["orders"] for o in orgs.values()),
        gross_profit=prof, gross_margin=(prof / crev if known and crev > 0 else None),
        cost_coverage=(crev / rev if rev > 0 else None),
        orgs_without_full_cost=sorted(k for k, o in orgs.items() if o["cost_status"] != "full"),
        orgs_without_discount_tracking=sorted(k for k, o in orgs.items() if o["discount_status"] != "tracked"),
        net_sales_label=("verified_net" if all(o["net_sales_label"] == "verified_net" for o in orgs.values()) else "includes_before_discount_estimates"))


def main():
    section("1. Records")
    for name, d, rec, expect in RECORD_CASES:
        got = record_got(d, rec)
        check(name, got == sorted(expect), f"expected={expect} got={got}")

    section("2. Envelope validates every record against its entity schema")
    good = envelope("order_lines", [line()])
    check("Valid order line inside a valid envelope", env_got(good) == [])
    check("Invalid order line inside a valid envelope is rejected",
          env_got(envelope("order_lines", [line(quantity=0)])) != [])
    check("Garbage object inside a valid envelope is rejected",
          env_got(envelope("order_lines", [{"junk": 1}])) != [])
    check("Wrong entity record (return line) inside order_lines is rejected",
          env_got(envelope("order_lines", [ret()])) != [])
    check("Order line inside a returns envelope is rejected",
          env_got(envelope("returns", [line()])) != [])
    check("Valid return line inside a returns envelope", env_got(envelope("returns", [ret()])) == [])
    check("One bad record among good ones is rejected",
          env_got(envelope("order_lines", [line(), line(source_order_line_id="482", unit_cost=3)])) != [])
    check("Unknown entity name is rejected", env_got(envelope("customers", [])) != [])
    check("Valid empty response", env_got(envelope("returns", [])) == [])

    section("3. Unsupported entity")
    m = meta(supports=dict(returns=False, expenses=False, targets=False, inventory_history=False, channel=False))
    check("Organization without returns: empty response is valid",
          env_got(envelope("returns", [])) == [] and unsupported_errors(m, envelope("returns", [])) == [])
    check("Organization without returns: a returned record is an error",
          unsupported_errors(m, envelope("returns", [ret()])) == ["UNSUPPORTED_ENTITY_HAS_DATA"])
    check("Organization with returns: a returned record is fine",
          unsupported_errors(meta(), envelope("returns", [ret()])) == [])

    section("4. Order-level discount allocation")
    check("100.00 over 3 equal lines -> 33.34, 33.33, 33.33 (sums to 100.00)",
          allocate("100.00", ["3000.00"] * 3) == ["33.34", "33.33", "33.33"])
    check("Proportional split 40.00 over 1000:250 -> 32.00 and 8.00",
          allocate("40.00", ["1000.00", "250.00"]) == ["32.00", "8.00"])
    check("Zero amount over any lines -> all 0.00", allocate("0.00", ["0.00", "5.00"]) == ["0.00", "0.00"])
    check("Zero-value line receives 0.00", allocate("10.00", ["0.00", "100.00", "100.00"]) == ["0.00", "5.00", "5.00"])
    for name, args, code in [
        ("Zero total gross with an amount to split is refused", ("10.00", ["0.00", "0.00"]), "ZERO_GROSS_WITH_AMOUNT"),
        ("No lines is refused", ("1.00", []), "NO_LINES"),
        ("Negative amount is refused", ("-1.00", ["10.00"]), "NEGATIVE_INPUT"),
        ("Negative line gross is refused", ("1.00", ["-10.00", "20.00"]), "NEGATIVE_INPUT"),
        ("Amount above total gross is refused", ("10.01", ["5.00", "5.00"]), "AMOUNT_EXCEEDS_GROSS"),
        ("Sub-centavo amount is refused", ("1.005", ["10.00"]), "NOT_CENTAVOS:total"),
    ]:
        try:
            allocate(*args)
            check(name, False, "no error raised")
        except AllocationError as e:
            check(name, str(e) == code, f"got {e}")
    try:
        assert_allocation_valid(["-1.00", "101.00"], "100.00", ["100.00", "100.00"])
        check("Allocation with a negative part is rejected", False)
    except AllocationError as e:
        check("Allocation with a negative part is rejected", str(e) == "NEGATIVE_PART")
    try:
        assert_allocation_valid(["60.00", "50.00"], "100.00", ["100.00", "100.00"])
        check("Allocation that does not sum is rejected", False)
    except AllocationError as e:
        check("Allocation that does not sum is rejected", str(e) == "SUM_MISMATCH")
    old = allocate_v10("0.04", ["1.00"] * 7)
    check("v1.0 allocation produced a negative part (proves the defect)", Decimal(old[-1]) < 0, str(old))
    rng = random.Random(SEED_ALLOC)
    bad = 0
    for _ in range(3000):
        n = rng.randint(1, 8)
        g = [f"{rng.choice([0, 0, rng.randint(1, 500000)]) / 100:.2f}" for _ in range(n)]
        base = sum(Decimal(x) for x in g)
        if base == 0:
            continue
        t = f"{rng.randint(0, int(base * 100)) / 100:.2f}"
        try:
            assert_allocation_valid(allocate(t, g), t, g)
        except AllocationError:
            bad += 1
    check("3,000 random splits: always exact, never negative, never above a line's gross", bad == 0, f"{bad} bad")

    section("5. Tax-inclusive normalization")
    n = normalize_inclusive("1120.00", 2, "112.00", "0.12")
    check("1120.00 incl. x2, discount 112.00 incl. -> 1000.00 / 100.00 / tax 228.00",
          n == dict(unit_price="1000.00", discount_amount="100.00", tax_amount="228.00"), str(n))
    n = normalize_inclusive("100.00", 3, "0.00", "0.12")
    check("100.00 incl. x3 -> unit 89.29, tax 32.13 (total collected stays 300.00)",
          n == dict(unit_price="89.29", discount_amount="0.00", tax_amount="32.13"), str(n))
    rng = random.Random(SEED_TAX)
    drift = 0
    for _ in range(3000):
        p = Decimal(rng.randint(1, 900000)) / 100
        q = rng.randint(1, 20)
        d = (Decimal(rng.randint(0, int(p * q * 100))) / 100).quantize(C)
        r = rng.choice(["0.12", "0.05", "0.0825"])
        out = normalize_inclusive(str(p), q, str(d), r)
        net = Decimal(out["unit_price"]) * q - Decimal(out["discount_amount"])
        if net + Decimal(out["tax_amount"]) != p * q - d or Decimal(out["tax_amount"]) < 0:
            drift += 1
    check("3,000 random lines: net + tax always equals the customer's total, tax never negative", drift == 0, f"{drift} bad")
    check("Normalized values pass the order-line schema",
          record_got("order_line", line(**normalize_inclusive("1120.00", 2, "112.00", "0.12"))) == [])

    section("6. Request parameters and cursor validation")
    ok_req = dict(updated_since="2026-12-09T00:00:00.000Z", after_key="B", updated_until="2026-12-09T15:59:00.000Z", limit=500)
    for name, p, expect in [
        ("Valid request", ok_req, []),
        ("Missing updated_since", drop(ok_req, "updated_since"), ["updated_since"]),
        ("updated_since is a date, not an instant", dict(ok_req, updated_since="2026-12-09"), ["updated_since"]),
        ("updated_since with +08:00 offset", dict(ok_req, updated_since="2026-12-09T08:00:00.000+08:00"), ["updated_since"]),
        ("Empty after_key", dict(ok_req, after_key=""), ["after_key"]),
        ("after_key with a leading space", dict(ok_req, after_key=" B"), ["after_key"]),
        ("limit 0", dict(ok_req, limit=0), ["limit"]),
        ("limit 1001", dict(ok_req, limit=1001), ["limit"]),
        ("updated_until before updated_since", dict(ok_req, updated_until="2026-12-08T00:00:00.000Z"), ["UNTIL_BEFORE_SINCE"]),
        ("updated_since is 30 February", dict(ok_req, updated_since="2026-02-30T00:00:00.000Z"), ["updated_since"]),
        ("Unknown parameter", dict(ok_req, page=2), ["page"]),
    ]:
        got = request_errors(p)
        check(name, got == expect, f"expected={expect} got={got}")
    two = [line(source_order_line_id="A", source_updated_at="2026-12-09T10:00:00.000Z"),
           line(source_order_line_id="B", source_updated_at="2026-12-09T10:00:00.000Z")]
    for name, nxt in [
        ("next.updated_at not an instant", {"updated_at": "2026-12-09 10:00", "key": "B"}),
        ("next.updated_at is 30 February", {"updated_at": "2026-02-30T10:00:00.000Z", "key": "B"}),
        ("next.key empty", {"updated_at": "2026-12-09T10:00:00.000Z", "key": ""}),
        ("next.key with a trailing space", {"updated_at": "2026-12-09T10:00:00.000Z", "key": "B "}),
        ("next with an extra field", {"updated_at": "2026-12-09T10:00:00.000Z", "key": "B", "page": 2}),
    ]:
        check(name + " is rejected", env_got(envelope("order_lines", two, next=nxt)) != [])

    section("7. Page rules")
    rows3 = [line(source_order_line_id=k, source_updated_at="2026-12-09T10:00:00.000Z") for k in ("A", "B", "C")]
    good = envelope("order_lines", rows3)
    for name, env, expect in [
        ("Page is valid", good, []),
        ("Empty page is valid", envelope("order_lines", []), []),
        ("Duplicate key in page", envelope("order_lines", [rows3[0], rows3[0], rows3[1]]), ["DUPLICATE_KEY_IN_PAGE"]),
        ("Rows out of order", envelope("order_lines", rows3[::-1]), ["NOT_ASCENDING"]),
        ("Count differs from rows", dict(good, count=2), ["COUNT_MISMATCH"]),
        ("Row after updated_until", envelope("order_lines", [line(source_order_line_id="Z", source_updated_at="2026-12-09T16:30:00.000Z")]), ["OUTSIDE_WINDOW"]),
        ("Row before updated_since", envelope("order_lines", [line(source_order_line_id="Z", source_updated_at="2026-12-08T10:00:00.000Z")]), ["OUTSIDE_WINDOW"]),
        ("next does not match last row", dict(good, next={"updated_at": "2026-12-09T10:00:00.000Z", "key": "A"}), ["NEXT_NOT_LAST_ROW"]),
        ("next set on an empty page", envelope("order_lines", [], next={"updated_at": "2026-12-09T10:00:00.000Z", "key": "A"}), ["NEXT_NOT_LAST_ROW"]),
        ("next matches last row", envelope("order_lines", rows3[:2], next={"updated_at": "2026-12-09T10:00:00.000Z", "key": "B"}), []),
    ]:
        got = page_errors(env) if env_got(env) == [] else ["ENVELOPE"]
        check(name, got == expect, f"expected={expect} got={got}")

    section("8. Cursor behaviour across pages")
    ts = "2026-12-09T10:00:00.000Z"
    data = [line(source_order_line_id=k, source_updated_at=t)
            for k, t in (("A", ts), ("B", ts), ("C", ts), ("D", "2026-12-09T10:01:00.000Z"))]
    since, until = "2026-12-09T09:00:00.000Z", "2026-12-09T15:59:00.000Z"
    envs = pull_all(data, "order_lines", since, until, 2)
    got = [r["source_order_line_id"] for e in envs for r in e["data"]]
    check("Two records with identical timestamp: both retrieved (A, B, C, D)", got == ["A", "B", "C", "D"], str(got))
    check("v1.0 timestamp-only cursor loses C (proves the defect)",
          [r["source_order_line_id"] for r in naive_pull(data, "order_lines", since, until, 2)] == ["A", "B", "D"])
    check("Pages are continuous, share one updated_until and end with next = null", sequence_errors(envs) == [], str(sequence_errors(envs)))
    check("Every page validates against the envelope schema", all(env_got(e) == [] and page_errors(e) == [] for e in envs))
    check("Empty source: one empty page, no cursor", [e["count"] for e in pull_all([], "order_lines", since, until, 2)] == [0])

    broken = json.loads(json.dumps(envs))
    broken[1]["updated_until"] = "2026-12-09T16:10:00.000Z"
    check("Changed updated_until between pages is detected", "UPDATED_UNTIL_CHANGED" in sequence_errors(broken))
    broken = json.loads(json.dumps(envs))
    broken[1]["after_key"] = "A"
    check("Broken cursor continuity is detected", "CURSOR_NOT_CONTINUOUS" in sequence_errors(broken))
    broken = json.loads(json.dumps(envs))
    broken[1]["data"].insert(0, broken[0]["data"][0])
    broken[1]["count"] += 1
    check("A row repeated on the next page is detected", "REPEATED_ROW" in sequence_errors(broken))
    check("A sequence that stops early is detected", sequence_errors(envs[:1]) == ["UNFINISHED"])

    tricky = ["9", "10", "B", "a", "Z", "_x", "1-2", "1-10", "ÿ"]
    rows = [line(source_order_line_id=k, source_updated_at=ts) for k in tricky]
    got = [r["source_order_line_id"] for e in pull_all(rows, "order_lines", since, until, 3) for r in e["data"]]
    check("Same timestamp, different line IDs: byte-order pagination", got == sorted(tricky, key=lambda s: s.encode()), str(got))
    check("Byte order is not locale or numeric order (10 before 9, B before a)",
          got.index("10") < got.index("9") and got.index("B") < got.index("a"))

    rng = random.Random(SEED_PAGING)
    pool = tricky + [f"L{i}" for i in range(40)]
    stamps = [shift("2026-12-09T10:00:00.000Z", m) for m in (0, 0, 0, 1, 1, 2, 5)]
    miss = 0
    for trial in range(300):
        keys = rng.sample(pool, rng.randint(0, 30))
        rows = [line(source_order_line_id=k, source_updated_at=rng.choice(stamps)) for k in keys]
        limit = rng.randint(1, 7)
        envs = pull_all(rows, "order_lines", since, until, limit)
        got = [r["source_order_line_id"] for e in envs for r in e["data"]]
        want = [r["source_order_line_id"] for r in sorted(rows, key=lambda r: sort_key("order_lines", r))]
        if got != want or sequence_errors(envs) or any(page_errors(e) for e in envs):
            miss += 1
    check("300 random datasets, page sizes 1 to 7: nothing missing, repeated or out of order", miss == 0, f"{miss} bad")

    section("9. Overlapping windows and idempotent loading")
    base_rows = [line(source_order_line_id="A", source_updated_at="2026-12-09T10:00:00.000Z", order_status="Pending"),
                 line(source_order_line_id="B", source_updated_at="2026-12-09T10:00:00.000Z", order_status="Pending"),
                 line(source_order_line_id="C", source_updated_at="2026-12-09T10:01:00.000Z")]
    store = {}
    sync1 = [r for e in pull_all(base_rows, "order_lines", since, until, 2) for r in e["data"]]
    upsert(store, "order_lines", sync1)
    cursor = {"updated_at": "2026-12-09T10:01:00.000Z", "key": "C"}
    b_new = line(source_order_line_id="B", source_updated_at="2026-12-09T10:03:00.000Z", order_status="Completed")
    e_late = line(source_order_line_id="E", source_updated_at="2026-12-09T10:00:30.000Z")
    later_rows = [base_rows[0], b_new, base_rows[2], e_late]
    start = shift(cursor["updated_at"], -5)
    sync2 = [r for e in pull_all(later_rows, "order_lines", start, until, 2) for r in e["data"]]
    changed = upsert(store, "order_lines", sync2)
    check("Overlap window re-delivers old rows without creating duplicates", len(store) == 4 and sorted(store) == ["A", "B", "C", "E"])
    check("Updated order status: newer record replaces the older one", store["B"]["order_status"] == "Completed")
    check("A row that committed late with an earlier timestamp is still caught (E)", "E" in store)
    check("Only changed rows count as changes (B and E, not A or C)", changed == 2, f"changed={changed}")
    cursor_only = [r["source_order_line_id"] for r in naive_pull(later_rows, "order_lines", cursor["updated_at"], until, 10)]
    check("Without the overlap, the late row E would be lost (proves why overlap exists)", "E" not in cursor_only, str(cursor_only))
    store2 = dict(store)
    upsert(store2, "order_lines", [base_rows[1]])
    check("An older version of a row never overwrites a newer one", store2["B"]["order_status"] == "Completed")
    check("Replaying the same batch twice changes nothing", upsert(store, "order_lines", sync2) == 0 and len(store) == 4)

    section("10. Cost not tracked: loading, reporting, never zero")
    D = Decimal
    pg = [line(source_order_id="P1", source_order_line_id="1", quantity=2, unit_price="1500.00",
               discount_amount="100.00", unit_cost="900.00", cost_basis="standard"),
          line(source_order_id="P2", source_order_line_id="2", quantity=1, unit_price="1000.00",
               discount_amount="0.00", unit_cost="400.00", cost_basis="standard")]
    kp = [line(source_order_id="K1", source_order_line_id="10", quantity=2, unit_price="1500.00",
               discount_amount="0.00", unit_cost=None, cost_basis="not_tracked", discount_basis="not_tracked"),
          line(source_order_id="K1", source_order_line_id="11", quantity=1, unit_price="580.00",
               discount_amount="0.00", unit_cost=None, cost_basis="not_tracked", discount_basis="not_tracked"),
          line(source_order_id="K2", source_order_line_id="12", quantity=3, unit_price="100.00",
               discount_amount="0.00", unit_cost=None, cost_basis="not_tracked", discount_basis="not_tracked")]
    check("Null-cost lines are valid records and valid inside an envelope",
          all(record_got("order_line", r) == [] for r in kp)
          and env_got(envelope("order_lines", kp)) == [])
    check("Null-cost lines carry no row-rule errors", all(row_errors(r, "ORG-001") == [] for r in kp))
    rk = cost_report({"KPOP": kp})
    ok = rk["orgs"]["KPOP"]
    check("Revenue, units and orders load without cost (3880.00, 6, 2)",
          (ok["revenue"], ok["units"], ok["orders"]) == (D("3880.00"), 6, 2), str(ok))
    check("Gross profit, COGS and margin are unavailable, not zero",
          ok["gross_profit"] is None and ok["cogs"] is None and ok["gross_margin"] is None)
    check("Cost status is not_tracked and coverage is 0", ok["cost_status"] == "not_tracked" and ok["cost_coverage"] == 0)
    as_zero = [dict(r, unit_cost="0.00", cost_basis="standard") for r in kp]
    rz = cost_report({"KPOP": as_zero})["orgs"]["KPOP"]
    check("Treating missing cost as 0.00 would show a false 100% margin (why zero is forbidden)",
          rz["gross_margin"] == D(1) and ok["gross_margin"] is None)
    rm = cost_report({"PSG": pg, "KPOP": kp})
    check("Company revenue includes the organization without cost (3900.00 + 3880.00)",
          rm["revenue"] == D("7780.00"), str(rm["revenue"]))
    check("Company units and orders include it (3 + 6 units, 2 + 2 orders)",
          (rm["units"], rm["orders"]) == (9, 4), f"{rm['units']} {rm['orders']}")
    check("Company gross profit uses only the organizations that have cost",
          rm["gross_profit"] == D("1700.00") and rm["orgs"]["PSG"]["gross_profit"] == D("1700.00"),
          str(rm["gross_profit"]))
    check("Company margin is computed on costed revenue only (1700 / 3900)",
          rm["gross_margin"] == D("1700.00") / D("3900.00"))
    check("Report names the organizations without full cost data", rm["orgs_without_full_cost"] == ["KPOP"])
    check("Company cost coverage is below 100% and is reported (3900 / 7780)",
          rm["cost_coverage"] == D("3900.00") / D("7780.00"), str(rm["cost_coverage"]))
    mixed = [pg[0], dict(pg[1], unit_cost=None, cost_basis="not_tracked")]
    rp = cost_report({"PSG": mixed})["orgs"]["PSG"]
    check("Partly costed organization: profit from costed lines only, status partial",
          rp["cost_status"] == "partial" and rp["gross_profit"] == D("1100.00")
          and rp["costed_revenue"] == D("2900.00") and rp["cost_coverage"] == D("2900.00") / D("3900.00"), str(rp))
    check("A real 0.00 cost counts as costed (differs from null)",
          cost_report({"X": [dict(pg[0], unit_cost="0.00")]})["orgs"]["X"]["gross_profit"] == D("2900.00"))
    check("No organization has cost: company profit and margin are unavailable",
          cost_report({"KPOP": kp})["gross_profit"] is None and cost_report({"KPOP": kp})["gross_margin"] is None)
    check("Empty input produces no division error", cost_report({"KPOP": []})["orgs"]["KPOP"]["revenue"] == 0)

    section("11. Discount basis: untracked is never a verified zero")
    rk = cost_report({"KPOP": kp})["orgs"]["KPOP"]
    check("Untracked discounts: organization labelled not_tracked and its sales before_discount_estimate",
          rk["discount_status"] == "not_tracked" and rk["net_sales_label"] == "before_discount_estimate")
    check("A tracked organization is labelled verified_net",
          cost_report({"PSG": pg})["orgs"]["PSG"]["net_sales_label"] == "verified_net")
    rmx = cost_report({"PSG": pg, "KPOP": kp})
    check("Company sales are labelled as including before-discount estimates, and KPOP is named",
          rmx["net_sales_label"] == "includes_before_discount_estimates" and rmx["orgs_without_discount_tracking"] == ["KPOP"])
    check("All organizations tracked: company sales are verified_net with no organization named",
          cost_report({"A": pg, "B": pg})["net_sales_label"] == "verified_net" and cost_report({"A": pg, "B": pg})["orgs_without_discount_tracking"] == [])
    pgz = [dict(pg[0], discount_amount="0.00")]
    check("A verified zero discount (tracked, 0.00) differs from an untracked zero in the report label",
          cost_report({"A": pgz})["orgs"]["A"]["discount_status"] == "tracked" and rk["discount_status"] == "not_tracked")
    mix = cost_report({"M": [pg[0], kp[0]]})["orgs"]["M"]
    check("Mixed lines inside one organization are reported as partial, not as verified", mix["discount_status"] == "partial" and mix["net_sales_label"] == "before_discount_estimate")

    section("12. Deleted or unknown products: revenue stays, rankings exclude them")
    gone = [dict(kp[0], source_product_id="KPOP-DELETED-PRODUCT", product_identity="deleted_or_unknown"),
            dict(kp[1], source_product_id="3"), dict(kp[2], source_product_id="3")]
    check("Placeholder line is a valid record", record_got("order_line", gone[0]) == [])
    check("Placeholder sales stay in organization revenue", cost_report({"KPOP": gone})["orgs"]["KPOP"]["revenue"] == D("3880.00"))
    rank = product_ranking(gone)
    check("Product ranking excludes the placeholder and ranks only real products", [p for p, _ in rank] == ["3"], str(rank))
    check("Ranking revenue for the real product is 580.00 + 300.00", rank[0][1] == D("880.00"))
    check("A line without product_identity counts as a known product", [p for p, _ in product_ranking([kp[0]])] == [kp[0]["source_product_id"]])

    total = len(RESULTS)
    failed = RESULTS.count(False)
    print(f"\n{total - failed} of {total} checks passed" + ("" if not failed else f", {failed} FAILED"))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
