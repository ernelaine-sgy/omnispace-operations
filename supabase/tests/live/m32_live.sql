-- LIVE variant (generated from m32_key_counters.sql): no transaction wrapper; ends with a deliberate exception so the SQL tool rolls everything back
-- and returns the summary in the error text. Regenerate with scripts/make_live_tests.py; do not edit by hand.
-- Migration 32 acceptance tests: looking up an existing region, province, city or payment method uses no key
-- sequence value, new ones still get a key, and the two smallint counters were set back to the highest key in use.
-- One transaction, ALWAYS rolled back.
create temp table t_results (ok boolean, msg text);
create function pg_temp.chk(cond boolean, msg text) returns void language plpgsql as $$
begin insert into t_results values (coalesce(cond, false), msg); end $$;
create function pg_temp.seq(s text) returns bigint language sql as $$ select last_value from pg_sequences where schemaname || '.' || sequencename = s $$;

-- Earlier test files roll back their rows but not the sequence values they used, so check headroom, not equality.
select pg_temp.chk(pg_temp.seq('core.dim_region_region_key_seq') < 30000, 'the region key counter is well below its 32,767 limit');
select pg_temp.chk(pg_temp.seq('core.dim_payment_method_payment_method_key_seq') < 30000,
                   'the payment-method key counter is well below its 32,767 limit');

create temp table s as select integration._city_key('NCR', 'Metro Manila', 'Makati') as c1,
                              integration._payment_method_key('GCash') as m1;
create temp table before as select pg_temp.seq('core.dim_region_region_key_seq') r, pg_temp.seq('core.dim_province_province_key_seq') p,
                                   pg_temp.seq('core.dim_city_city_key_seq') c, pg_temp.seq('core.dim_payment_method_payment_method_key_seq') m;
-- 40,000 lookups of rows that already exist: more than a smallint counter holds
select count(distinct integration._city_key('NCR', 'Metro Manila', 'Makati')), count(distinct integration._payment_method_key('GCash'))
  from generate_series(1, 40000);
select pg_temp.chk((select r = pg_temp.seq('core.dim_region_region_key_seq') and p = pg_temp.seq('core.dim_province_province_key_seq')
                       and c = pg_temp.seq('core.dim_city_city_key_seq') and m = pg_temp.seq('core.dim_payment_method_payment_method_key_seq') from before),
                   '40,000 lookups of an existing region, province, city and payment method use no key values');
select pg_temp.chk((select c1 = integration._city_key('NCR', 'Metro Manila', 'Makati') and m1 = integration._payment_method_key('GCash') from s),
                   'the same names keep returning the same keys');
-- (a separate statement each: a query does not see rows that a function it calls inserts)
create temp table n as select integration._city_key('Region XI', 'Davao del Sur', 'Davao City') as c2,
                              integration._payment_method_key('Maya') as m2;
select pg_temp.chk((select c2 is not null and c2 = integration._city_key('Region XI', 'Davao del Sur', 'Davao City') from n)
                   and (select count(*) = 1 from core.dim_city where city_name = 'Davao City')
                   and (select count(*) = 1 from core.dim_region where region_name = 'Region XI'),
                   'a new region, province and city still get a key, once');
select pg_temp.chk((select m2 is not null and m2 = integration._payment_method_key('Maya') from n)
                   and (select count(*) = 1 from core.dim_payment_method where method_name = 'Maya'),
                   'a new payment method still gets a key, once');
select pg_temp.chk((select c.city_key = integration._city_key(null, null, null) from core.dim_city c
                      join core.dim_province p using (province_key) join core.dim_region r using (region_key)
                     where r.region_name = 'Unknown' and p.province_name = 'Unknown' and c.city_name = 'Unknown'),
                   'missing names still map to the Unknown city');
select pg_temp.chk((select count(*) = 0 from pg_proc p where p.oid in ('integration._city_key(text,text,text)'::regprocedure,
                     'integration._payment_method_key(text)'::regprocedure)
                     and (has_function_privilege('authenticated', p.oid, 'EXECUTE') or has_function_privilege('anon', p.oid, 'EXECUTE'))),
                   'the replaced functions are still not callable by anon or authenticated');

do $$
declare p int; f int; fl text;
begin
  select count(*) filter (where ok), count(*) filter (where not ok), coalesce(string_agg(msg, ' | ') filter (where not ok), 'none') into p, f, fl from t_results;
  raise exception 'LIVE_M32_RESULT passed=% failed=% failures=%', p, f, fl;
end $$;
