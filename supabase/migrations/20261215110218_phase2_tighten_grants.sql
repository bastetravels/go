-- New functions get EXECUTE for PUBLIC by default; keep only the roles that need them.
revoke execute on function public.my_customer_id(), public.my_account(), public.customer_update_profile(text, text),
  public.customer_trips(), public.customer_confirm_trip(uuid, text, int, text), public.trip_lookup(text, text) from public;
grant execute on function public.my_customer_id(), public.my_account(), public.customer_update_profile(text, text),
  public.customer_trips(), public.customer_confirm_trip(uuid, text, int, text) to authenticated;
grant execute on function public.trip_lookup(text, text) to anon, authenticated;
