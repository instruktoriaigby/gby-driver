create extension if not exists pg_cron;

select cron.schedule(
  'journey-approval-mail',
  '* * * * *',
  $job$
    select net.http_post(
      url := 'https://mpinqqikfmzwionkynxh.supabase.co/functions/v1/journey-approval-mail',
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'x-journey-approval-secret', secret.decrypted_secret
      ),
      body := '{}'::jsonb,
      timeout_milliseconds := 60000
    )
    from vault.decrypted_secrets secret
    where secret.name = 'gby_journey_approval_job_secret';
  $job$
);
