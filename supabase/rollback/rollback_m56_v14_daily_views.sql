-- Rollback of migration 56: drops the two daily v1.4 views. Nothing else depends on them.
drop view if exists api.v_v14_movements_daily;
drop view if exists api.v_v14_receipts_daily;
