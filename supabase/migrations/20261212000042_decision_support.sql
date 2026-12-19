-- Migration 42: decision support (Enterprise BI specification section 12; your brief: Executive Action Center and
-- Notification Center).
--
-- The path: warehouse data -> rules -> insights (with evidence) -> actions (owner, due date, decision) -> measured
-- outcome, with every step in an append-only event log and the audit log, and the people involved notified in-app.
--
--   decision.insight_rule   configurable rules: thresholds live in params, Super Admins change them (MFA, audited)
--   decision.insight        one row per detected condition; deduplicated by dedupe_key while it is active; a
--                           dismissed (false positive) condition is suppressed for params.suppress_days
--   decision.action         what management decided to do about it, with owner, due date, baseline and outcome
--   decision.action_event   append-only timeline of insights and actions
--   app.notification        per-person in-app notifications
--
-- Rules evaluate each store at ITS OWN latest sales day, so a store that stopped sending data is compared on the days
-- it has, and the separate data_stale rule says that its data is old. Nothing is ordered, paid or changed in any
-- store's systems: an action is a record of a human decision (spec 01 scope boundary).

create schema decision;
revoke all on schema decision from public;
grant usage on schema decision to authenticated, omnispace_worker;

-- ---------------------------------------------------------------- rules
create table decision.insight_rule (
  rule_code    text primary key check (rule_code ~ '^[a-z][a-z0-9_]{2,40}$'),
  rule_name    text not null,
  description  text not null,
  metric_code  text references reporting.metric_definition (metric_code) on delete restrict,
  audience     text not null check (audience in ('business','data')),
  params       jsonb not null default '{}'::jsonb check (jsonb_typeof(params) = 'object'),
  enabled      boolean not null default true,
  updated_at   timestamptz not null default now(),
  updated_by   uuid
);

insert into decision.insight_rule (rule_code, rule_name, description, metric_code, audience, params) values
('sales_drop', 'Sales dropped', 'Net sales over the last window are below the previous window by more than the threshold.',
 'net_sales', 'business', '{"window_days":28,"drop_pct":15,"high_drop_pct":30,"suppress_days":14}'),
('margin_drop', 'Gross margin fell', 'Gross margin over the last window is lower than the previous window by more than the threshold, in percentage points.',
 'gross_margin_pct', 'business', '{"window_days":28,"drop_pts":2,"high_drop_pts":5,"min_net_sales":10000,"suppress_days":14}'),
('category_margin_drop', 'Category margin fell', 'A category with a meaningful share of sales lost gross margin against the previous window.',
 'gross_margin_pct', 'business', '{"window_days":28,"drop_pts":5,"high_drop_pts":10,"min_share_pct":5,"suppress_days":14}'),
('stock_cover_low', 'Stock running out', 'Products that sold in the last 28 days have fewer days of cover left than the threshold at the latest stock count.',
 'days_of_cover', 'business', '{"demand_days":28,"min_cover_days":14,"suppress_days":7}'),
('excess_stock', 'Capital tied up in slow stock', 'Products whose stock would last longer than the threshold at the recent sales pace, or that did not sell at all.',
 'inventory_value', 'business', '{"demand_days":28,"max_cover_days":180,"min_share_pct":5,"suppress_days":30}'),
('target_pace', 'Behind monthly target', 'Month-to-date net sales are behind the pace needed to reach the monthly target.',
 'target_attainment_pct', 'business', '{"pace_pct":90,"high_pace_pct":75,"min_days":7,"suppress_days":7}'),
('data_stale', 'Store data is old', 'A store''s newest successful sync is older than the threshold, so its figures may be out of date.',
 'data_freshness_hours', 'data', '{"max_hours":26,"high_hours":72,"suppress_days":1}'),
('held_records', 'Records held back', 'Records from a store failed validation and are held in quarantine.',
 null, 'data', '{"min_records":1,"high_records":1000,"suppress_days":3}'),
('reconciliation_mismatch', 'Totals do not match the store', 'Daily totals loaded into the warehouse differ from the totals the store reported.',
 null, 'data', '{"min_days":1,"suppress_days":3}');

-- ---------------------------------------------------------------- insights
create table decision.insight (
  insight_id        bigint generated always as identity primary key,
  rule_code         text not null references decision.insight_rule (rule_code) on delete restrict,
  org_key           smallint not null references org.organization (org_key) on delete restrict,
  subject           text not null default 'store' check (length(subject) between 1 and 200),
  dedupe_key        text not null check (length(dedupe_key) between 3 and 300),
  title             text not null check (length(title) between 3 and 200),
  summary           text not null check (length(summary) between 3 and 1000),
  severity          text not null check (severity in ('critical','high','medium','low')),
  impact_php        numeric(16,2),
  evidence          jsonb not null default '{}'::jsonb,
  investigate       jsonb not null default '{}'::jsonb,   -- where to look next: {"view":"bridge", "org":"PSG", ...}
  status            text not null default 'open'
                      check (status in ('open','acknowledged','in_action','resolved','dismissed','cleared')),
  condition_active  boolean not null default true,
  detection_count   int not null default 1 check (detection_count >= 1),
  first_detected_at timestamptz not null default now(),
  last_detected_at  timestamptz not null default now(),
  status_changed_at timestamptz not null default now(),
  status_changed_by uuid,
  status_note       text check (status_note is null or length(status_note) <= 1000)
);
create unique index insight_active_dedupe on decision.insight (dedupe_key) where status in ('open','acknowledged','in_action');
create index insight_org_idx on decision.insight (org_key, status);
create index insight_status_idx on decision.insight (status, last_detected_at desc);

-- ---------------------------------------------------------------- actions
create table decision.action (
  action_id     bigint generated always as identity primary key,
  insight_id    bigint references decision.insight (insight_id) on delete restrict,
  org_key       smallint references org.organization (org_key) on delete restrict,
  title         text not null check (length(btrim(title)) between 3 and 200),
  description   text check (description is null or length(description) <= 4000),
  decision      text check (decision is null or length(decision) <= 4000),
  owner_id      uuid not null references app.profiles (id) on delete restrict,
  created_by    uuid not null,
  priority      text not null default 'medium' check (priority in ('high','medium','low')),
  due_date      date not null,
  status        text not null default 'open' check (status in ('open','in_progress','done','cancelled')),
  metric_code   text references reporting.metric_definition (metric_code) on delete restrict,
  baseline      jsonb,                -- {"value":..,"from":..,"to":..} captured when the action is created
  outcome       jsonb,                -- {"value":..,"from":..,"to":..,"change":..} measured when it is closed
  outcome_note  text check (outcome_note is null or length(outcome_note) <= 4000),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  closed_at     timestamptz,
  constraint action_closed check ((status in ('done','cancelled')) = (closed_at is not null))
);
create index action_owner_idx on decision.action (owner_id, status);
create index action_status_idx on decision.action (status, due_date);
create index action_insight_idx on decision.action (insight_id);

