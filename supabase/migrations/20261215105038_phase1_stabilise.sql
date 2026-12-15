-- Phase 1 (15 Dec 2026): stabilise the live marketplace without changing its business rules.
-- S1 no wallet below ₹0 unless the owner allows it (trip true-ups exempt: they record kilometres actually driven).
-- S2 admin can assign only to an approved partner.
-- S3 /trip.html: at most 6 wrong "last 4 digits" tries per booking code per hour.
-- S5 a lead marked assigned/contacted/completed/cancel_requested must have a partner.

alter table public.app_settings add column if not exists allow_negative_wallet boolean not null default false;

-- S1 ─ the only place a balance changes now refuses to go below zero.
create or replace function public.wallet_post(p_partner uuid, p_amount numeric, p_kind text, p_lead uuid, p_ref text, p_note text, p_by uuid)
returns numeric language plpgsql security definer set search_path = '' as $$
declare bal numeric;
begin
  update public.partners set wallet_balance = wallet_balance + p_amount where id = p_partner returning wallet_balance into bal;
  if bal is null then raise exception 'partner not found'; end if;
  if p_amount < 0 and bal < 0 and p_kind <> 'true_up'
     and not coalesce((select allow_negative_wallet from public.app_settings where id = 1), false) then
    raise exception 'Wallet would go below ₹0 (₹%). Top up the wallet first.', bal;
  end if;
  insert into public.wallet_ledger(partner_id, amount, balance_after, kind, lead_id, reference, note, created_by)
  values (p_partner, p_amount, bal, p_kind, p_lead, coalesce(p_ref, ''), coalesce(p_note, ''), p_by);
  return bal;
end $$;

-- S2 ─ same body as before plus the partner-status check.
create or replace function public.admin_assign(p_lead uuid, p_partner uuid, p_charge boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
declare l public.leads; s public.app_settings; fee numeric := 0; bal numeric;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  if not exists (select 1 from public.partners where id = p_partner and status = 'approved') then
    raise exception 'This partner is not approved. Approve the partner first.';
  end if;
  select * into l from public.leads where id = p_lead for update;
  if l.status not in ('new','offered','unassigned') then raise exception 'lead is %', l.status; end if;
  if l.distance_km is null then raise exception 'set the trip distance (km) first'; end if;
  select * into s from public.app_settings where id = 1;
  if p_charge then
    fee := public.lead_fee(l.distance_km);
    bal := public.wallet_post(p_partner, -fee, 'lead_fee', l.id, l.code, format('Lead fee %s km (assigned by admin)', l.distance_km), auth.uid());
  end if;
  update public.lead_offers set status = 'withdrawn', responded_at = now() where lead_id = l.id and status = 'offered';
  update public.leads set status = 'assigned', assigned_partner = p_partner, assigned_at = now(), fee_km = l.distance_km, fee_amount = fee where id = l.id;
  update public.followups set done_at = now(), outcome = 'assigned' where lead_id = l.id and kind = 'unassigned_lead' and done_at is null;
  insert into public.followups(lead_id, partner_id, audience, kind, due_at, note)
  values (l.id, p_partner, 'partner', 'partner_contact', now() + make_interval(mins => s.contact_confirm_minutes), 'Partner must call the customer and mark "Contacted".')
  on conflict do nothing;
  insert into public.followups(lead_id, partner_id, audience, kind, due_at, note)
  values (l.id, p_partner, 'customer', 'customer_check',
          greatest(coalesce(l.travel_date::timestamptz + interval '20 hours', now()) + make_interval(hours => s.customer_check_hours), now() + interval '2 hours'),
          'Ask the customer: did the trip happen, how was it?')
  on conflict do nothing;
  perform public.log_event(l.id, p_partner, 'admin', 'assigned', format('Assigned by admin · fee ₹%s', fee));
end $$;

-- S3 ─ generic fixed-window counter (also used by OTP login).
create table if not exists public.rate_limits (
  key text primary key,
  window_start timestamptz not null default now(),
  hits int not null default 0
);
alter table public.rate_limits enable row level security;
revoke all on public.rate_limits from anon, authenticated;

-- Records one hit; true while the key is within p_max hits for the current window.
create or replace function public.rate_hit(p_key text, p_max int, p_window interval)
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  insert into public.rate_limits as r (key, window_start, hits) values (p_key, now(), 1)
  on conflict (key) do update set
    hits = case when r.window_start < now() - p_window then 1 else r.hits + 1 end,
    window_start = case when r.window_start < now() - p_window then now() else r.window_start end
  returning hits into n;
  return n <= p_max;
end $$;

create or replace function public.rate_blocked(p_key text, p_max int, p_window interval)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.rate_limits where key = p_key and window_start >= now() - p_window and hits >= p_max)
$$;

