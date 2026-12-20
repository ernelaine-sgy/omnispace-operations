-- Automated monthly net_sales target generation for organizations without store-supplied targets (e.g., ZPU).
-- Never overwrites existing store-supplied targets (on conflict do nothing).

create or replace function integration.generate_automated_targets(p_growth_pct numeric default 5.0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_months date[] := array[
    date_trunc('month', v_today)::date,
    (date_trunc('month', v_today) - interval '1 month')::date
  ];
  v_m date;
  v_month_key int;
  v_days_in_month int;
  v_org record;
  v_avg_daily numeric;
  v_target numeric;
  v_batch_id uuid;
  v_created int := 0;
begin
  foreach v_m in array v_months loop
    v_month_key := to_char(v_m, 'YYYYMM')::int * 100 + 1;
    v_days_in_month := extract(day from (date_trunc('month', v_m) + interval '1 month - 1 day'))::int;

    -- Ensure date_key exists in dim_date
    if not exists (select 1 from core.dim_date where date_key = v_month_key) then
      continue;
    end if;

    for v_org in
      select o.org_key, o.org_code, s.source_system_key
      from org.organization o
      join org.source_system s on s.org_key = o.org_key
      where o.registry_status <> 'pending'
    loop
      -- Skip if a target already exists for this org & month
      if exists (
        select 1 from core.fact_targets t
        where t.org_key = v_org.org_key
          and t.target_month_key = v_month_key
          and t.metric = 'net_sales'
      ) then
        continue;
      end if;

      -- Average daily net sales from up to 30 most recent active sales days for this org
      select avg(sub.net_sales_php)
      into v_avg_daily
      from (
        select k.net_sales_php
        from reporting.v_daily_kpis k
        where k.org_key = v_org.org_key
          and k.full_date <= (date_trunc('month', v_m) + interval '1 month - 1 day')::date
          and k.orders > 0
        order by k.full_date desc
        limit 30
      ) sub;

      if v_avg_daily is null or v_avg_daily <= 0 then
        continue;
      end if;

      v_target := greatest(1000.00, round((v_avg_daily * v_days_in_month * (1.0 + coalesce(p_growth_pct, 5.0) / 100.0)) / 1000.0) * 1000.0);

      insert into integration.sync_batch (
        batch_id, org_key, source_system_key, entity, run_type, status,
        idempotency_key, updated_since, updated_until,
        records_received, records_accepted, records_rejected, records_processed
      ) values (
        gen_random_uuid(), v_org.org_key, v_org.source_system_key, 'targets', 'manual', 'queued',
        'auto-target-' || v_org.org_code || '-' || to_char(v_m, 'YYYYMM') || '-' || extract(epoch from now())::bigint::text,
        now() - interval '1 second', now(),
        0, 0, 0, 0
      )
      returning batch_id into v_batch_id;

      update integration.sync_batch
         set status = 'running', started_at = now()
       where batch_id = v_batch_id;

      update integration.sync_batch
         set status = 'succeeded', finished_at = now(),
             records_received = 1, records_accepted = 1, records_rejected = 0, records_processed = 1
       where batch_id = v_batch_id;

      insert into core.fact_targets (
        org_key, target_month_key, metric, source_target_id,
        target_amount, currency_code, fx_rate_to_php, source_updated_at, batch_id
      ) values (
        v_org.org_key, v_month_key, 'net_sales', 'AUTO-' || to_char(v_m, 'YYYYMM'),
        v_target, 'PHP', 1.0, now(), v_batch_id
      )
      on conflict (org_key, target_month_key, metric) do nothing;

      v_created := v_created + 1;
    end loop;
  end loop;

  return jsonb_build_object('ok', true, 'targets_created', v_created);
end $$;

revoke all on function integration.generate_automated_targets(numeric) from public, anon, authenticated;
grant execute on function integration.generate_automated_targets(numeric) to omnispace_worker;

create or replace function api.generate_automated_targets(p_growth_pct numeric default 5.0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (app.has_role('super_admin') or app.has_role('executive')) then
    raise exception 'FORBIDDEN' using errcode = 'PT403';
  end if;
  return integration.generate_automated_targets(p_growth_pct);
end $$;

grant execute on function api.generate_automated_targets(numeric) to authenticated;

-- Seed automated targets now for any organization missing current/prior month targets
select integration.generate_automated_targets(5.0);
