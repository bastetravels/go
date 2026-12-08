
create extension if not exists pg_cron;
select cron.schedule('baste-run-timers', '*/5 * * * *', $$select public.run_timers()$$);;
