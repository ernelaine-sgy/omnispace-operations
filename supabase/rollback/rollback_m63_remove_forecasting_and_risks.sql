-- Rollback of migration 63: brings back the Forecasting & Risks tables, views and functions, empty.
-- Tables, indexes, row-level security and views are created as migrations 43 and 45 made them. The four functions and
-- the privileges on every object are taken from the audit record migration 63 wrote before it dropped them, so they
-- are exactly what this database had (the live database had a later fix to api.generate_baseline_forecast).
-- The rows migration 63 deleted do not come back. The front end of this branch no longer shows the feature; to show
-- it again, revert the front-end commit too.
begin;

do $$ begin
  if to_regclass('reporting.forecast_run') is not null
     or not exists (select 1 from audit.audit_log where action = 'migration.m63_remove_forecasting_and_risks') then
    raise exception 'M63 is not installed here; nothing to roll back.';
  end if;
end $$;

create table reporting.forecast_run (
  run_id                bigint generated always as identity primary key,
  org_key               smallint not null references org.organization (org_key) on delete restrict,
  target_metric         text not null default 'net_sales_php',
  model_name            text not null,
  horizon_days          int not null default 14 check (horizon_days between 1 and 90),
  mae                   numeric(16,2),
  wape_pct              numeric(8,2),
  bias_pct              numeric(8,2),
  interval_coverage_pct numeric(8,2),
  created_at            timestamptz not null default now()
);
create index forecast_run_org_idx on reporting.forecast_run (org_key, created_at desc);

create table reporting.forecast_point (
  point_id        bigint generated always as identity primary key,
  run_id          bigint not null references reporting.forecast_run (run_id) on delete cascade,
  org_key         smallint not null references org.organization (org_key) on delete restrict,
  forecast_date   date not null,
  is_future       boolean not null default true,
  actual_value    numeric(16,2),
  predicted_value numeric(16,2) not null,
  lower_bound     numeric(16,2) not null,
  upper_bound     numeric(16,2) not null,
  unique (run_id, forecast_date)
);
create index forecast_point_org_idx on reporting.forecast_point (org_key, forecast_date);

create table reporting.reorder_recommendation (
  rec_id              bigint generated always as identity primary key,
  org_key             smallint not null references org.organization (org_key) on delete restrict,
  product_key         bigint not null references core.dim_product (product_key) on delete restrict,
  product_name        text not null,
  on_hand             int not null,
  avg_daily_demand    numeric(12,2) not null,
  forecast_demand_14d numeric(12,2) not null,
  recommended_qty     int not null check (recommended_qty > 0),
  status              text not null default 'pending' check (status in ('pending','approved','rejected')),
  reviewed_by         uuid references auth.users (id) on delete set null,
  reviewed_at         timestamptz,
  note                text check (note is null or length(note) <= 1000),
  created_at          timestamptz not null default now()
);
create index reorder_rec_org_idx on reporting.reorder_recommendation (org_key, status, created_at desc);

