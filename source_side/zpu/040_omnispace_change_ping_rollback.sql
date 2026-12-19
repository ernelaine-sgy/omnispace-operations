-- Removes everything 040_omnispace_change_ping.sql created. ZPU's own tables and data are not touched.
do $$
declare t text;
begin
  foreach t in array array['products', 'product_costs', 'orders', 'order_items', 'order_returns', 'expenses'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop trigger if exists omnispace_change_ping on public.%I', t);
    end if;
  end loop;
end $$;
drop function if exists omnispace_api.change_ping();
drop function if exists omnispace_api.change_ping_hmac(text, text);
drop table if exists omnispace_api.change_ping_state;
drop table if exists omnispace_api.change_ping_config;
