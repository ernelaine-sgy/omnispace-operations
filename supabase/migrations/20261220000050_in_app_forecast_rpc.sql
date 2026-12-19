-- In-app baseline forecast generator so Executives/Super Admins can generate 14-day forecasts
-- and reorder recommendations directly from the OmniSpace UI without leaving the app.

create or replace function api.generate_baseline_forecast(
  p_org_code text default null,
  p_horizon_days int default 14
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_org record;
  v_run_id bigint;
  v_vals numeric[];
  v_dates date[];
  v_n int;
  v_mae_ma numeric := 0;
  v_mae_sn numeric := 0;
  v_errs numeric[] := '{}';
  v_acts numeric[] := '{}';
  v_model text;
  v_mae numeric;
  v_rmse numeric;
  v_wape numeric;
  v_bias numeric;
  v_cov numeric;
  v_band numeric;
  v_last_dt date;
  v_pred numeric;
  v_i int;
  v_cnt int := 0;
  v_runs int := 0;
  v_sum_abs_err numeric := 0;
  v_sum_err numeric := 0;
  v_sum_act numeric := 0;
  v_cov_hits int := 0;
  v_ma numeric;
  v_sn numeric;
begin
  if not (app.has_role('super_admin') or app.has_role('executive')) then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
  if p_horizon_days is null or p_horizon_days not between 7 and 60 then
    raise exception 'BAD_HORIZON' using errcode = 'PT400';
  end if;

  for v_org in
    select org_key, org_code
      from org.organization
     where registry_status in ('approved', 'provisional')
       and (p_org_code is null or org_code = upper(btrim(p_org_code)))
     order by org_key
  loop
    select array_agg(d.full_date order by d.full_date),
           array_agg(coalesce(s.net_sales, 0) order by d.full_date)
      into v_dates, v_vals
      from core.dim_date d
      left join (
        select date_key, sum(net_sales_php) as net_sales
          from reporting.daily_org_channel
         where org_key = v_org.org_key
         group by date_key
      ) s on s.date_key = d.date_key
     where d.full_date between (current_date - interval '120 days')::date and current_date - 1;

    v_n := coalesce(array_length(v_vals, 1), 0);
    if v_n = 0 then continue; end if;

    -- Backtest moving_avg_14 vs seasonal_naive_7 over days 22..v_n
    v_mae_ma := 0; v_mae_sn := 0; v_cnt := 0;
    if v_n > 21 then
      for v_i in 22..v_n loop
        select avg(x) into v_ma from unnest(v_vals[greatest(1, v_i - 14):v_i - 1]) x;
        v_sn := v_vals[v_i - 7];
        v_mae_ma := v_mae_ma + abs(v_vals[v_i] - coalesce(v_ma, 0));
        v_mae_sn := v_mae_sn + abs(v_vals[v_i] - coalesce(v_sn, 0));
        v_cnt := v_cnt + 1;
      end loop;
      v_model := case when v_mae_sn < v_mae_ma then 'seasonal_naive_7' else 'moving_avg_14' end;

      v_sum_abs_err := 0; v_sum_err := 0; v_sum_act := 0; v_rmse := 0; v_errs := '{}';
      for v_i in 22..v_n loop
        if v_model = 'seasonal_naive_7' then
          v_pred := v_vals[v_i - 7];
        else
          select avg(x) into v_pred from unnest(v_vals[greatest(1, v_i - 14):v_i - 1]) x;
        end if;
        v_errs := v_errs || (v_vals[v_i] - coalesce(v_pred, 0));
        v_sum_abs_err := v_sum_abs_err + abs(v_vals[v_i] - coalesce(v_pred, 0));
        v_sum_err := v_sum_err + (v_vals[v_i] - coalesce(v_pred, 0));
        v_sum_act := v_sum_act + abs(v_vals[v_i]);
        v_rmse := v_rmse + power(v_vals[v_i] - coalesce(v_pred, 0), 2);
      end loop;

      v_mae := round(v_sum_abs_err / v_cnt, 2);
      v_rmse := greatest(sqrt(v_rmse / v_cnt), 1);
      v_wape := round((v_sum_abs_err / greatest(v_sum_act, 1)) * 100, 2);
      v_bias := round((v_sum_err / greatest(v_sum_act, 1)) * 100, 2);
      v_band := 1.28 * v_rmse;
      select count(*) into v_cov_hits from unnest(v_errs) e where abs(e) <= v_band;
      v_cov := round((v_cov_hits::numeric / v_cnt) * 100, 2);
    else
      v_model := 'moving_avg_14';
      v_mae := 0; v_wape := 0; v_bias := 0; v_cov := 100; v_band := 0;
    end if;

    insert into reporting.forecast_run (org_key, target_metric, model_name, horizon_days, mae, wape_pct, bias_pct, interval_coverage_pct)
    values (v_org.org_key, 'net_sales_php', v_model, p_horizon_days, v_mae, v_wape, v_bias, v_cov)
    returning run_id into v_run_id;

    -- Last 30 historical days
    for v_i in greatest(1, v_n - 29)..v_n loop
      if v_model = 'seasonal_naive_7' and v_i > 7 then
        v_pred := v_vals[v_i - 7];
      else
        select avg(x) into v_pred from unnest(v_vals[greatest(1, v_i - 14):greatest(1, v_i - 1)]) x;
      end if;
      v_pred := round(coalesce(v_pred, v_vals[v_i]), 2);
      insert into reporting.forecast_point (run_id, org_key, forecast_date, is_future, actual_value, predicted_value, lower_bound, upper_bound)
      values (v_run_id, v_org.org_key, v_dates[v_i], false, round(v_vals[v_i], 2), v_pred, round(greatest(0, v_pred - v_band), 2), round(v_pred + v_band, 2));
    end loop;

    -- Future horizon days
    v_last_dt := v_dates[v_n];
    select avg(x) into v_ma from unnest(v_vals[greatest(1, v_n - 13):v_n]) x;
    for v_i in 1..p_horizon_days loop
      if v_model = 'seasonal_naive_7' and v_n >= 7 then
        v_pred := v_vals[v_n - 7 + ((v_i - 1) % 7) + 1];
      else
        v_pred := v_ma;
      end if;
      v_pred := round(coalesce(v_pred, 0), 2);
      insert into reporting.forecast_point (run_id, org_key, forecast_date, is_future, actual_value, predicted_value, lower_bound, upper_bound)
      values (
        v_run_id,
        v_org.org_key,
        v_last_dt + v_i,
        true,
        null,
        v_pred,
        round(greatest(0, v_pred - v_band * sqrt(v_i::numeric) * 0.5), 2),
        round(v_pred + v_band * sqrt(v_i::numeric) * 0.5, 2)
      );
    end loop;

    -- Generate pending reorder recommendations (skip products that already have a pending recommendation)
    insert into reporting.reorder_recommendation (org_key, product_key, product_name, on_hand, avg_daily_demand, forecast_demand_14d, recommended_qty)
    with latest_snap as (
      select distinct on (product_key) product_key, quantity_on_hand
        from core.fact_inventory_snapshot
       where org_key = v_org.org_key
       order by product_key, date_key desc
    ),
    demand_28 as (
      select s.product_key, sum(s.units)::numeric / 28.0 as avg_daily
        from reporting.daily_product_sales s
        join core.dim_date d on d.date_key = s.date_key
       where s.org_key = v_org.org_key and d.full_date >= current_date - interval '28 days'
       group by s.product_key
    )
    select v_org.org_key, p.product_key, p.product_name, ls.quantity_on_hand,
           round(d28.avg_daily, 2), round(d28.avg_daily * 14, 2),
           ceil(d28.avg_daily * 14 - ls.quantity_on_hand)::int
      from latest_snap ls
      join demand_28 d28 on d28.product_key = ls.product_key
      join core.dim_product p on p.product_key = ls.product_key
     where d28.avg_daily * 14 > ls.quantity_on_hand
       and ceil(d28.avg_daily * 14 - ls.quantity_on_hand) > 0
       and not exists (
         select 1 from reporting.reorder_recommendation rr
          where rr.org_key = v_org.org_key and rr.product_key = p.product_key and rr.status = 'pending'
       )
     order by (d28.avg_daily * 14 - ls.quantity_on_hand) desc
     limit 15;

    v_runs := v_runs + 1;
  end loop;

  return jsonb_build_object('ok', true, 'runs_created', v_runs);
end $$;

revoke all on function api.generate_baseline_forecast(text, int) from public, anon;
grant execute on function api.generate_baseline_forecast(text, int) to authenticated;
