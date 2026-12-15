-- Phase 2 (15 Dec 2026): mobile + 6-digit OTP login and customer accounts.
-- OTP codes are never stored: only HMAC-SHA256(pepper, phone:code), computed in the auth-otp Edge Function.
-- Every function here is called only by the auth-otp Edge Function (service role) or by the signed-in user;
-- roles come from the partners/customers/admins tables, never from the browser.

create table public.otp_challenges (
  id uuid primary key default gen_random_uuid(),
  phone text not null check (phone ~ '^[6-9][0-9]{9}$'),
  purpose text not null check (purpose in ('customer','partner','fleet','driver')),
  code_hash text not null,
  expires_at timestamptz not null,
  attempts int not null default 0,
  consumed_at timestamptz,
  provider text not null default '',
  provider_ref text not null default '',
  created_at timestamptz not null default now()
);
create index otp_challenges_phone_idx on public.otp_challenges(phone, created_at desc);

-- One login identity per mobile number (existing partner logins are reused, never duplicated).
create table public.phone_identities (
  phone text primary key check (phone ~ '^[6-9][0-9]{9}$'),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  last_login_at timestamptz
);

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users(id) on delete set null,
  phone text not null unique check (phone ~ '^[6-9][0-9]{9}$'),
  name text not null default '',
  email text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger customers_touch before update on public.customers for each row execute function public.touch_updated_at();

create table public.auth_events (
  id bigint generated always as identity primary key,
  phone_masked text not null default '',
  purpose text not null default '',
  event text not null,             -- otp_sent, otp_send_failed, otp_ok, otp_wrong, otp_locked, otp_expired, login, refused
  detail text not null default '',
  created_at timestamptz not null default now()
);
create index auth_events_created_idx on public.auth_events(id desc);

alter table public.leads add column if not exists customer_id uuid references public.customers(id);
alter table public.leads add column if not exists customer_feedback_verified boolean not null default false;
create index if not exists leads_customer_idx on public.leads(customer_id, created_at desc);

alter table public.otp_challenges enable row level security;
alter table public.phone_identities enable row level security;
alter table public.customers enable row level security;
alter table public.auth_events enable row level security;
revoke all on public.otp_challenges, public.phone_identities, public.auth_events from anon, authenticated;
revoke all on public.customers from anon;
revoke insert, update, delete, truncate on public.customers from authenticated;
create policy admin_read on public.customers for select to authenticated using (public.is_admin());
create policy customer_self on public.customers for select to authenticated using (user_id = auth.uid());
create policy admin_read on public.auth_events for select to authenticated using (public.is_admin());
grant select on public.auth_events to authenticated;

-- ── OTP (service role only) ─────────────────────────────────────────
create or replace function public.auth_log(p_phone text, p_purpose text, p_event text, p_detail text default '')
returns void language sql security definer set search_path = '' as $$
  insert into public.auth_events(phone_masked, purpose, event, detail)
  values (public.mask_phone(p_phone), coalesce(p_purpose, ''), p_event, left(coalesce(p_detail, ''), 200))
$$;

