-- Milestone 1 / migration 6: reference data stated in the approved documents. Nothing is invented.
-- ZPU is deliberately NOT seeded: its organization code and adapter are not approved (D9).
insert into org.organization (org_code, org_name, industry, hq_city) values
  ('PSG',  'ProSportsGear PH', 'Sports equipment and sporting goods retail', 'Bacolod City'),
  ('KPOP', 'KpopHAVEN PH',     'K-pop merchandise retail',                   'Bacolod City');

insert into org.org_connection (org_key)
  select org_key from org.organization;   -- disabled, transport 'undecided' until D3 is decided

-- Only values given in the system documentation. reconciliation_tolerance_php, thresholds, retention
-- and export limits have no approved value yet (D12) and are intentionally absent.
insert into app.system_settings (setting_key, setting_value) values
  ('workspace_name',        '"OmniSpace Operations"'),
  ('base_currency',         '"PHP"'),
  ('sync_interval_minutes', '60'),
  ('default_date_range',    '"last_30_days"');

select audit.write_event('migration.seed_reference', 'org.organization', null, null, 'success',
                         '{"organizations":["PSG","KPOP"],"zpu":"not seeded (D9)"}'::jsonb, 'system');