create table decision.action_event (
  event_id    bigint generated always as identity primary key,
  insight_id  bigint references decision.insight (insight_id) on delete restrict,
  action_id   bigint references decision.action (action_id) on delete restrict,
  actor_id    uuid,
  event_type  text not null check (event_type ~ '^[a-z_]{3,40}$'),
  note        text check (note is null or length(note) <= 4000),
  details     jsonb not null default '{}'::jsonb,
  occurred_at timestamptz not null default now(),
  constraint action_event_subject check (insight_id is not null or action_id is not null)
);
create index action_event_action_idx on decision.action_event (action_id, occurred_at);
create index action_event_insight_idx on decision.action_event (insight_id, occurred_at);
-- Money as people read it in a title or summary: the peso sign, thousands separators, a minus before the sign.
create function decision.php(p numeric, p_places int default 0)
returns text language sql immutable set search_path = '' as $$
  select case when p is null then 'no amount'
              else case when p < 0 then '-' else '' end || '₱' ||
                   to_char(round(abs(p), p_places), case when p_places > 0 then 'FM999,999,999,990.' || repeat('0', p_places) else 'FM999,999,999,990' end)
         end
$$;

create function decision.block_mutation() returns trigger language plpgsql set search_path = '' as $$
begin raise exception 'action_event is append-only (% blocked)', tg_op; end $$;
create trigger trg_action_event_append_only before update or delete or truncate on decision.action_event
  for each statement execute function decision.block_mutation();

-- ---------------------------------------------------------------- notifications
create table app.notification (
  notification_id bigint generated always as identity primary key,
  user_id         uuid not null references app.profiles (id) on delete cascade,
  kind            text not null check (kind ~ '^[a-z_]{3,40}$'),
  severity        text not null default 'info' check (severity in ('critical','high','medium','low','info')),
  title           text not null check (length(title) between 1 and 200),
  body            text check (body is null or length(body) <= 1000),
  link            text check (link is null or link ~ '^/[A-Za-z0-9/_?=&%.-]*$'),   -- in-app paths only, never a full URL
  entity_type     text,
  entity_id       text,
  dedupe_key      text,
  created_at      timestamptz not null default now(),
  read_at         timestamptz
);
create index notification_user_idx on app.notification (user_id, created_at desc);
create unique index notification_dedupe on app.notification (user_id, dedupe_key) where dedupe_key is not null;

-- ---------------------------------------------------------------- access
alter table decision.insight_rule enable row level security;
alter table decision.insight enable row level security;
alter table decision.action enable row level security;
alter table decision.action_event enable row level security;
alter table app.notification enable row level security;
grant select on decision.insight_rule, decision.insight, decision.action, decision.action_event to authenticated;
grant select on app.notification to authenticated;
create policy active_read on decision.insight_rule for select to authenticated using ((select app.is_active()));
create policy org_read on decision.insight for select to authenticated using ((select app.can_see_org(org_key)));
create policy org_read on decision.action for select to authenticated
  using ((select app.is_active()) and (org_key is null or (select app.can_see_org(org_key))));
create policy org_read on decision.action_event for select to authenticated
  using ((select app.is_active()) and (
    exists (select 1 from decision.insight i where i.insight_id = action_event.insight_id and (select app.can_see_org(i.org_key)))
    or exists (select 1 from decision.action a where a.action_id = action_event.action_id and (a.org_key is null or (select app.can_see_org(a.org_key))))));
create policy own_read on app.notification for select to authenticated
  using (user_id = (select auth.uid()) and (select app.is_active()));
-- No insert, update or delete grants: every change goes through the functions below.

-- ---------------------------------------------------------------- helpers
-- Notify a set of people (deduplicated per person when a key is given).
create function decision.notify(p_users uuid[], p_kind text, p_severity text, p_title text, p_body text, p_link text,
                                p_entity_type text, p_entity_id text, p_dedupe text default null) returns int
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  insert into app.notification (user_id, kind, severity, title, body, link, entity_type, entity_id, dedupe_key)
  select u, p_kind, p_severity, left(p_title, 200), left(p_body, 1000), p_link, p_entity_type, p_entity_id, p_dedupe
    from (select distinct unnest(p_users) as u) x
   where u is not null and exists (select 1 from app.profiles p where p.id = x.u and p.is_active and p.archived_at is null)
  on conflict (user_id, dedupe_key) where dedupe_key is not null do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- Who hears about an insight: business insights go to Executives and Super Admins, data insights to Super Admins.
create function decision.audience_users(p_audience text) returns uuid[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(id), '{}') from app.profiles
   where is_active and archived_at is null and (role = 'super_admin' or (p_audience = 'business' and role = 'executive')) $$;

