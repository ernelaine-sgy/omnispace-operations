-- Central clean-up of KpopHAVEN's (KPOP) practice load of 15 Dec 2026 (7 batches, 01:18 to 01:21 UTC: 28 products,
-- 27,140 sale lines dated 1 Sep to 29 Nov 2026, 619 returns, 2,520 stock snapshots, 17 expenses, 3 targets,
-- 90 control totals). None of it came from KpopHAVEN's store, whose real history is read by the sync instead.
-- Run by .github/workflows/practice-cleanup.yml. Each step stops everything if it would remove more rows than
-- were counted on 21 Dec 2026. Only rows under those 7 batches are touched, so real rows loaded before or after
-- stay, and running it twice changes nothing.
set statement_timeout = 0;
begin;
do $$
declare n int;
  practice uuid[] := array['6a8f1827-cfb1-49c8-9614-1755bd4e66de', '1b3e3fab-0c41-4d73-8b44-de2b078f4513',
                           'd2cade9a-db6e-461b-b68e-1a96e9e47bed', 'fc24e07e-85f7-4c73-a95f-b75271909f77',
                           'e6cb4417-e3ee-4fd5-aeef-d301cf808de3', 'c02c30ec-158f-47d6-880a-29320615bcd7',
                           'f837ba43-3a42-4300-8da0-53fb97731b57']::uuid[];
begin
  delete from core.fact_sales_line where org_key = 2 and batch_id = any (practice);
  get diagnostics n = row_count; if n > 27140 then raise exception 'at most 27,140 practice sale lines expected, found %', n; end if;
  delete from core.fact_returns where org_key = 2 and batch_id = any (practice);
  get diagnostics n = row_count; if n > 539 then raise exception 'at most 539 practice returns expected, found %', n; end if;
  delete from core.fact_inventory_snapshot where org_key = 2 and batch_id = any (practice);
  get diagnostics n = row_count; if n > 2520 then raise exception 'at most 2,520 practice snapshots expected, found %', n; end if;
  delete from core.fact_expenses where org_key = 2 and batch_id = any (practice);
  get diagnostics n = row_count; if n > 17 then raise exception 'at most 17 practice expenses expected, found %', n; end if;
  delete from core.fact_targets where org_key = 2 and batch_id = any (practice);
  get diagnostics n = row_count; if n > 3 then raise exception 'at most 3 practice targets expected, found %', n; end if;
  delete from core.source_control_total where org_key = 2 and batch_id = any (practice);
  get diagnostics n = row_count; if n > 90 then raise exception 'at most 90 practice control totals expected, found %', n; end if;
  -- Results for dates that no longer have a control total; the rest are recomputed below.
  delete from integration.reconciliation r where r.org_key = 2
     and not exists (select 1 from core.source_control_total c where c.org_key = 2 and c.control_date = r.control_date);
  get diagnostics n = row_count; if n > 1200 then raise exception 'at most 1,200 reconciliation results expected, found %', n; end if;
  update integration.quarantine_record set status = 'discarded', reviewed_at = now(),
         reviewed_by = (select id from app.profiles where role = 'super_admin' and is_active order by created_at limit 1),
         review_note = 'Practice data removed on 21 Dec 2026 (sync recovery)'
   where org_key = 2 and status = 'open' and batch_id = any (practice);
  get diagnostics n = row_count; if n > 80 then raise exception 'at most 80 open practice quarantine records expected, found %', n; end if;

  insert into integration.changed_date (org_key, fact, date_key)
  select 2, f, to_char(d, 'YYYYMMDD')::int
    from unnest(array['sales', 'returns', 'expenses']) f,
         generate_series('2026-08-01'::date, '2026-12-21'::date, interval '1 day') d
  on conflict do nothing;
end $$;

set local role omnispace_worker;
select reporting.refresh_changed();
reset role;

-- Practice products (ids "1" to "28") and practice customers (KPH-C...) that nothing refers to any more.
do $$
declare n int;
begin
  delete from reporting.reorder_recommendation r using core.dim_product p
   where r.product_key = p.product_key and p.org_key = 2 and p.source_product_id ~ '^[0-9]+$';
  delete from core.dim_product p where p.org_key = 2 and p.source_product_id ~ '^[0-9]+$'
     and not exists (select 1 from core.fact_sales_line f where f.product_key = p.product_key)
     and not exists (select 1 from core.fact_returns f where f.product_key = p.product_key)
     and not exists (select 1 from core.fact_inventory_snapshot f where f.product_key = p.product_key)
     and not exists (select 1 from reporting.daily_product_sales f where f.product_key = p.product_key)
     and not exists (select 1 from reporting.daily_product_returns f where f.product_key = p.product_key);
  get diagnostics n = row_count; if n > 28 then raise exception 'at most 28 practice products expected, found %', n; end if;
  delete from core.dim_customer c where c.org_key = 2 and c.source_customer_id like 'KPH-C%'
     and not exists (select 1 from core.fact_sales_line f where f.customer_key = c.customer_key);
  get diagnostics n = row_count; if n > 7753 then raise exception 'at most 7,753 practice customers expected, found %', n; end if;
end $$;

-- Reconcile every KpopHAVEN control date that is left, as the worker that owns the results.
do $$
declare d date[];
begin
  select coalesce(array_agg(distinct control_date), '{}') into d from core.source_control_total where org_key = 2;
  set local role omnispace_worker;
  if cardinality(d) > 0 then perform integration.reconcile(2::smallint, d); end if;
  if to_regprocedure('decision.evaluate()') is not null then execute 'select decision.evaluate()'; end if;
end $$;
commit;