-- trip_lookup: wrong guesses now count; returns null when not found (as before) or {blocked:true}.
drop function if exists public.trip_lookup(text, text);
create function public.trip_lookup(p_code text, p_phone_last4 text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare k text := 'trip:' || upper(left(coalesce(p_code, ''), 12)); r jsonb;
begin
  if public.rate_blocked(k, 6, interval '1 hour') then
    return jsonb_build_object('blocked', true);
  end if;
  select jsonb_build_object('code', l.code, 'pickup', l.pickup, 'dropoff', l.dropoff, 'travel_date', l.travel_date,
                            'status', l.status, 'answered', l.customer_trip_done is not null)
    into r
  from public.leads l where l.code = upper(p_code) and right(l.phone, 4) = p_phone_last4;
  if r is null then perform public.rate_hit(k, 6, interval '1 hour'); end if;
  return r;
end $$;

-- customer_feedback: a wrong code/digits now returns {ok:false} (so the try is counted) instead of an error.
create or replace function public.customer_feedback(p_code text, p_phone_last4 text, p_trip_done text, p_rating int, p_comment text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare l public.leads; k text := 'trip:' || upper(left(coalesce(p_code, ''), 12));
begin
  if public.rate_blocked(k, 6, interval '1 hour') then
    return jsonb_build_object('ok', false, 'error', 'Too many tries. Please call Baste Travels on +91 75079 58364.');
  end if;
  select * into l from public.leads where code = upper(p_code) and right(phone, 4) = p_phone_last4 for update;
  if l.id is null then
    perform public.rate_hit(k, 6, interval '1 hour');
    return jsonb_build_object('ok', false, 'error', 'Booking not found. Check the code and the last 4 digits of your number.');
  end if;
  if p_trip_done not in ('yes','no','cancelled') then raise exception 'Please choose an answer'; end if;
  update public.leads set customer_trip_done = p_trip_done,
    customer_rating = case when p_rating between 1 and 5 then p_rating else customer_rating end,
    customer_feedback = left(coalesce(p_comment, ''), 1000),
    flagged = flagged or (p_trip_done = 'yes' and l.status in ('assigned','contacted','cancel_requested')) or (p_trip_done <> 'yes' and l.status = 'completed'),
    flag_reason = case
      when p_trip_done = 'yes' and l.status = 'cancel_requested' then 'Customer says the trip happened, partner reported a cancellation'
      when p_trip_done = 'yes' and l.status in ('assigned','contacted') then 'Customer says the trip happened, partner has not reported it'
      when p_trip_done <> 'yes' and l.status = 'completed' then 'Partner reported completed, customer says it did not happen'
      else flag_reason end
  where id = l.id;
  if p_rating between 1 and 5 and l.assigned_partner is not null and l.customer_rating is null then
    update public.partners set rating_sum = rating_sum + p_rating, rating_count = rating_count + 1 where id = l.assigned_partner;
  end if;
  update public.followups set done_at = now(), outcome = 'customer_' || p_trip_done where lead_id = l.id and kind = 'customer_check' and done_at is null;
  if p_trip_done = 'yes' and l.status in ('assigned','contacted') then
    insert into public.followups(lead_id, partner_id, audience, kind, note)
    values (l.id, l.assigned_partner, 'partner', 'partner_report', 'Customer confirmed the trip. Partner must report kilometres.') on conflict do nothing;
  end if;
  perform public.log_event(l.id, l.assigned_partner, 'customer', 'feedback', format('Customer: trip %s%s', p_trip_done,
    case when p_rating between 1 and 5 then format(' · rating %s/5', p_rating) else '' end));
  return jsonb_build_object('ok', true);
end $$;

-- S5 ─ partner-stage statuses need a partner (all live rows already comply).
alter table public.leads drop constraint if exists leads_partner_stage_has_partner;
alter table public.leads add constraint leads_partner_stage_has_partner
  check (status not in ('assigned','contacted','completed','cancel_requested') or assigned_partner is not null);

-- housekeeping: old counters are deleted daily.
select cron.schedule('baste-prune', '17 21 * * *', $$delete from public.rate_limits where window_start < now() - interval '2 days'$$);

-- grants (default privileges already revoke EXECUTE from client roles on new functions)
revoke execute on function public.rate_hit(text, int, interval), public.rate_blocked(text, int, interval) from public, anon, authenticated;
grant execute on function public.trip_lookup(text, text), public.customer_feedback(text, text, text, int, text) to anon, authenticated;
