-- Milestone 1 / migration 1: logical areas of the central OmniSpace database.
-- Only the `api` schema is ever exposed through the Supabase Data API (see supabase/config.toml).
create schema if not exists app;         comment on schema app         is 'Application: settings, (M2) profiles and roles.';
create schema if not exists org;         comment on schema org         is 'Organization registry, connection config, capabilities.';
create schema if not exists integration; comment on schema integration is 'Sync batches, cursors, raw records, quarantine, reconciliation (M3).';
create schema if not exists core;        comment on schema core        is 'Central warehouse: dimensions and facts (M4, after grain approval).';
create schema if not exists reporting;   comment on schema reporting   is 'KPI views, daily summaries, OLAP (M5).';
create schema if not exists audit;       comment on schema audit       is 'Append-only audit log.';
create schema if not exists api;         comment on schema api         is 'The ONLY schema exposed to the browser: RPCs and security-invoker views.';
