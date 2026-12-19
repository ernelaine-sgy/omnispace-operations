-- Phase 5 / migration 45: Forecasting runs, prediction intervals, and human-approved reorder recommendations.

create table if not exists reporting.forecast_run (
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
create index if not exists forecast_run_org_idx on reporting.forecast_run (org_key, created_at desc);

create table if not exists reporting.forecast_point (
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
create index if not exists forecast_point_org_idx on reporting.forecast_point (org_key, forecast_date);

create table if not exists reporting.reorder_recommendation (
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
create index if not exists reorder_rec_org_idx on reporting.reorder_recommendation (org_key, status, created_at desc);

alter table reporting.forecast_run enable row level security;
alter table reporting.forecast_point enable row level security;
alter table reporting.reorder_recommendation enable row level security;

grant select on reporting.forecast_run, reporting.forecast_point, reporting.reorder_recommendation to authenticated;
grant insert, update on reporting.forecast_run, reporting.forecast_point, reporting.reorder_recommendation to omnispace_worker;

create policy forecast_run_select on reporting.forecast_run for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy forecast_point_select on reporting.forecast_point for select to authenticated
  using ((select app.can_access_org(org_key)));
create policy reorder_rec_select on reporting.reorder_recommendation for select to authenticated
  using ((select app.can_access_org(org_key)));

create or replace view api.v_forecast_runs with (security_invoker = true) as
  select r.run_id, r.org_key, o.org_code, r.target_metric, r.model_name, r.horizon_days,
         r.mae, r.wape_pct, r.bias_pct, r.interval_coverage_pct, r.created_at
    from reporting.forecast_run r
    join org.organization o on o.org_key = r.org_key;

create or replace view api.v_forecast_points with (security_invoker = true) as
  select p.point_id, p.run_id, p.org_key, o.org_code, p.forecast_date, p.is_future,
         p.actual_value, p.predicted_value, p.lower_bound, p.upper_bound
    from reporting.forecast_point p
    join org.organization o on o.org_key = p.org_key;

create or replace view api.v_reorder_recommendations with (security_invoker = true) as
  select rec.rec_id, rec.org_key, o.org_code, rec.product_key, rec.product_name,
         rec.on_hand, rec.avg_daily_demand, rec.forecast_demand_14d, rec.recommended_qty,
         rec.status, rec.reviewed_by, pr.full_name as reviewed_by_name, rec.reviewed_at, rec.note, rec.created_at
    from reporting.reorder_recommendation rec
    join org.organization o on o.org_key = rec.org_key
    left join app.profiles pr on pr.id = rec.reviewed_by;

grant select on api.v_forecast_runs, api.v_forecast_points, api.v_reorder_recommendations to authenticated;

create or replace function api.review_reorder_recommendation(p_rec_id bigint, p_status text, p_note text default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_org smallint;
begin
  if not (app.has_role('super_admin') or app.has_role('executive')) then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
  if p_status not in ('approved', 'rejected') then
    raise exception 'INVALID_STATUS' using errcode = 'PT400';
  end if;
  select org_key into v_org from reporting.reorder_recommendation where rec_id = p_rec_id;
  if v_org is null then raise exception 'REC_NOT_FOUND' using errcode = 'PT404'; end if;
  update reporting.reorder_recommendation
     set status = p_status,
         reviewed_by = (select auth.uid()),
         reviewed_at = now(),
         note = coalesce(nullif(btrim(p_note), ''), note)
   where rec_id = p_rec_id;
  perform audit.write_event('forecast.reorder_reviewed', 'reporting.reorder_recommendation', p_rec_id::text, v_org, 'success',
                            jsonb_build_object('status', p_status));
end $$;

revoke all on function api.review_reorder_recommendation(bigint, text, text) from public, anon;
grant execute on function api.review_reorder_recommendation(bigint, text, text) to authenticated;