create function decision.log(p_insight bigint, p_action bigint, p_type text, p_note text, p_details jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = '' as $$
  insert into decision.action_event (insight_id, action_id, actor_id, event_type, note, details)
  values (p_insight, p_action, (select auth.uid()), p_type, p_note, coalesce(p_details, '{}'::jsonb)) $$;

-- The latest day with Completed sales for a store (the anchor of every business rule).
create function decision.last_sales_day(p_org smallint) returns date
language sql stable security definer set search_path = '' as $$
  select max(full_date) from reporting.v_daily_kpis where org_key = p_org and orders > 0 $$;

-- A metric for one store over a date range, from summed amounts (used for action baselines and outcomes).
create function decision.metric_value(p_metric text, p_org smallint, p_from date, p_to date) returns numeric
language plpgsql stable security definer set search_path = '' as $$
declare v numeric;
begin
  if p_metric in ('net_sales','gross_profit','gross_margin_pct','orders','avg_order_value','return_rate_pct','refunds') then
    select case p_metric
             when 'net_sales' then sum(net_sales_after_returns_php)
             when 'gross_profit' then sum(gross_profit_after_returns_php)
             when 'gross_margin_pct' then round(100 * sum(gross_profit_after_returns_php) / nullif(sum(net_sales_costed_after_returns_php), 0), 2)
             when 'orders' then sum(orders)
             when 'avg_order_value' then round(sum(net_sales_after_returns_php) / nullif(sum(orders), 0), 2)
             when 'return_rate_pct' then round(100 * sum(returned_units)::numeric / nullif(sum(units), 0), 2)
             when 'refunds' then sum(refund_php) end
      into v from reporting.v_daily_kpis where org_key = p_org and full_date between p_from and p_to;
  elsif p_metric = 'inventory_value' then
    select sum(inventory_value_php) into v from reporting.v_inventory_current where org_key = p_org;
  elsif p_metric = 'days_of_cover' then
    select round(sum(greatest(quantity_on_hand - coalesce(quantity_reserved, 0), 0))::numeric / nullif(sum(units_sold_30d) / 30.0, 0), 1)
      into v from reporting.v_inventory_current where org_key = p_org;
  elsif p_metric = 'data_freshness_hours' then
    select round(extract(epoch from (now() - max(b.finished_at))) / 3600, 1) into v
      from integration.sync_batch b where b.org_key = p_org and b.status in ('succeeded','partial');
  elsif p_metric = 'target_attainment_pct' then
    select round(100 * sum(actual) / nullif(sum(target_amount_php), 0), 1) into v
      from reporting.v_target_vs_actual where org_key = p_org and metric = 'net_sales'
       and target_month_key between to_char(p_from, 'YYYYMM')::int * 100 + 1 and to_char(p_to, 'YYYYMM')::int * 100 + 1;
  else
    v := null;
  end if;
  return v;
end $$;

-- ---------------------------------------------------------------- rule evaluation
-- Evaluates every enabled rule and returns the signals as a jsonb array:
-- [{rule_code, org_key, subject, title, summary, severity, impact_php, evidence, investigate}]
create function decision.signals() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  out jsonb := '[]'::jsonb; o record; ru record; p jsonb; L date; w int; c record; pr record; v jsonb;
  drop_pct numeric; m1 numeric; m0 numeric; x record; n int; tot numeric;
begin
  for o in select org_key, org_code, org_name from org.organization where registry_status <> 'pending' order by org_code loop
    L := decision.last_sales_day(o.org_key);

    -- sales_drop
    select * into ru from decision.insight_rule where rule_code = 'sales_drop' and enabled;
    if found and L is not null then
      p := ru.params; w := (p ->> 'window_days')::int;
      select coalesce(sum(net_sales_after_returns_php) filter (where full_date between L - w + 1 and L), 0) as cur,
             coalesce(sum(net_sales_after_returns_php) filter (where full_date between L - 2 * w + 1 and L - w), 0) as prev,
             min(full_date) filter (where orders > 0) as first_day
        into c from reporting.v_daily_kpis where org_key = o.org_key and full_date between L - 2 * w + 1 and L;
      if c.prev > 0 and c.first_day <= L - 2 * w + 1 + 2 then
        drop_pct := round(100 * (c.cur - c.prev) / c.prev, 1);
        if drop_pct <= -(p ->> 'drop_pct')::numeric then
          out := out || jsonb_build_object('rule_code', 'sales_drop', 'org_key', o.org_key, 'subject', 'store',
            'title', format('%s net sales down %s%%', o.org_name, abs(drop_pct)),
            'summary', format('Net sales in the %s days to %s were %s against %s in the %s days before.', w, to_char(L, 'DD Mon'),
                              decision.php(c.cur), decision.php(c.prev), w),
            'severity', case when drop_pct <= -(p ->> 'high_drop_pct')::numeric then 'high' else 'medium' end,
            'impact_php', round(c.prev - c.cur, 2),
            'evidence', jsonb_build_object('current', c.cur, 'previous', c.prev, 'change_pct', drop_pct,
                          'current_from', L - w + 1, 'current_to', L, 'previous_from', L - 2 * w + 1, 'previous_to', L - w),
            'investigate', jsonb_build_object('view', 'bridge', 'org', o.org_code, 'from', L - w + 1, 'to', L,
                          'prev_from', L - 2 * w + 1, 'prev_to', L - w, 'group_by', 'category'));
        end if;
      end if;
    end if;

    -- margin_drop
    select * into ru from decision.insight_rule where rule_code = 'margin_drop' and enabled;
    if found and L is not null then
      p := ru.params; w := (p ->> 'window_days')::int;
      select sum(gross_profit_after_returns_php) filter (where full_date between L - w + 1 and L) as gp1,
             sum(net_sales_costed_after_returns_php) filter (where full_date between L - w + 1 and L) as ns1,
             sum(gross_profit_after_returns_php) filter (where full_date between L - 2 * w + 1 and L - w) as gp0,
             sum(net_sales_costed_after_returns_php) filter (where full_date between L - 2 * w + 1 and L - w) as ns0,
             min(full_date) filter (where orders > 0) as first_day
        into c from reporting.v_daily_kpis where org_key = o.org_key and full_date between L - 2 * w + 1 and L;
      if c.ns1 >= (p ->> 'min_net_sales')::numeric and c.ns0 >= (p ->> 'min_net_sales')::numeric and c.first_day <= L - 2 * w + 3 then
        m1 := round(100 * c.gp1 / c.ns1, 2); m0 := round(100 * c.gp0 / c.ns0, 2);
        if m0 - m1 >= (p ->> 'drop_pts')::numeric then
          out := out || jsonb_build_object('rule_code', 'margin_drop', 'org_key', o.org_key, 'subject', 'store',
            'title', format('%s gross margin down %s points', o.org_name, round(m0 - m1, 1)),
            'summary', format('Gross margin was %s%% in the %s days to %s, against %s%% before. At current sales that is about %s in gross profit.',
                              m1, w, to_char(L, 'DD Mon'), m0, decision.php((m0 - m1) / 100 * c.ns1)),
            'severity', case when m0 - m1 >= (p ->> 'high_drop_pts')::numeric then 'high' else 'medium' end,
            'impact_php', round((m0 - m1) / 100 * c.ns1, 2),
            'evidence', jsonb_build_object('current_margin_pct', m1, 'previous_margin_pct', m0, 'current_gross_profit', c.gp1,
                          'previous_gross_profit', c.gp0, 'current_from', L - w + 1, 'current_to', L,
                          'previous_from', L - 2 * w + 1, 'previous_to', L - w),
            'investigate', jsonb_build_object('view', 'bridge', 'org', o.org_code, 'from', L - w + 1, 'to', L,
                          'prev_from', L - 2 * w + 1, 'prev_to', L - w, 'group_by', 'category'));
        end if;
      end if;
    end if;

    -- category_margin_drop
    select * into ru from decision.insight_rule where rule_code = 'category_margin_drop' and enabled;
    if found and L is not null then
      p := ru.params; w := (p ->> 'window_days')::int;
      select sum(net_sales_php) into tot from reporting.v_sales_lines where org_key = o.org_key and full_date between L - w + 1 and L;
      for x in
        with s as (
          select category,
                 sum(gross_profit_php) filter (where full_date >= L - w + 1) as gp1,
                 sum(net_sales_php) filter (where full_date >= L - w + 1 and unit_cost is not null) as ns1,
                 sum(net_sales_php) filter (where full_date >= L - w + 1) as all1,
                 sum(gross_profit_php) filter (where full_date <= L - w) as gp0,
                 sum(net_sales_php) filter (where full_date <= L - w and unit_cost is not null) as ns0
            from reporting.v_sales_lines where org_key = o.org_key and full_date between L - 2 * w + 1 and L group by category),
        r as (
          select category,
                 coalesce(sum(refund_php) filter (where full_date >= L - w + 1), 0) - coalesce(sum(cost_reversal_php) filter (where full_date >= L - w + 1), 0) as rn1,
                 coalesce(sum(refund_php) filter (where full_date <= L - w), 0) - coalesce(sum(cost_reversal_php) filter (where full_date <= L - w), 0) as rn0,
                 coalesce(sum(refund_php) filter (where full_date >= L - w + 1), 0) as rf1,
                 coalesce(sum(refund_php) filter (where full_date <= L - w), 0) as rf0
            from reporting.v_return_lines where org_key = o.org_key and full_date between L - 2 * w + 1 and L group by category)
        select s.category, s.all1,
               round(100 * (s.gp1 - coalesce(r.rn1, 0)) / nullif(s.ns1 - coalesce(r.rf1, 0), 0), 2) as m1,
               round(100 * (s.gp0 - coalesce(r.rn0, 0)) / nullif(s.ns0 - coalesce(r.rf0, 0), 0), 2) as m0,
               s.ns1 - coalesce(r.rf1, 0) as ns1
          from s left join r using (category)
      loop
        continue when tot is null or tot <= 0 or x.all1 is null or 100 * x.all1 / tot < (p ->> 'min_share_pct')::numeric
                   or x.m1 is null or x.m0 is null or x.m0 - x.m1 < (p ->> 'drop_pts')::numeric;
        out := out || jsonb_build_object('rule_code', 'category_margin_drop', 'org_key', o.org_key, 'subject', x.category,
          'title', format('%s: %s margin down %s points', o.org_name, x.category, round(x.m0 - x.m1, 1)),
          'summary', format('%s made a %s%% gross margin in the %s days to %s, against %s%% before. It is %s%% of the store''s sales.',
                            x.category, x.m1, w, to_char(L, 'DD Mon'), x.m0, round(100 * x.all1 / tot, 1)),
          'severity', case when x.m0 - x.m1 >= (p ->> 'high_drop_pts')::numeric then 'high' else 'medium' end,
          'impact_php', round((x.m0 - x.m1) / 100 * x.ns1, 2),
          'evidence', jsonb_build_object('category', x.category, 'current_margin_pct', x.m1, 'previous_margin_pct', x.m0,
                        'share_of_sales_pct', round(100 * x.all1 / tot, 1), 'current_from', L - w + 1, 'current_to', L,
                        'previous_from', L - 2 * w + 1, 'previous_to', L - w),
          'investigate', jsonb_build_object('view', 'bridge', 'org', o.org_code, 'from', L - w + 1, 'to', L,
                        'prev_from', L - 2 * w + 1, 'prev_to', L - w, 'group_by', 'subcategory',
                        'filters', jsonb_build_object('category', jsonb_build_array(x.category))));
      end loop;
    end if;

    -- stock_cover_low and excess_stock (latest snapshot; demand over the 28 days ending on the snapshot)
    for ru in select * from decision.insight_rule where rule_code in ('stock_cover_low','excess_stock') and enabled loop
      p := ru.params;
      with inv as (
        select i.product_name, greatest(i.quantity_on_hand - coalesce(i.quantity_reserved, 0), 0) as avail,
               i.units_sold_30d, i.inventory_value_php, i.snapshot_date,
               case when i.units_sold_30d > 0 then round(greatest(i.quantity_on_hand - coalesce(i.quantity_reserved, 0), 0) / (i.units_sold_30d / 30.0), 1) end as cover
          from reporting.v_inventory_current i where i.org_key = o.org_key),
      flagged as (
        select * from inv
         where (ru.rule_code = 'stock_cover_low' and units_sold_30d > 0 and cover < (p ->> 'min_cover_days')::numeric)
            or (ru.rule_code = 'excess_stock' and avail > 0 and coalesce(inventory_value_php, 0) > 0
                and (cover is null or cover > (p ->> 'max_cover_days')::numeric)))
      select count(*) as n, coalesce(sum(inventory_value_php), 0) as value, max(snapshot_date) as snap,
             count(*) filter (where avail = 0) as out_of_stock,
             (select coalesce(sum(inventory_value_php), 0) from inv) as all_value,
             (select jsonb_agg(jsonb_build_object('product', product_name, 'available', avail, 'sold_30d', units_sold_30d,
                                                  'days_of_cover', cover, 'value', inventory_value_php)
                               order by case when ru.rule_code = 'stock_cover_low' then cover else -coalesce(inventory_value_php, 0) end nulls last)
                from (select * from flagged order by case when ru.rule_code = 'stock_cover_low' then cover else -coalesce(inventory_value_php, 0) end nulls last limit 8) t) as items
        into x from flagged;
      continue when x.n = 0;
      if ru.rule_code = 'stock_cover_low' then
        out := out || jsonb_build_object('rule_code', 'stock_cover_low', 'org_key', o.org_key, 'subject', 'store',
          'title', format('%s: %s selling products are running out', o.org_name, x.n),
          'summary', format('At the stock count of %s, %s products that sold in the last 30 days have under %s days of stock left; %s are already out.',
                            to_char(x.snap, 'DD Mon'), x.n, p ->> 'min_cover_days', x.out_of_stock),
          'severity', case when x.out_of_stock > 0 then 'high' else 'medium' end, 'impact_php', null,
          'evidence', jsonb_build_object('snapshot_date', x.snap, 'products', x.n, 'out_of_stock', x.out_of_stock, 'top', x.items),
          'investigate', jsonb_build_object('view', 'stock', 'org', o.org_code, 'filter', 'low_cover'));
      elsif x.all_value > 0 and 100 * x.value / x.all_value >= (p ->> 'min_share_pct')::numeric then
        out := out || jsonb_build_object('rule_code', 'excess_stock', 'org_key', o.org_key, 'subject', 'store',
          'title', format('%s: %s tied up in slow stock', o.org_name, decision.php(x.value)),
          'summary', format('%s products would last over %s days at the recent pace, or did not sell at all. They hold %s%% of the store''s stock value.',
                            x.n, p ->> 'max_cover_days', round(100 * x.value / x.all_value, 1)),
          'severity', case when 100 * x.value / x.all_value >= 25 then 'high' else 'medium' end, 'impact_php', round(x.value, 2),
          'evidence', jsonb_build_object('snapshot_date', x.snap, 'products', x.n, 'value', x.value,
                        'share_of_stock_value_pct', round(100 * x.value / x.all_value, 1), 'top', x.items),
          'investigate', jsonb_build_object('view', 'stock', 'org', o.org_code, 'filter', 'slow'));
      end if;
    end loop;

    -- target_pace (the month of the store's latest sales day)
    select * into ru from decision.insight_rule where rule_code = 'target_pace' and enabled;
    if found and L is not null then
      p := ru.params;
      select t.target_amount_php as target, coalesce(sum(k.net_sales_after_returns_php), 0) as actual,
             extract(day from L)::int as days_done,
             extract(day from (date_trunc('month', L) + interval '1 month - 1 day'))::int as days_in_month
        into c
        from core.fact_targets t
        left join reporting.v_daily_kpis k on k.org_key = t.org_key and k.full_date between date_trunc('month', L)::date and L
       where t.org_key = o.org_key and t.metric = 'net_sales' and t.target_month_key = to_char(L, 'YYYYMM')::int * 100 + 1
       group by t.target_amount_php;
      if found and c.target > 0 and c.days_done >= (p ->> 'min_days')::int then
        m1 := round(100 * c.actual / (c.target * c.days_done / c.days_in_month), 1);
        if m1 < (p ->> 'pace_pct')::numeric then
          out := out || jsonb_build_object('rule_code', 'target_pace', 'org_key', o.org_key, 'subject', to_char(L, 'YYYY-MM'),
            'title', format('%s is behind its %s target', o.org_name, to_char(L, 'FMMonth')),
            'summary', format('%s of the %s net sales target is done after %s of %s days: %s%% of the pace needed.',
                              decision.php(c.actual), decision.php(c.target), c.days_done, c.days_in_month, m1),
            'severity', case when m1 < (p ->> 'high_pace_pct')::numeric then 'high' else 'medium' end,
            'impact_php', round(c.target - c.actual * c.days_in_month / c.days_done, 2),
            'evidence', jsonb_build_object('target', c.target, 'actual', c.actual, 'days_done', c.days_done,
                          'days_in_month', c.days_in_month, 'pace_pct', m1, 'month', to_char(L, 'YYYY-MM')),
            'investigate', jsonb_build_object('view', 'bridge', 'org', o.org_code, 'from', date_trunc('month', L)::date, 'to', L,
                          'group_by', 'category'));
        end if;
      end if;
    end if;

    -- data_stale
    select * into ru from decision.insight_rule where rule_code = 'data_stale' and enabled;
    if found then
      p := ru.params;
      select max(b.finished_at) as last_ok into c from integration.sync_batch b
       where b.org_key = o.org_key and b.status in ('succeeded','partial');
      if c.last_ok is not null and now() - c.last_ok > make_interval(hours => (p ->> 'max_hours')::int) then
        m1 := round(extract(epoch from (now() - c.last_ok)) / 3600, 1);
        out := out || jsonb_build_object('rule_code', 'data_stale', 'org_key', o.org_key, 'subject', 'store',
          'title', format('%s data is %s hours old', o.org_name, round(m1)),
          'summary', format('The newest successful sync from %s finished %s hours ago. Its figures stop at %s.',
                            o.org_name, round(m1), coalesce(to_char(L, 'DD Mon YYYY'), 'no sales day')),
          'severity', case when m1 >= (p ->> 'high_hours')::numeric then 'high' else 'medium' end, 'impact_php', null,
          'evidence', jsonb_build_object('last_success_at', c.last_ok, 'hours', m1, 'last_sales_day', L),
          'investigate', jsonb_build_object('view', 'integration', 'org', o.org_code));
      end if;
    end if;

    -- held_records
    select * into ru from decision.insight_rule where rule_code = 'held_records' and enabled;
    if found then
      p := ru.params;
      select count(*) as n, min(q.received_at) as oldest into c from integration.quarantine_record q
       where q.org_key = o.org_key and q.status = 'open';
      if c.n >= (p ->> 'min_records')::int then
        out := out || jsonb_build_object('rule_code', 'held_records', 'org_key', o.org_key, 'subject', 'store',
          'title', format('%s: %s records held back', o.org_name, to_char(c.n, 'FM999,999,990')),
          'summary', format('%s records from %s failed validation and are not in the figures. The oldest has waited since %s.',
                            to_char(c.n, 'FM999,999,990'), o.org_name, to_char(c.oldest, 'DD Mon YYYY')),
          'severity', case when c.n >= (p ->> 'high_records')::int then 'high' else 'medium' end, 'impact_php', null,
          'evidence', jsonb_build_object('records', c.n, 'oldest', c.oldest),
          'investigate', jsonb_build_object('view', 'integration', 'org', o.org_code, 'section', 'quarantine'));
      end if;
    end if;

    -- reconciliation_mismatch
    select * into ru from decision.insight_rule where rule_code = 'reconciliation_mismatch' and enabled;
    if found then
      p := ru.params;
      select count(*) as n, min(r.control_date) as first_day, max(r.control_date) as last_day,
             coalesce(sum(abs(r.diff_net_sales)), 0) as diff
        into c from integration.reconciliation r where r.org_key = o.org_key and r.status = 'mismatch';
      if c.n >= (p ->> 'min_days')::int then
        out := out || jsonb_build_object('rule_code', 'reconciliation_mismatch', 'org_key', o.org_key, 'subject', 'store',
          'title', format('%s: totals differ on %s days', o.org_name, c.n),
          'summary', format('On %s days between %s and %s the warehouse totals differ from %s''s own totals by %s in all.',
                            c.n, to_char(c.first_day, 'DD Mon YYYY'), to_char(c.last_day, 'DD Mon YYYY'), o.org_name,
                            decision.php(c.diff, 2)),
          'severity', 'medium', 'impact_php', round(c.diff, 2),
          'evidence', jsonb_build_object('days', c.n, 'first_day', c.first_day, 'last_day', c.last_day, 'difference', c.diff),
          'investigate', jsonb_build_object('view', 'integration', 'org', o.org_code, 'section', 'reconciliation'));
      end if;
    end if;
  end loop;
  return out;
end $$;

-- Merge the signals into decision.insight: refresh active ones, open new ones (unless a dismissal suppresses them),
-- mark active ones whose condition has gone, notify the audience about new high and critical insights, and remind
-- owners of actions that are due tomorrow or overdue (once per action and day).
create function decision.evaluate() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  sig jsonb; s jsonb; v_key text; v_rule record; v_id bigint; n_new int := 0; n_upd int := 0; n_clear int := 0; n_sup int := 0;
  v_keys text[] := '{}'; r record; v_org text;
begin
  sig := decision.signals();
  for s in select value from jsonb_array_elements(sig) loop
    select org_code into v_org from org.organization where org_key = (s ->> 'org_key')::smallint;
    v_key := (s ->> 'rule_code') || ':' || v_org || ':' || (s ->> 'subject');
    v_keys := v_keys || v_key;
    select * into v_rule from decision.insight_rule where rule_code = s ->> 'rule_code';
    update decision.insight set
        title = s ->> 'title', summary = s ->> 'summary', evidence = s -> 'evidence', investigate = s -> 'investigate',
        impact_php = (s ->> 'impact_php')::numeric, last_detected_at = now(), detection_count = detection_count + 1,
        condition_active = true,
        severity = case when array_position(array['low','medium','high','critical'], s ->> 'severity')
                             > array_position(array['low','medium','high','critical'], severity) then s ->> 'severity' else severity end
      where dedupe_key = v_key and status in ('open','acknowledged','in_action')
      returning insight_id into v_id;
    if v_id is not null then n_upd := n_upd + 1; continue; end if;
    if exists (select 1 from decision.insight where dedupe_key = v_key and status = 'dismissed'
                and status_changed_at > now() - make_interval(days => coalesce((v_rule.params ->> 'suppress_days')::int, 14))) then
      n_sup := n_sup + 1; continue;
    end if;
    insert into decision.insight (rule_code, org_key, subject, dedupe_key, title, summary, severity, impact_php, evidence, investigate)
    values (s ->> 'rule_code', (s ->> 'org_key')::smallint, s ->> 'subject', v_key, s ->> 'title', s ->> 'summary', s ->> 'severity',
            (s ->> 'impact_php')::numeric, s -> 'evidence', s -> 'investigate')
    returning insight_id into v_id;
    n_new := n_new + 1;
    perform decision.log(v_id, null, 'detected', null, jsonb_build_object('severity', s ->> 'severity', 'rule', s ->> 'rule_code'));
    if s ->> 'severity' in ('high','critical') then
      perform decision.notify(decision.audience_users(v_rule.audience), 'insight', s ->> 'severity', s ->> 'title', s ->> 'summary',
        '/action-center?insight=' || v_id, 'insight', v_id::text, 'insight:' || v_id);
    end if;
  end loop;

  -- conditions that are no longer detected (only for rules that were evaluated, i.e. enabled)
  for r in select i.* from decision.insight i join decision.insight_rule ru on ru.rule_code = i.rule_code and ru.enabled
            where i.status in ('open','acknowledged','in_action') and i.condition_active and not (i.dedupe_key = any (v_keys)) loop
    if r.status = 'in_action' then
      update decision.insight set condition_active = false where insight_id = r.insight_id;
    else
      update decision.insight set status = 'cleared', condition_active = false, status_changed_at = now(), status_changed_by = null,
             status_note = 'The condition is no longer detected.'
       where insight_id = r.insight_id;
    end if;
    perform decision.log(r.insight_id, null, 'condition_cleared', null, '{}'::jsonb);
    n_clear := n_clear + 1;
  end loop;

  -- reminders for actions due tomorrow or overdue
  for r in select a.* from decision.action a where a.status in ('open','in_progress') and a.due_date <= (now() at time zone 'Asia/Manila')::date + 1 loop
    perform decision.notify(array[r.owner_id], 'action_due', case when r.due_date < (now() at time zone 'Asia/Manila')::date then 'high' else 'medium' end,
      case when r.due_date < (now() at time zone 'Asia/Manila')::date then 'Overdue: ' else 'Due tomorrow: ' end || r.title,
      'Due on ' || to_char(r.due_date, 'DD Mon YYYY') || '.', '/action-center?action=' || r.action_id, 'action', r.action_id::text,
      'action_due:' || r.action_id || ':' || ((now() at time zone 'Asia/Manila')::date)::text);
  end loop;

  return jsonb_build_object('signals', jsonb_array_length(sig), 'new', n_new, 'refreshed', n_upd, 'cleared', n_clear, 'suppressed', n_sup);
end $$;

revoke all on function decision.notify(uuid[], text, text, text, text, text, text, text, text), decision.audience_users(text),
  decision.log(bigint, bigint, text, text, jsonb), decision.last_sales_day(smallint),
  decision.metric_value(text, smallint, date, date), decision.signals(), decision.evaluate(), decision.php(numeric, int)
  from public, anon, authenticated;
grant execute on function decision.evaluate() to omnispace_worker;

-- ---------------------------------------------------------------- what people call (api)
create function decision.require_member() returns uuid
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then raise exception 'UNAUTHENTICATED' using errcode = 'PT401'; end if;
  if not app.is_active() then raise exception 'FORBIDDEN' using errcode = 'PT403'; end if;
  return auth.uid();
end $$;
revoke all on function decision.require_member() from public, anon, authenticated;

create function api.insight_acknowledge(p_insight_id bigint, p_note text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := decision.require_member(); i record;
begin
  select * into i from decision.insight where insight_id = p_insight_id for update;
  if not found or not app.can_see_org(i.org_key) then raise exception 'INSIGHT_NOT_FOUND' using errcode = 'PT404'; end if;
  if i.status <> 'open' then raise exception 'INVALID_TRANSITION' using errcode = 'PT409'; end if;
  update decision.insight set status = 'acknowledged', status_changed_at = now(), status_changed_by = v_uid, status_note = left(p_note, 1000)
   where insight_id = p_insight_id;
  perform decision.log(p_insight_id, null, 'acknowledged', left(p_note, 1000));
  perform audit.write_event('insight.acknowledged', 'decision.insight', p_insight_id::text, i.org_key);
end $$;

create function api.insight_dismiss(p_insight_id bigint, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := decision.require_member(); i record;
begin
  if p_reason is null or length(btrim(p_reason)) < 3 then raise exception 'REASON_REQUIRED' using errcode = 'PT400'; end if;
  select * into i from decision.insight where insight_id = p_insight_id for update;
  if not found or not app.can_see_org(i.org_key) then raise exception 'INSIGHT_NOT_FOUND' using errcode = 'PT404'; end if;
  if i.status not in ('open','acknowledged') then raise exception 'INVALID_TRANSITION' using errcode = 'PT409'; end if;
  update decision.insight set status = 'dismissed', status_changed_at = now(), status_changed_by = v_uid, status_note = left(btrim(p_reason), 1000)
   where insight_id = p_insight_id;
  perform decision.log(p_insight_id, null, 'dismissed_false_positive', left(btrim(p_reason), 1000));
  perform audit.write_event('insight.dismissed', 'decision.insight', p_insight_id::text, i.org_key, 'success',
    jsonb_build_object('reason', left(btrim(p_reason), 1000), 'rule', i.rule_code));
end $$;

-- Create an action, optionally from an insight. The baseline is the metric over the insight's current window (or
-- the store's last 28 days) at the moment of the decision.
create function api.action_create(
  p_title text, p_owner_id uuid, p_due_date date, p_insight_id bigint default null, p_description text default null,
  p_priority text default 'medium', p_metric_code text default null, p_org_code text default null
) returns bigint
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := decision.require_member(); i record; v_org smallint; v_metric text; v_from date; v_to date; v_id bigint; v_base jsonb;
begin
  if p_title is null or length(btrim(p_title)) not between 3 and 200 then raise exception 'BAD_TITLE' using errcode = 'PT400'; end if;
  if p_due_date is null or p_due_date < (now() at time zone 'Asia/Manila')::date then raise exception 'BAD_DUE_DATE' using errcode = 'PT400'; end if;
  if p_priority not in ('high','medium','low') then raise exception 'BAD_PRIORITY' using errcode = 'PT400'; end if;
  if not exists (select 1 from app.profiles where id = p_owner_id and is_active and archived_at is null) then
    raise exception 'BAD_OWNER' using errcode = 'PT400';
  end if;
  if p_insight_id is not null then
    select * into i from decision.insight where insight_id = p_insight_id for update;
    if not found or not app.can_see_org(i.org_key) then raise exception 'INSIGHT_NOT_FOUND' using errcode = 'PT404'; end if;
    if i.status not in ('open','acknowledged','in_action') then raise exception 'INVALID_TRANSITION' using errcode = 'PT409'; end if;
    v_org := i.org_key;
    v_metric := coalesce(p_metric_code, (select metric_code from decision.insight_rule where rule_code = i.rule_code));
    v_from := coalesce((i.evidence ->> 'current_from')::date, decision.last_sales_day(v_org) - 27);
    v_to := coalesce((i.evidence ->> 'current_to')::date, decision.last_sales_day(v_org));
  else
    if p_org_code is not null then
      select org_key into v_org from org.organization where org_code = p_org_code;
      if v_org is null or not app.can_see_org(v_org) then raise exception 'UNKNOWN_ORGANIZATION' using errcode = 'PT404'; end if;
    end if;
    v_metric := p_metric_code;
    if v_org is not null then v_to := decision.last_sales_day(v_org); v_from := v_to - 27; end if;
  end if;
  if v_metric is not null and not exists (select 1 from reporting.metric_definition where metric_code = v_metric) then
    raise exception 'UNKNOWN_METRIC' using errcode = 'PT400';
  end if;
  if v_metric is not null and v_org is not null then
    v_base := jsonb_build_object('value', decision.metric_value(v_metric, v_org, v_from, v_to), 'from', v_from, 'to', v_to,
                                 'measured_at', now());
  end if;
  insert into decision.action (insight_id, org_key, title, description, owner_id, created_by, priority, due_date, metric_code, baseline)
  values (p_insight_id, v_org, btrim(p_title), left(p_description, 4000), p_owner_id, v_uid, p_priority, p_due_date, v_metric, v_base)
  returning action_id into v_id;
  if p_insight_id is not null and i.status <> 'in_action' then
    update decision.insight set status = 'in_action', status_changed_at = now(), status_changed_by = v_uid where insight_id = p_insight_id;
  end if;
  perform decision.log(p_insight_id, v_id, 'action_created', btrim(p_title),
    jsonb_build_object('owner', p_owner_id, 'due', p_due_date, 'priority', p_priority, 'baseline', v_base));
  perform decision.notify(array[p_owner_id], 'action_assigned', case p_priority when 'high' then 'high' else 'medium' end,
    'Assigned to you: ' || btrim(p_title), 'Due on ' || to_char(p_due_date, 'DD Mon YYYY') || '.',
    '/action-center?action=' || v_id, 'action', v_id::text, 'action_assigned:' || v_id || ':' || p_owner_id);
  perform audit.write_event('action.created', 'decision.action', v_id::text, v_org, 'success',
    jsonb_build_object('insight_id', p_insight_id, 'owner', p_owner_id, 'due', p_due_date));
  return v_id;
end $$;

-- Change status, owner, due date or the recorded decision. Allowed moves: open -> in_progress; open or in_progress ->
-- cancelled. Closing as done goes through api.action_close, which measures the outcome.
create function api.action_update(
  p_action_id bigint, p_status text default null, p_owner_id uuid default null, p_due_date date default null,
  p_decision text default null, p_note text default null
) returns void
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := decision.require_member(); a record; v_changes jsonb := '{}'::jsonb;
begin
  select * into a from decision.action where action_id = p_action_id for update;
  if not found or (a.org_key is not null and not app.can_see_org(a.org_key)) then raise exception 'ACTION_NOT_FOUND' using errcode = 'PT404'; end if;
  if a.status in ('done','cancelled') then raise exception 'ACTION_CLOSED' using errcode = 'PT409'; end if;
  if p_status is not null and p_status <> a.status then
    if not ((a.status = 'open' and p_status in ('in_progress','cancelled')) or (a.status = 'in_progress' and p_status = 'cancelled')) then
      raise exception 'INVALID_TRANSITION' using errcode = 'PT409';
    end if;
    if p_status = 'cancelled' and (p_note is null or length(btrim(p_note)) < 3) then raise exception 'NOTE_REQUIRED' using errcode = 'PT400'; end if;
    v_changes := v_changes || jsonb_build_object('status', jsonb_build_array(a.status, p_status));
  end if;
  if p_owner_id is not null and p_owner_id <> a.owner_id then
    if not exists (select 1 from app.profiles where id = p_owner_id and is_active and archived_at is null) then
      raise exception 'BAD_OWNER' using errcode = 'PT400';
    end if;
    v_changes := v_changes || jsonb_build_object('owner', jsonb_build_array(a.owner_id, p_owner_id));
  end if;
  if p_due_date is not null and p_due_date <> a.due_date then
    if p_due_date < (now() at time zone 'Asia/Manila')::date then raise exception 'BAD_DUE_DATE' using errcode = 'PT400'; end if;
    v_changes := v_changes || jsonb_build_object('due_date', jsonb_build_array(a.due_date, p_due_date));
  end if;
  if p_decision is not null and length(btrim(p_decision)) > 0 then
    v_changes := v_changes || jsonb_build_object('decision', true);
  end if;
  if v_changes = '{}'::jsonb and p_note is null then return; end if;
  update decision.action set
      status = coalesce(p_status, status), owner_id = coalesce(p_owner_id, owner_id), due_date = coalesce(p_due_date, due_date),
      decision = case when p_decision is not null and length(btrim(p_decision)) > 0 then left(btrim(p_decision), 4000) else decision end,
      closed_at = case when p_status = 'cancelled' then now() else closed_at end,
      outcome_note = case when p_status = 'cancelled' then left(btrim(p_note), 4000) else outcome_note end,
      updated_at = now()
   where action_id = p_action_id;
  if p_status = 'cancelled' and a.insight_id is not null then
    update decision.insight set status = case when condition_active then 'open' else 'cleared' end, status_changed_at = now(), status_changed_by = v_uid
     where insight_id = a.insight_id and status = 'in_action'
       and not exists (select 1 from decision.action x where x.insight_id = a.insight_id and x.action_id <> a.action_id and x.status in ('open','in_progress'));
  end if;
  perform decision.log(a.insight_id, p_action_id, case when p_status = 'cancelled' then 'action_cancelled'
                                                       when v_changes ? 'decision' and v_changes - 'decision' = '{}'::jsonb then 'decision_recorded'
                                                       when v_changes = '{}'::jsonb then 'comment' else 'action_updated' end,
                       coalesce(left(p_note, 4000), case when v_changes ? 'decision' then left(btrim(p_decision), 4000) end), v_changes);
  if v_changes ? 'owner' then
    perform decision.notify(array[p_owner_id], 'action_assigned', 'medium', 'Assigned to you: ' || a.title,
      'Due on ' || to_char(coalesce(p_due_date, a.due_date), 'DD Mon YYYY') || '.', '/action-center?action=' || p_action_id,
      'action', p_action_id::text, 'action_assigned:' || p_action_id || ':' || p_owner_id);
  end if;
  if v_uid <> a.created_by and v_changes ? 'status' then
    perform decision.notify(array[a.created_by], 'action_status', 'info', a.title || ': ' || replace(p_status, '_', ' '),
      left(p_note, 1000), '/action-center?action=' || p_action_id, 'action', p_action_id::text, null);
  end if;
  perform audit.write_event('action.updated', 'decision.action', p_action_id::text, a.org_key, 'success', v_changes);
end $$;

-- Close an action as done: measures the metric again over the same number of days, ending at the store's newest
-- sales day, records the change against the baseline, and resolves the insight when no other action is open on it.
create function api.action_close(p_action_id bigint, p_outcome_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := decision.require_member(); a record; v_to date; v_from date; v_val numeric; v_out jsonb;
begin
  if p_outcome_note is null or length(btrim(p_outcome_note)) < 3 then raise exception 'NOTE_REQUIRED' using errcode = 'PT400'; end if;
  select * into a from decision.action where action_id = p_action_id for update;
  if not found or (a.org_key is not null and not app.can_see_org(a.org_key)) then raise exception 'ACTION_NOT_FOUND' using errcode = 'PT404'; end if;
  if a.status in ('done','cancelled') then raise exception 'ACTION_CLOSED' using errcode = 'PT409'; end if;
  if a.metric_code is not null and a.org_key is not null then
    v_to := decision.last_sales_day(a.org_key);
    v_from := v_to - coalesce((a.baseline ->> 'to')::date - (a.baseline ->> 'from')::date, 27);
    v_val := decision.metric_value(a.metric_code, a.org_key, v_from, v_to);
    v_out := jsonb_build_object('value', v_val, 'from', v_from, 'to', v_to, 'measured_at', now(),
      'change', v_val - (a.baseline ->> 'value')::numeric,
      'same_window_as_baseline', v_to = (a.baseline ->> 'to')::date);
  end if;
  update decision.action set status = 'done', outcome = v_out, outcome_note = left(btrim(p_outcome_note), 4000),
         closed_at = now(), updated_at = now()
   where action_id = p_action_id;
  if a.insight_id is not null then
    update decision.insight set status = 'resolved', status_changed_at = now(), status_changed_by = v_uid,
           status_note = left(btrim(p_outcome_note), 1000)
     where insight_id = a.insight_id and status = 'in_action'
       and not exists (select 1 from decision.action x where x.insight_id = a.insight_id and x.action_id <> a.action_id and x.status in ('open','in_progress'));
  end if;
  perform decision.log(a.insight_id, p_action_id, 'action_done', left(btrim(p_outcome_note), 4000), coalesce(v_out, '{}'::jsonb));
  if v_uid <> a.created_by then
    perform decision.notify(array[a.created_by], 'action_status', 'info', 'Done: ' || a.title, left(btrim(p_outcome_note), 1000),
      '/action-center?action=' || p_action_id, 'action', p_action_id::text, null);
  end if;
  perform audit.write_event('action.closed', 'decision.action', p_action_id::text, a.org_key, 'success', coalesce(v_out, '{}'::jsonb));
  return coalesce(v_out, '{}'::jsonb);
end $$;

create function api.notifications_mark_read(p_ids bigint[] default null) returns int
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := decision.require_member(); n int;
begin
  update app.notification set read_at = now()
   where user_id = v_uid and read_at is null and (p_ids is null or notification_id = any (p_ids));
  get diagnostics n = row_count;
  return n;
end $$;

-- Super Admin: run the rules now (they also run after every warehouse load), and change a rule.
create function api.admin_evaluate_insights() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v jsonb;
begin
  perform app.admin_gate();
  v := decision.evaluate();
  perform audit.write_event('insight.evaluated', 'decision.insight_rule', null, null, 'success', v);
  return v;
end $$;

create function api.admin_set_insight_rule(p_rule_code text, p_enabled boolean default null, p_params jsonb default null) returns void
language plpgsql security definer set search_path = '' as $$
declare r record; k text;
begin
  perform app.admin_gate();
  select * into r from decision.insight_rule where rule_code = p_rule_code for update;
  if not found then raise exception 'UNKNOWN_RULE' using errcode = 'PT404'; end if;
  if p_params is not null then
    if jsonb_typeof(p_params) <> 'object' then raise exception 'BAD_PARAMS' using errcode = 'PT400'; end if;
    for k in select jsonb_object_keys(p_params) loop
      if not (r.params ? k) then raise exception 'UNKNOWN_PARAM' using errcode = 'PT400'; end if;
      if jsonb_typeof(p_params -> k) <> 'number' or (p_params ->> k)::numeric < 0 or (p_params ->> k)::numeric > 100000 then
        raise exception 'BAD_PARAM_VALUE' using errcode = 'PT400';
      end if;
    end loop;
  end if;
  update decision.insight_rule set enabled = coalesce(p_enabled, enabled), params = params || coalesce(p_params, '{}'::jsonb),
         updated_at = now(), updated_by = auth.uid()
   where rule_code = p_rule_code;
  perform audit.write_event('insight.rule_changed', 'decision.insight_rule', p_rule_code, null, 'success',
    jsonb_build_object('enabled', p_enabled, 'params', p_params, 'previous', r.params));
end $$;

revoke all on function api.insight_acknowledge(bigint, text), api.insight_dismiss(bigint, text),
  api.action_create(text, uuid, date, bigint, text, text, text, text), api.action_update(bigint, text, uuid, date, text, text),
  api.action_close(bigint, text), api.notifications_mark_read(bigint[]), api.admin_evaluate_insights(),
  api.admin_set_insight_rule(text, boolean, jsonb) from public, anon;
grant execute on function api.insight_acknowledge(bigint, text), api.insight_dismiss(bigint, text),
  api.action_create(text, uuid, date, bigint, text, text, text, text), api.action_update(bigint, text, uuid, date, text, text),
  api.action_close(bigint, text), api.notifications_mark_read(bigint[]), api.admin_evaluate_insights(),
  api.admin_set_insight_rule(text, boolean, jsonb) to authenticated;

-- ---------------------------------------------------------------- views
create view api.v_insights with (security_invoker = true) as
select i.insight_id, i.rule_code, r.rule_name, r.audience, r.metric_code, i.org_key, o.org_code, o.org_name, i.subject,
       i.title, i.summary, i.severity, i.impact_php, i.evidence, i.investigate, i.status, i.condition_active,
       i.detection_count, i.first_detected_at, i.last_detected_at, i.status_changed_at, i.status_note,
       (select count(*) from decision.action a where a.insight_id = i.insight_id and a.status in ('open','in_progress'))::int as open_actions
  from decision.insight i
  join decision.insight_rule r on r.rule_code = i.rule_code
  join org.organization o on o.org_key = i.org_key;

create view api.v_actions with (security_invoker = true) as
select a.action_id, a.insight_id, i.title as insight_title, i.rule_code, a.org_key, o.org_code, o.org_name, a.title, a.description,
       a.decision, a.owner_id, coalesce(op.full_name, 'Unnamed account') as owner_name, a.created_by,
       coalesce(cp.full_name, 'Unnamed account') as created_by_name, a.priority, a.due_date, a.status, a.metric_code,
       m.metric_name, m.unit as metric_unit, m.better as metric_better, a.baseline, a.outcome, a.outcome_note,
       a.created_at, a.updated_at, a.closed_at,
       a.status in ('open','in_progress') and a.due_date < (now() at time zone 'Asia/Manila')::date as is_overdue
  from decision.action a
  left join decision.insight i on i.insight_id = a.insight_id
  left join org.organization o on o.org_key = a.org_key
  left join reporting.metric_definition m on m.metric_code = a.metric_code
  left join app.profiles op on op.id = a.owner_id
  left join app.profiles cp on cp.id = a.created_by;

create view api.v_action_events with (security_invoker = true) as
select e.event_id, e.insight_id, e.action_id, e.event_type, e.note, e.details, e.occurred_at, e.actor_id,
       case when e.actor_id is null then 'OmniSpace' else coalesce(p.full_name, 'Unnamed account') end as actor_name
  from decision.action_event e left join app.profiles p on p.id = e.actor_id;

create view api.v_insight_rules with (security_invoker = true) as
select rule_code, rule_name, description, metric_code, audience, params, enabled, updated_at from decision.insight_rule;

create view api.v_my_notifications with (security_invoker = true) as
select notification_id, kind, severity, title, body, link, entity_type, entity_id, created_at, read_at
  from app.notification where user_id = (select auth.uid());

-- People who can own an action (names only; no e-mail addresses), for the owner picker.
create view api.v_assignable_people with (security_invoker = true) as
select id, coalesce(full_name, 'Unnamed account') as full_name, role from app.profiles where is_active and archived_at is null;

grant select on api.v_insights, api.v_actions, api.v_action_events, api.v_insight_rules, api.v_my_notifications,
  api.v_assignable_people to authenticated;

select audit.write_event('migration.decision_support', 'decision', null, null, 'success',
  '{"migration":42,"source":"Enterprise BI specification 12; Executive Action Center; Notification Center","rules":9}'::jsonb, 'system');
