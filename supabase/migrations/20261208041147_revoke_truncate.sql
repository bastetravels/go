-- TRUNCATE ignores row-level security: no client role may ever have it.
revoke truncate, trigger, references on all tables in schema public from anon, authenticated;
alter default privileges in schema public revoke truncate, trigger, references on tables from anon, authenticated;
revoke delete on public.app_settings from anon, authenticated;;
