-- Defence in depth: money/audit tables are written only by SECURITY DEFINER functions.
revoke insert, update, delete on public.wallet_ledger, public.topup_orders, public.lead_offers, public.lead_events, public.admins from authenticated, anon;
revoke insert, delete on public.partners from authenticated, anon;
revoke delete on public.leads from authenticated, anon;;
