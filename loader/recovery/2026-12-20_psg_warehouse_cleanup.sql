-- Warehouse clean-up (omnispace_wh): removes ProGear's practice rows loaded on 14 Dec, before ProGear's real store
-- was connected, so the warehouse holds only ProGear's real records. Real rows (loaded from 20 Dec on) stay.
-- Safe to run twice: a second run finds nothing older than 15 Dec.
set statement_timeout = 0;
do $$
declare n int;
begin
  delete from omnispace_wh.order_line where org_code = 'PSG' and loaded_at < '2026-12-15';
  get diagnostics n = row_count;
  if n > 27477 then raise exception 'at most 27,477 practice sale lines expected, found %', n; end if;
  delete from omnispace_wh.return_line where org_code = 'PSG' and loaded_at < '2026-12-15';
  get diagnostics n = row_count;
  if n > 625 then raise exception 'at most 625 practice returns expected, found %', n; end if;
  delete from omnispace_wh.control_total where org_code = 'PSG' and loaded_at < '2026-12-15';
  get diagnostics n = row_count;
  if n > 90 then raise exception 'at most 90 practice control totals expected, found %', n; end if;
  delete from omnispace_wh.inventory_snapshot where org_code = 'PSG' and loaded_at < '2026-12-15';
  get diagnostics n = row_count;
  if n > 2610 then raise exception 'at most 2,610 practice stock snapshots expected, found %', n; end if;
  delete from omnispace_wh.product where org_code = 'PSG' and loaded_at < '2026-12-15';
  get diagnostics n = row_count;
  if n > 9 then raise exception 'at most 9 practice products expected, found %', n; end if;
  delete from omnispace_wh.expense where org_code = 'PSG' and loaded_at < '2026-12-15';
  get diagnostics n = row_count;
  if n > 17 then raise exception 'at most 17 practice expenses expected, found %', n; end if;
  delete from omnispace_wh.target where org_code = 'PSG' and loaded_at < '2026-12-15';
  get diagnostics n = row_count;
  if n > 3 then raise exception 'at most 3 practice targets expected, found %', n; end if;
  delete from omnispace_wh.reconciliation where org_code = 'PSG' and control_date < '2026-12-10';  -- recomputed by the next sync
  get diagnostics n = row_count;
  if n > 1200 then raise exception 'at most 1,200 reconciliation results expected, found %', n; end if;
end $$;
