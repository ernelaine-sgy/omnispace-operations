-- Rollback of migration 59 (data freshness and the sync_failed rule). Restores decision.signals() as migration 42 left
-- it and drops api.data_freshness_v1(). The sync_failed rule row is deleted when no insight used it; insights and
-- their timeline are append-only history, so where some exist the rule is kept but switched off.
begin;

do $$ begin
  if to_regprocedure('api.data_freshness_v1()') is null then
    raise exception 'M59 is not installed here; nothing to roll back.';
  end if;
end $$;

drop function decision.signals();
alter function decision.signals_base() rename to signals;
revoke all on function decision.signals() from public, anon, authenticated;

drop function api.data_freshness_v1();

do $$ begin
  if exists (select 1 from decision.insight where rule_code = 'sync_failed') then
    update decision.insight_rule set enabled = false, updated_at = now() where rule_code = 'sync_failed';
  else
    delete from decision.insight_rule where rule_code = 'sync_failed';
  end if;
end $$;

select audit.write_event('migration.rollback_m59_data_freshness_and_sync_alerts', 'migration', '59', null, 'success', '{}'::jsonb, 'system');
commit;
