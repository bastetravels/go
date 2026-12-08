
revoke execute on function public.close_intake_followups(), public.touch_updated_at(), public.run_timers(),
  public.wallet_post(uuid, numeric, text, uuid, text, text, uuid), public.offer_lead_internal(uuid, uuid[], text),
  public.log_event(uuid, uuid, text, text, text, jsonb), public.lead_fee(int) from public, anon, authenticated;
alter default privileges in schema public revoke execute on functions from public, anon, authenticated;;
