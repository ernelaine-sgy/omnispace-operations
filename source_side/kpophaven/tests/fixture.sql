-- Minimal FICTIONAL rows for the local tests (no real customer; a walk-in pickup order needs no customer).
-- report_origin is given explicitly so the application's report_origin_for_write() default is not needed.
insert into public.branches (id, code, name, delivery_priority, active) values ('b0000000-0000-4000-8000-000000000001', 'BCD', 'Test branch', 1, true);
insert into public.categories (id, slug, name, display_only) values ('c0000000-0000-4000-8000-000000000001', 'albums', 'Albums', false);
insert into public.artists (id, name) values ('a0000000-0000-4000-8000-000000000001', 'Test Artist');
insert into public.products (id, slug, name, category_id, artist_id, description, featured, published, report_origin)
  values ('d0000000-0000-4000-8000-000000000001', 'test-album', 'Test Album', 'c0000000-0000-4000-8000-000000000001', 'a0000000-0000-4000-8000-000000000001', '', false, true, 'development');
insert into public.product_variants (id, product_id, sku, label, price_centavos, is_default, sellable, report_origin)
  values ('e0000000-0000-4000-8000-000000000001', 'd0000000-0000-4000-8000-000000000001', 'TST-ALB-1', 'Standard', 58000, true, true, 'development'),
         ('e0000000-0000-4000-8000-000000000002', 'd0000000-0000-4000-8000-000000000001', 'TST-ALB-2', 'Deluxe', 99000, false, true, 'development');
insert into public.inventory (branch_id, variant_id, on_hand, reserved) values ('b0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 10, 0);
insert into public.shipping_rules (version, shipping_centavos, free_threshold_centavos, cod_max_centavos, active) values (1, 18000, 250000, 1000000, true);
insert into public.orders (id, reference, branch_id, walk_in, method, fulfillment, payment, contact_snapshot, destination_snapshot,
                           shipping_rule_version, placed_at, subtotal_centavos, discount_centavos, shipping_centavos, report_origin)
  values ('f0000000-0000-4000-8000-000000000001', 'KPH-TEST-1', 'b0000000-0000-4000-8000-000000000001', true, 'pickup', 'placed', 'unpaid',
          '{}', '{}', 1, '2026-12-01 10:00:00+08', 157000, 0, 0, 'development');
insert into public.order_items (order_id, variant_id, name_snapshot, sku_snapshot, variant_snapshot, quantity, unit_price_centavos)
  values ('f0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000001', 'Test Album', 'TST-ALB-1', 'Standard', 1, 58000),
         ('f0000000-0000-4000-8000-000000000001', 'e0000000-0000-4000-8000-000000000002', 'Test Album', 'TST-ALB-2', 'Deluxe', 1, 99000);
insert into public.order_events (order_id, old_fulfillment, new_fulfillment, reason, occurred_at)
  values ('f0000000-0000-4000-8000-000000000001', 'placed', 'processing', 'test', '2026-12-02 09:00:00+08');
insert into public.claims (id, order_id, reason, state, created_at, inspected_at)
  values ('11000000-0000-4000-8000-000000000001', 'f0000000-0000-4000-8000-000000000001', 'damaged', 'approved', '2026-12-03 08:00:00+08', '2026-12-04 08:00:00+08');