-- Creates a challenge unless a limit applies. Limits: 60 s between codes, 5 codes per number per hour.
create or replace function public.otp_create(p_phone text, p_purpose text, p_code_hash text, p_ttl_seconds int default 300)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare last_at timestamptz; v_id uuid;
begin
  if p_phone !~ '^[6-9][0-9]{9}$' then return jsonb_build_object('ok', false, 'error', 'bad_phone'); end if;
  select max(created_at) into last_at from public.otp_challenges where phone = p_phone;
  if last_at > now() - interval '60 seconds' then
    return jsonb_build_object('ok', false, 'error', 'cooldown', 'retry_in', ceil(extract(epoch from (last_at + interval '60 seconds' - now())))::int);
  end if;
  if not public.rate_hit('otp:' || p_phone, 5, interval '1 hour') then
    perform public.auth_log(p_phone, p_purpose, 'refused', 'hourly limit');
    return jsonb_build_object('ok', false, 'error', 'too_many');
  end if;
  update public.otp_challenges set consumed_at = now() where phone = p_phone and consumed_at is null;
  insert into public.otp_challenges(phone, purpose, code_hash, expires_at)
  values (p_phone, p_purpose, p_code_hash, now() + make_interval(secs => greatest(60, least(p_ttl_seconds, 900))))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.otp_mark_sent(p_id uuid, p_provider text, p_ref text, p_ok boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare c public.otp_challenges;
begin
  update public.otp_challenges set provider = left(coalesce(p_provider, ''), 30), provider_ref = left(coalesce(p_ref, ''), 100),
    consumed_at = case when p_ok then consumed_at else now() end
  where id = p_id returning * into c;
  perform public.auth_log(c.phone, c.purpose, case when p_ok then 'otp_sent' else 'otp_send_failed' end, p_provider);
end $$;

-- Checks a code. 5 wrong tries kill the code. A used or expired code never works again.
create or replace function public.otp_check(p_phone text, p_purpose text, p_code_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c public.otp_challenges;
begin
  select * into c from public.otp_challenges
  where phone = p_phone and purpose = p_purpose and consumed_at is null
  order by created_at desc limit 1 for update;
  if c.id is null or c.expires_at <= now() then
    perform public.auth_log(p_phone, p_purpose, 'otp_expired');
    return jsonb_build_object('ok', false, 'error', 'expired');
  end if;
  if c.code_hash <> p_code_hash then
    update public.otp_challenges set attempts = attempts + 1,
      consumed_at = case when attempts + 1 >= 5 then now() else null end where id = c.id;
    perform public.auth_log(p_phone, p_purpose, case when c.attempts + 1 >= 5 then 'otp_locked' else 'otp_wrong' end);
    return jsonb_build_object('ok', false, 'error', case when c.attempts + 1 >= 5 then 'locked' else 'wrong' end,
                              'tries_left', greatest(0, 4 - c.attempts));
  end if;
  update public.otp_challenges set consumed_at = now() where id = c.id;
  perform public.auth_log(p_phone, p_purpose, 'otp_ok');
  return jsonb_build_object('ok', true);
end $$;

-- Which login user owns this number? Reuses an existing partner login; never creates duplicates.
create or replace function public.identity_for_phone(p_phone text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'user_id', coalesce((select user_id from public.phone_identities where phone = p_phone),
                        (select user_id from public.partners where phone = p_phone and user_id is not null),
                        (select user_id from public.customers where phone = p_phone and user_id is not null)),
    'partner_status', (select status from public.partners where phone = p_phone))
$$;

create or replace function public.auth_user_by_email(p_email text)
returns uuid language sql stable security definer set search_path = '' as $$
  select id from auth.users where lower(email) = lower(p_email) limit 1
$$;

-- Records the login, makes sure a customer record exists when asked, and links past enquiries by number.
create or replace function public.identity_login(p_phone text, p_user uuid, p_purpose text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_customer uuid; linked int := 0;
begin
  insert into public.phone_identities(phone, user_id, last_login_at) values (p_phone, p_user, now())
  on conflict (phone) do update set last_login_at = now()
    where public.phone_identities.user_id = excluded.user_id;
  if not exists (select 1 from public.phone_identities where phone = p_phone and user_id = p_user) then
    raise exception 'identity mismatch';
  end if;
  if p_purpose = 'customer' then
    insert into public.customers(user_id, phone, name)
    values (p_user, p_phone, coalesce((select name from public.leads where phone = p_phone and name <> '' order by created_at desc limit 1), ''))
    on conflict (phone) do update set user_id = coalesce(public.customers.user_id, excluded.user_id)
    returning id into v_customer;
    update public.leads set customer_id = v_customer where phone = p_phone and customer_id is null;
    get diagnostics linked = row_count;
  end if;
  perform public.auth_log(p_phone, p_purpose, 'login', case when linked > 0 then format('%s enquiries linked', linked) else '' end);
  return jsonb_build_object('ok', true, 'customer_id', v_customer, 'linked', linked);
end $$;

-- ── signed-in user ──────────────────────────────────────────────────
create or replace function public.my_customer_id() returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.customers where user_id = auth.uid()
$$;

create or replace function public.my_account()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'phone', (select phone from public.phone_identities where user_id = auth.uid()),
    'customer', (select jsonb_build_object('id', c.id, 'name', c.name, 'email', c.email) from public.customers c where c.user_id = auth.uid()),
    'partner_status', (select status from public.partners where user_id = auth.uid()),
    'is_admin', public.is_admin())
$$;

create or replace function public.customer_update_profile(p_name text, p_email text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.my_customer_id() is null then raise exception 'Please sign in again'; end if;
  if coalesce(p_email, '') <> '' and p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Please enter a valid email'; end if;
  update public.customers set name = left(trim(coalesce(p_name, '')), 80), email = left(trim(coalesce(p_email, '')), 120)
  where id = public.my_customer_id();
end $$;

-- The customer's own enquiries. Partner name and number appear only once a partner has taken the trip.
create or replace function public.customer_trips()
returns table(lead_id uuid, code text, created_at timestamptz, trip_type text, pickup text, dropoff text, travel_date date,
              travel_time text, vehicle text, passengers int, distance_km int, est_fare numeric, stage text,
              partner_name text, partner_phone text, answered text, rating int)
language sql stable security definer set search_path = '' as $$
  select l.id, l.code, l.created_at, l.trip_type, l.pickup, l.dropoff, l.travel_date, l.travel_time, l.vehicle, l.passengers,
         l.distance_km, l.est_fare,
         case when l.status in ('new','offered','unassigned') then 'finding'
              when l.status in ('assigned','contacted') then 'confirmed'
              when l.status = 'completed' then 'completed'
              when l.status in ('cancel_requested','cancelled','lost') then 'cancelled'
              else 'closed' end,
         case when l.status in ('assigned','contacted','completed') then coalesce(nullif(p.business_name, ''), p.owner_name) end,
         case when l.status in ('assigned','contacted') then coalesce(nullif(p.whatsapp, ''), p.phone) end,
         l.customer_trip_done, l.customer_rating
  from public.leads l
  left join public.partners p on p.id = l.assigned_partner
  where l.status <> 'spam'
    and (l.customer_id = public.my_customer_id()
         or l.phone = (select c.phone from public.customers c where c.user_id = auth.uid()))
  order by l.created_at desc limit 100
$$;

-- Shared feedback logic (the /trip.html link and the signed-in customer both use it).
create or replace function public.apply_customer_feedback(p_lead uuid, p_trip_done text, p_rating int, p_comment text, p_verified boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare l public.leads;
begin
  select * into l from public.leads where id = p_lead for update;
  if l.id is null then raise exception 'Booking not found'; end if;
  if p_trip_done not in ('yes','no','cancelled') then raise exception 'Please choose an answer'; end if;
  update public.leads set customer_trip_done = p_trip_done,
    customer_rating = case when p_rating between 1 and 5 then p_rating else customer_rating end,
    customer_feedback = left(coalesce(p_comment, ''), 1000),
    customer_feedback_verified = p_verified,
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
  perform public.log_event(l.id, l.assigned_partner, 'customer', 'feedback', format('Customer%s: trip %s%s',
    case when p_verified then ' (OTP-verified)' else '' end, p_trip_done,
    case when p_rating between 1 and 5 then format(' · rating %s/5', p_rating) else '' end));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.customer_feedback(p_code text, p_phone_last4 text, p_trip_done text, p_rating int, p_comment text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_id uuid; k text := 'trip:' || upper(left(coalesce(p_code, ''), 12));
begin
  if public.rate_blocked(k, 6, interval '1 hour') then
    return jsonb_build_object('ok', false, 'error', 'Too many tries. Please call Baste Travels on +91 75079 58364.');
  end if;
  select id into v_id from public.leads where code = upper(p_code) and right(phone, 4) = p_phone_last4;
  if v_id is null then
    perform public.rate_hit(k, 6, interval '1 hour');
    return jsonb_build_object('ok', false, 'error', 'Booking not found. Check the code and the last 4 digits of your number.');
  end if;
  -- an admin recording the customer's answer from a call counts as verified
  return public.apply_customer_feedback(v_id, p_trip_done, p_rating, p_comment, public.is_admin());
end $$;

create or replace function public.customer_confirm_trip(p_lead uuid, p_trip_done text, p_rating int, p_comment text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.customer_trips() t where t.lead_id = p_lead) then raise exception 'Trip not found'; end if;
  return public.apply_customer_feedback(p_lead, p_trip_done, p_rating, p_comment, true);
end $$;

-- cleanup: OTP rows and auth logs older than 30 days
select cron.schedule('baste-prune-auth', '27 21 * * *',
  $$delete from public.otp_challenges where created_at < now() - interval '30 days';
    delete from public.auth_events where created_at < now() - interval '90 days'$$);

-- grants
revoke execute on function public.auth_log(text, text, text, text), public.otp_create(text, text, text, int),
  public.otp_mark_sent(uuid, text, text, boolean), public.otp_check(text, text, text), public.identity_for_phone(text),
  public.auth_user_by_email(text), public.identity_login(text, uuid, text), public.apply_customer_feedback(uuid, text, int, text, boolean)
  from public, anon, authenticated;
grant execute on function public.auth_log(text, text, text, text), public.otp_create(text, text, text, int),
  public.otp_mark_sent(uuid, text, text, boolean), public.otp_check(text, text, text), public.identity_for_phone(text),
  public.auth_user_by_email(text), public.identity_login(text, uuid, text) to service_role;
grant execute on function public.my_customer_id(), public.my_account(), public.customer_update_profile(text, text),
  public.customer_trips(), public.customer_confirm_trip(uuid, text, int, text) to authenticated;
grant execute on function public.customer_feedback(text, text, text, int, text) to anon, authenticated;
