-- Rollback of migration 60 (Top Customers and the customer privacy rules). Drops api.top_customers_v1, the pseudonym
-- function and its key, and the customer_spending dictionary row. Nothing else used them; no fact row is touched.
-- Audit rows of earlier Top Customers views stay (the audit log is append-only).
begin;

do $$ begin
  if to_regprocedure('api.top_customers_v1(date, date, text[], integer)') is null then
    raise exception 'M60 is not installed here; nothing to roll back.';
  end if;
end $$;

drop function api.top_customers_v1(date, date, text[], int);
drop function reporting._customer_pseudonym(smallint, text, text);
drop table privacy.customer_pseudonym_secret;
drop schema privacy;
delete from reporting.metric_definition where metric_code = 'customer_net_sales';

select audit.write_event('migration.rollback_m60_top_customers_privacy', 'migration', '60', null, 'success', '{}'::jsonb, 'system');
commit;
