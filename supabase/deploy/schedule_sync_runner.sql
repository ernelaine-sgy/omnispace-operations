-- Schedule the sync runner Edge Function every 5 minutes (System Documentation 22.5: the scheduler runs every
-- 5 minutes; each organization is pulled when its own interval, default 60 minutes, is due).
-- NOT A MIGRATION and NOT TESTED LOCALLY (pg_cron and pg_net do not exist in the local test database).
-- Run once in the central project's SQL editor, after: migration 29 is applied, the Edge Function "sync-runner" is
-- deployed, and its secret SYNC_RUNNER_TOKEN is set (Edge Functions > sync-runner > Secrets).
--
-- 1. Enable the extensions (Database > Extensions): pg_cron, pg_net.
-- 2. Store the same token in Vault (replace the placeholder; never commit the real value):
--      select vault.create_secret('<the SYNC_RUNNER_TOKEN value>', 'sync_runner_token', 'Invokes the sync-runner Edge Function');
-- 3. Schedule (replace <project-ref>):
select cron.schedule(
  'omnispace-sync-runner',
  '*/5 * * * *',
  $job$
    select net.http_post(
      url     := 'https://<project-ref>.supabase.co/functions/v1/sync-runner',
      headers := jsonb_build_object(
                   'Content-Type', 'application/json',
                   'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets where name = 'sync_runner_token')),
      body    := '{}'::jsonb,
      timeout_milliseconds := 150000);
  $job$
);
-- Check:   select jobid, schedule, active from cron.job where jobname = 'omnispace-sync-runner';
--          select status_code, created from net._http_response order by created desc limit 5;
-- Pause:   select cron.unschedule('omnispace-sync-runner');