create table governance.risk_item (
  risk_id         bigint generated always as identity primary key,
  org_key         smallint references org.organization (org_key) on delete restrict,
  title           text not null check (length(btrim(title)) between 3 and 200),
  category        text not null check (category in ('security','data_integrity','availability','compliance','operational')),
  likelihood      smallint not null check (likelihood between 1 and 5),
  impact          smallint not null check (impact between 1 and 5),
  score           smallint generated always as (likelihood * impact) stored,
  status          text not null default 'open' check (status in ('open','mitigating','accepted','closed')),
  mitigation_plan text,
  owner_id        uuid references auth.users (id) on delete set null,
  review_date     date,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index risk_item_org_idx on governance.risk_item (org_key, status, score desc);

alter table reporting.forecast_run enable row level security;
alter table reporting.forecast_point enable row level security;
alter table reporting.reorder_recommendation enable row level security;
alter table governance.risk_item enable row level security;

create policy forecast_run_select on reporting.forecast_run for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy forecast_point_select on reporting.forecast_point for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy reorder_rec_select on reporting.reorder_recommendation for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy risk_item_select on governance.risk_item for select to authenticated
  using (org_key is null and (select app.is_active()) or (org_key is not null and (select app.can_access_org(org_key))));

create view api.v_forecast_runs with (security_invoker = true) as
  select r.run_id, r.org_key, o.org_code, r.target_metric, r.model_name, r.horizon_days,
         r.mae, r.wape_pct, r.bias_pct, r.interval_coverage_pct, r.created_at
    from reporting.forecast_run r
    join org.organization o on o.org_key = r.org_key;

create view api.v_forecast_points with (security_invoker = true) as
  select p.point_id, p.run_id, p.org_key, o.org_code, p.forecast_date, p.is_future,
         p.actual_value, p.predicted_value, p.lower_bound, p.upper_bound
    from reporting.forecast_point p
    join org.organization o on o.org_key = p.org_key;

create view api.v_reorder_recommendations with (security_invoker = true) as
  select rec.rec_id, rec.org_key, o.org_code, rec.product_key, rec.product_name,
         rec.on_hand, rec.avg_daily_demand, rec.forecast_demand_14d, rec.recommended_qty,
         rec.status, rec.reviewed_by, pr.full_name as reviewed_by_name, rec.reviewed_at, rec.note, rec.created_at
    from reporting.reorder_recommendation rec
    join org.organization o on o.org_key = rec.org_key
    left join app.profiles pr on pr.id = rec.reviewed_by;

create view api.v_risk_register with (security_invoker = true) as
  select r.risk_id, r.org_key, o.org_code, r.title, r.category, r.likelihood, r.impact, r.score,
         r.status, r.mitigation_plan, r.owner_id, po.full_name as owner_name, r.review_date, r.created_at, r.updated_at
    from governance.risk_item r
    left join org.organization o on o.org_key = r.org_key
    left join app.profiles po on po.id = r.owner_id;

-- Functions and privileges, exactly as migration 63 recorded them.
do $$
declare
  rec jsonb;
  f jsonb;
  r jsonb;
  g jsonb;
  v_owner oid;
  v_grantee text;
begin
  select details into rec from audit.audit_log
   where action = 'migration.m63_remove_forecasting_and_risks' and actor_type = 'system' and actor_id is null
   order by id desc limit 1;
  if jsonb_typeof(rec -> 'functions') <> 'array' or jsonb_array_length(rec -> 'functions') <> 4
     or jsonb_typeof(rec -> 'relations') <> 'array' or jsonb_array_length(rec -> 'relations') <> 8 then
    raise exception 'The migration 63 audit record is incomplete; nothing was rolled back.';
  end if;

  for f in select * from jsonb_array_elements(rec -> 'functions') loop
    if (f ->> 'signature') not in ('api.generate_baseline_forecast(text,integer)',
                                   'api.review_reorder_recommendation(bigint,text,text)',
                                   'api.admin_create_risk_item(text,text,text,smallint,smallint,text)',
                                   'api.admin_update_risk_item(bigint,text,text)') then
      raise exception 'Unexpected function in the migration 63 audit record: %', f ->> 'signature';
    end if;
    -- One CREATE OR REPLACE FUNCTION for that exact function, body in $function$ quotes, nothing after it.
    if left(f ->> 'definition', length('CREATE OR REPLACE FUNCTION ' || split_part(f ->> 'signature', '(', 1) || '('))
         <> 'CREATE OR REPLACE FUNCTION ' || split_part(f ->> 'signature', '(', 1) || '('
       or (length(f ->> 'definition') - length(replace(f ->> 'definition', '$function$', ''))) <> 2 * length('$function$')
       or btrim(split_part(f ->> 'definition', '$function$', 3), E' \n') <> '' then
      raise exception 'The migration 63 audit record holds an unexpected definition for %', f ->> 'signature';
    end if;
    execute f ->> 'definition';
    if not (f ->> 'acl_is_default')::boolean then
      execute format('revoke all on function %s from public', f ->> 'signature');
      select proowner into v_owner from pg_proc where oid = (f ->> 'signature')::regprocedure;
      for v_grantee in select distinct a.grantee::regrole::text from pg_proc p, aclexplode(p.proacl) a
                        where p.oid = (f ->> 'signature')::regprocedure and a.grantee not in (0, v_owner) loop
        execute format('revoke all on function %s from %s', f ->> 'signature', v_grantee);
      end loop;
      for g in select * from jsonb_array_elements(coalesce(f -> 'acl', '[]'::jsonb)) loop
        execute format('grant %s on function %s to %s', g ->> 'privilege', f ->> 'signature', g ->> 'grantee');
      end loop;
    end if;
  end loop;

  for r in select * from jsonb_array_elements(rec -> 'relations') loop
    if (r ->> 'relation') not in ('reporting.forecast_run', 'reporting.forecast_point', 'reporting.reorder_recommendation',
                                  'governance.risk_item', 'api.v_forecast_runs', 'api.v_forecast_points',
                                  'api.v_reorder_recommendations', 'api.v_risk_register') then
      raise exception 'Unexpected relation in the migration 63 audit record: %', r ->> 'relation';
    end if;
    -- Start from the owner's privileges only (database default privileges may have added others), then grant what was recorded.
    select relowner into v_owner from pg_class where oid = (r ->> 'relation')::regclass;
    execute format('revoke all on %s from public', r ->> 'relation');
    for v_grantee in select distinct a.grantee::regrole::text from pg_class c, aclexplode(c.relacl) a
                      where c.oid = (r ->> 'relation')::regclass and a.grantee not in (0, v_owner) loop
      execute format('revoke all on %s from %s', r ->> 'relation', v_grantee);
    end loop;
    for g in select * from jsonb_array_elements(coalesce(r -> 'acl', '[]'::jsonb)) loop
      execute format('grant %s on %s to %s', g ->> 'privilege', r ->> 'relation', g ->> 'grantee');
    end loop;
  end loop;
end $$;

select audit.write_event('migration.rollback_m63_remove_forecasting_and_risks', 'migration', '63', null, 'success', '{}'::jsonb, 'system');
commit;
