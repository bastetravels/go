-- Baste Travels app, Phase 3: partner board, trip meter, dues and Swipe to pay.
-- Plan approved by the owner 16 Dec 2026 (Claude Doc "baste travels: trip, meter and payment workflow plan",
-- all 11 decisions approved). Additive: new columns, a new table, new functions; check constraints only WIDENED;
-- nothing existing is deleted. Money is worked out only here.

------------------------------------------------------------------------------------------------
-- 1. Settings the admin controls (defaults = the approved decisions)
------------------------------------------------------------------------------------------------
alter table public.app_settings
  add column if not exists lead_distribution text not null default 'board_then_admin'
    check (lead_distribution in ('manual','board','board_then_admin')),
  add column if not exists board_minutes int not null default 15 check (board_minutes between 1 and 1440),
  add column if not exists call_deadline_minutes int not null default 30 check (call_deadline_minutes between 5 and 1440),
  add column if not exists max_uncalled_claims int not null default 3 check (max_uncalled_claims between 1 and 50),
  add column if not exists odo_tolerance_km int not null default 2 check (odo_tolerance_km between 0 and 50),
  add column if not exists low_km_ratio numeric(4,2) not null default 0.80 check (low_km_ratio between 0 and 1),
  add column if not exists customer_reading_hours int not null default 24 check (customer_reading_hours between 1 and 168),
  add column if not exists charge_due_days int not null default 3 check (charge_due_days between 0 and 60),
  add column if not exists due_limit numeric(10,2) not null default 2000 check (due_limit >= 0);

------------------------------------------------------------------------------------------------
-- 2. Columns
------------------------------------------------------------------------------------------------
alter table public.leads
  add column if not exists on_board boolean not null default false,
  add column if not exists on_board_until timestamptz,          -- null while on the board = no time limit
  add column if not exists claimed_via text check (claimed_via in ('board','admin')),
  add column if not exists called_at timestamptz,
  add column if not exists platform_rate numeric(6,2) check (platform_rate > 0);  -- frozen when a partner gets the trip
create index if not exists leads_board_idx on public.leads(on_board, created_at desc) where on_board;
create index if not exists leads_assigned_uncalled_idx on public.leads(assigned_partner) where called_at is null and assigned_partner is not null;

alter table public.partners
  add column if not exists due_limit numeric(10,2) check (due_limit >= 0),   -- null = the default in app_settings
  add column if not exists missed_calls int not null default 0;

alter table public.trips
  add column if not exists fare_rate numeric(8,2) check (fare_rate >= 0),          -- agreed ₹/km with the customer
  add column if not exists fare_min_km_per_day int check (fare_min_km_per_day between 0 and 2000),
  add column if not exists fare_driver_allowance numeric(8,2) check (fare_driver_allowance >= 0),
  add column if not exists fare_extras text not null default '',
  add column if not exists fare_confirmed_at timestamptz,
  add column if not exists fare_disputed_at timestamptz,
  add column if not exists fare_dispute_note text not null default '',
  add column if not exists odo_start_photo text not null default '',
  add column if not exists started_at timestamptz,
  add column if not exists ended_at timestamptz,
  add column if not exists cust_odo_start int check (cust_odo_start >= 0),
  add column if not exists cust_odo_end int check (cust_odo_end >= 0),
  add column if not exists cust_odo_start_at timestamptz,
  add column if not exists cust_odo_end_at timestamptz,
  add column if not exists km_status text not null default 'pending'
    check (km_status in ('pending','waiting_customer','matched','auto','flagged','resolved')),
  add column if not exists km_note text not null default '';

alter table public.partner_charges
  add column if not exists due_at timestamptz,
  add column if not exists paid_at timestamptz;

-- widen allowed values (old values all stay valid)
alter table public.trips drop constraint if exists trips_status_check;
alter table public.trips add constraint trips_status_check
  check (status in ('awaiting_confirmation','confirmed','in_progress','ended','completed','cancelled'));
alter table public.partner_charges drop constraint if exists partner_charges_status_check;
alter table public.partner_charges add constraint partner_charges_status_check check (status in ('due','paid','waived'));
alter table public.followups drop constraint if exists followups_kind_check;
alter table public.followups add constraint followups_kind_check check (kind in (
  'partner_contact','customer_check','unassigned_lead','partner_report','cancel_review','low_balance','new_partner','new_lead',
  'km_check','fare_dispute','overdue_charge'));

------------------------------------------------------------------------------------------------
-- 3. Razorpay orders for Swipe to pay (written only by the charge-pay edge function and the webhook)
------------------------------------------------------------------------------------------------
create table if not exists public.partner_pay_orders (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id),
  amount numeric(10,2) not null check (amount > 0),
  charge_ids uuid[] not null default '{}',
  razorpay_order_id text unique,
  razorpay_payment_id text unique,
  status text not null default 'created' check (status in ('created','paid','failed')),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);
create index if not exists partner_pay_orders_partner_idx on public.partner_pay_orders(partner_id, created_at desc);
alter table public.partner_pay_orders enable row level security;
revoke all on public.partner_pay_orders from anon, authenticated;
grant select on public.partner_pay_orders to authenticated;
drop policy if exists admin_read on public.partner_pay_orders;
create policy admin_read on public.partner_pay_orders for select to authenticated using ((select public.is_admin()));
drop policy if exists partner_own on public.partner_pay_orders;
create policy partner_own on public.partner_pay_orders for select to authenticated using (partner_id = (select public.my_partner_id()));

------------------------------------------------------------------------------------------------
-- 4. New enquiries go to the board (by the admin's setting); the rate is frozen when a partner gets a trip
------------------------------------------------------------------------------------------------
create or replace function public.app_lead_distribute() returns trigger
language plpgsql security definer set search_path = '' as $$
declare s public.app_settings;
begin
  select * into s from public.app_settings where id = 1;
  if new.status in ('new','unassigned') and new.assigned_partner is null and s.lead_distribution in ('board','board_then_admin') then
    new.on_board := true;
    new.on_board_until := case when s.lead_distribution = 'board_then_admin' then now() + make_interval(mins => s.board_minutes) end;
  end if;
  return new;
end $$;
drop trigger if exists leads_distribute on public.leads;
create trigger leads_distribute before insert on public.leads for each row execute function public.app_lead_distribute();

create or replace function public.app_lead_freeze_rate() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.assigned_partner is not null and new.assigned_partner is distinct from old.assigned_partner then
    new.platform_rate := public.app_rate(new.assigned_partner);
    new.on_board := false;
    new.on_board_until := null;
    new.called_at := null;
    -- set by partner_claim in the same update; anything else (admin_assign, reassignment) is the admin
    new.claimed_via := case when new.claimed_via is distinct from old.claimed_via then new.claimed_via else 'admin' end;
  elsif new.assigned_partner is null and old.assigned_partner is not null then
    new.platform_rate := null;
    new.called_at := null;
    new.claimed_via := null;
  end if;
  return new;
end $$;
drop trigger if exists leads_freeze_rate on public.leads;
create trigger leads_freeze_rate before update of assigned_partner on public.leads for each row execute function public.app_lead_freeze_rate();

------------------------------------------------------------------------------------------------
-- 5. Dues: what a partner owes, and whether that stops new work
------------------------------------------------------------------------------------------------
-- {due, overdue, limit, blocked, reason}
create or replace function public.app_partner_dues(p_partner uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
  with c as (select * from public.partner_charges where partner_id = p_partner and status = 'due'),
  lim as (select coalesce((select due_limit from public.partners where id = p_partner),
                          (select due_limit from public.app_settings where id = 1)) v)
  select jsonb_build_object(
    'due', (select coalesce(sum(amount), 0) from c),
    'overdue', (select coalesce(sum(amount), 0) from c where due_at < now()),
    'limit', (select v from lim),
    'blocked', (select coalesce(sum(amount), 0) from c where due_at < now()) > 0
               or (select coalesce(sum(amount), 0) from c) > (select v from lim),
    'reason', case when (select coalesce(sum(amount), 0) from c where due_at < now()) > 0 then 'overdue'
                   when (select coalesce(sum(amount), 0) from c) > (select v from lim) then 'over_limit' end)
$$;

-- spends money received that is not yet matched to a charge, oldest charge first (the chosen charges first)
create or replace function public.app_allocate_payments(p_partner uuid, p_first uuid[] default '{}') returns void
language plpgsql security definer set search_path = '' as $$
declare pool numeric; c record;
begin
  perform 1 from public.partners where id = p_partner for update;   -- one allocation per partner at a time
  pool := (select coalesce(sum(amount), 0) from public.partner_payments where partner_id = p_partner)
        - (select coalesce(sum(amount), 0) from public.partner_charges where partner_id = p_partner and status = 'paid');
  for c in select id, amount from public.partner_charges
            where partner_id = p_partner and status = 'due'
            order by (id = any(p_first)) desc, created_at loop
    exit when pool < c.amount;
    update public.partner_charges set status = 'paid', paid_at = now() where id = c.id;
    pool := pool - c.amount;
  end loop;
end $$;

------------------------------------------------------------------------------------------------
-- 6. Partner board
------------------------------------------------------------------------------------------------
-- city-level place name: "Pune Airport (Lohegaon), Pune, Maharashtra" -> "Pune"
create or replace function public.app_city(p text) returns text
language sql immutable set search_path = '' as $$
  select case when array_length(a, 1) >= 3 then trim(a[array_length(a, 1) - 1]) else trim(a[1]) end
  from (select string_to_array(coalesce(p, ''), ',') a) x
$$;

-- whether a partner may see and claim an enquiry (vehicle, area, approved, postpaid)
create or replace function public.app_board_match(p_partner uuid, p_lead uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.partners p, public.leads l
    where p.id = p_partner and l.id = p_lead and p.status = 'approved' and p.billing_mode = 'postpaid'
      and (l.vehicle = 'any' or cardinality(p.vehicle_types) = 0 or l.vehicle = any(p.vehicle_types))
      and (cardinality(p.service_areas) = 0 or exists (
            select 1 from unnest(p.service_areas) a
            where length(trim(a)) > 1 and (l.pickup ilike '%' || trim(a) || '%' or l.dropoff ilike '%' || trim(a) || '%'))))
$$;

create or replace function public.partner_board() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); d jsonb; s public.app_settings; uncalled int;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into s from public.app_settings where id = 1;
  d := public.app_partner_dues(me);
  uncalled := (select count(*) from public.leads where assigned_partner = me and called_at is null
                  and status in ('assigned','contacted') and claimed_via = 'board');
  return jsonb_build_object(
    'mode', s.lead_distribution,
    'dues', d,
    'uncalled', uncalled,
    'max_uncalled', s.max_uncalled_claims,
    'call_minutes', s.call_deadline_minutes,
    'billing_mode', (select billing_mode from public.partners where id = me),
    'items', case when (d->>'blocked')::boolean then '[]'::jsonb else (
      select coalesce(jsonb_agg(jsonb_build_object(
        'lead_id', l.id, 'code', l.code, 'created_at', l.created_at, 'until', l.on_board_until,
        'from_city', public.app_city(l.pickup),
        'to_place', trim(split_part(l.dropoff, ',', 1)), 'to_city', public.app_city(l.dropoff),
        'stops', cardinality(l.extra_stops), 'distance_km', l.distance_km, 'vehicle', l.vehicle,
        'travel_type', coalesce(nullif(l.travel_type, ''), l.trip_type), 'travel_date', l.travel_date,
        'return_date', l.return_date, 'passengers', l.passengers,
        'est_charge', case when l.distance_km is not null then round(l.distance_km * public.app_rate(me), 2) end)
        order by l.created_at desc), '[]')
      from public.leads l
      where l.on_board and l.assigned_partner is null and l.status in ('new','unassigned','offered')
        and (l.on_board_until is null or l.on_board_until > now())
        and (l.travel_date is null or l.travel_date >= current_date)
        and public.app_board_match(me, l.id)
        and not exists (select 1 from public.lead_events e where e.lead_id = l.id and e.partner_id = me and e.kind in ('declined','call_missed'))
      limit 100) end);
end $$;

-- first partner to claim gets the trip; the row lock makes two taps at the same moment give one winner
create or replace function public.partner_claim(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); l public.leads; s public.app_settings; d jsonb; v_name text;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into s from public.app_settings where id = 1;
  d := public.app_partner_dues(me);
  if (d->>'blocked')::boolean then
    raise exception 'Please pay your due of ₹% to get new trips.', d->>'due';
  end if;
  if (select count(*) from public.leads where assigned_partner = me and called_at is null
        and status in ('assigned','contacted') and claimed_via = 'board') >= s.max_uncalled_claims then
    raise exception 'Call the customers of your claimed trips first (limit %).', s.max_uncalled_claims;
  end if;
  select * into l from public.leads where id = p_lead for update;
  if l.id is null then raise exception 'Trip not found'; end if;
  if l.assigned_partner is not null or not l.on_board or l.status not in ('new','unassigned','offered')
     or (l.on_board_until is not null and l.on_board_until <= now()) then
    raise exception 'Sorry, this trip has already been taken.';
  end if;
  if not public.app_board_match(me, l.id) then raise exception 'This trip is not open to you.'; end if;
  update public.lead_offers set status = 'withdrawn' where lead_id = l.id and status = 'offered';
  update public.leads set assigned_partner = me, assigned_at = now(), status = 'assigned', claimed_via = 'board',
         partner_response = 'accepted', partner_responded_at = now() where id = l.id;
  update public.followups set done_at = now(), outcome = 'claimed' where lead_id = l.id and kind in ('new_lead','unassigned_lead') and done_at is null;
  select coalesce(nullif(business_name, ''), owner_name) into v_name from public.partners where id = me;
  perform public.log_event(l.id, me, 'partner', 'claimed', format('Claimed from the board by %s', v_name));
  perform public.app_notify(public.app_lead_customer_user(l.id), 'customer', 'Travel partner assigned: ' || l.code,
    v_name || ' will call you shortly to agree the price.', l.code, 'success');
  return jsonb_build_object('ok', true, 'code', l.code, 'customer_name', l.name, 'customer_phone', l.phone,
                            'call_by', now() + make_interval(mins => s.call_deadline_minutes));
end $$;

create or replace function public.partner_mark_called(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id();
begin
  update public.leads set called_at = coalesce(called_at, now()),
         status = case when status = 'assigned' then 'contacted' else status end
   where id = p_lead and assigned_partner = me and status in ('assigned','contacted')
     and coalesce(partner_response, 'accepted') = 'accepted';
  if not found then raise exception 'Trip not found'; end if;
  perform public.log_event(p_lead, me, 'partner', 'called', 'Partner called the customer');
  return jsonb_build_object('ok', true);
end $$;

------------------------------------------------------------------------------------------------
-- 7. Trip meter
------------------------------------------------------------------------------------------------
-- the one place a trip is closed and charged
create or replace function public.app_finalize_trip(p_lead uuid, p_km int, p_how text, p_note text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare l public.leads; pr public.partners; s public.app_settings; v_rate numeric; v_amount numeric;
begin
  select * into l from public.leads where id = p_lead for update;
  if l.id is null or l.assigned_partner is null then raise exception 'Trip not found'; end if;
  if l.status = 'completed' then return jsonb_build_object('ok', true, 'already', true); end if;
  if p_km is null or p_km < 1 or p_km > 5000 then raise exception 'The km must be between 1 and 5000.'; end if;
  select * into pr from public.partners where id = l.assigned_partner;
  select * into s from public.app_settings where id = 1;
  update public.trips set status = 'completed', actual_km = p_km, km_status = p_how,
         km_note = left(coalesce(p_note, ''), 300), completed_at = now(), updated_at = now()
   where lead_id = l.id;
  if pr.billing_mode = 'wallet' then
    perform public.partner_update_trip(l.id, 'completed', p_km, coalesce(p_note, ''));   -- legacy prepaid path, unchanged
  else
    update public.leads set status = 'completed', final_km = p_km where id = l.id;
    update public.partners set trips_completed = trips_completed + 1 where id = pr.id;
    update public.followups set done_at = now(), outcome = 'completed'
     where lead_id = l.id and kind in ('partner_contact','partner_report','km_check') and done_at is null;
    v_rate := coalesce(l.platform_rate, public.app_rate(pr.id));
    v_amount := round(p_km * v_rate, 2);
    insert into public.partner_charges(partner_id, lead_id, km, rate, amount, due_at)
    values (pr.id, l.id, p_km, v_rate, v_amount, now() + make_interval(days => s.charge_due_days));
    perform public.app_allocate_payments(pr.id);   -- money already received pays it straight away
    perform public.log_event(l.id, pr.id, 'system', 'completed',
      format('Trip closed (%s) · %s km · platform charge ₹%s (%s km × ₹%s)', p_how, p_km, v_amount, p_km, v_rate));
    perform public.app_notify(pr.user_id, 'partner', 'Platform charge ₹' || v_amount || ': ' || l.code,
      format('%s km × ₹%s/km. Due in %s days. Pay from Statement.', p_km, v_rate, s.charge_due_days), l.code, 'info');
  end if;
  perform public.app_notify(public.app_lead_customer_user(l.id), 'customer', 'Trip completed: ' || l.code,
    'Thank you for travelling with baste travels. Please rate your trip.', l.code, 'success');
  return jsonb_build_object('ok', true, 'km', p_km, 'charge', v_amount);
end $$;

-- compares the partner's and the customer's readings; closes the trip when they agree
create or replace function public.app_try_verify(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t public.trips; s public.app_settings; l public.leads; v_code text;
begin
  select * into t from public.trips where lead_id = p_lead for update;
  if t.lead_id is null or t.status <> 'ended' or t.odo_start is null or t.odo_end is null then
    return jsonb_build_object('ok', true, 'state', 'waiting_partner');
  end if;
  select * into s from public.app_settings where id = 1;
  select * into l from public.leads where id = p_lead;
  if t.cust_odo_start is null or t.cust_odo_end is null then
    update public.trips set km_status = 'waiting_customer' where lead_id = p_lead and km_status = 'pending';
    return jsonb_build_object('ok', true, 'state', 'waiting_customer');
  end if;
  if abs(t.cust_odo_start - t.odo_start) <= s.odo_tolerance_km and abs(t.cust_odo_end - t.odo_end) <= s.odo_tolerance_km
     and t.cust_odo_end > t.cust_odo_start then
    return public.app_finalize_trip(p_lead, t.cust_odo_end - t.cust_odo_start, 'matched', 'Customer and partner readings match');
  end if;
  update public.trips set km_status = 'flagged',
         km_note = format('Readings differ: partner %s→%s, customer %s→%s', t.odo_start, t.odo_end, t.cust_odo_start, t.cust_odo_end)
   where lead_id = p_lead;
  insert into public.followups(lead_id, audience, kind, note)
  values (p_lead, 'admin', 'km_check', format('Odometer readings differ for %s. Check both photos and decide the km.', l.code))
  on conflict do nothing;
  perform public.log_event(p_lead, t.partner_id, 'system', 'km_flagged', 'Partner and customer odometer readings differ');
  return jsonb_build_object('ok', true, 'state', 'flagged');
end $$;

-- trip details + the agreed fare (replaces the Phase 2 version; the old keys still work)
create or replace function public.partner_set_fare(p_lead uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); t public.trips; v_code text;
  v_rate numeric := nullif(p->>'fare_rate', '')::numeric;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into t from public.trips where lead_id = p_lead and partner_id = me for update;
  if t.lead_id is null then raise exception 'Add the trip details first.'; end if;
  if t.status not in ('awaiting_confirmation','confirmed') then raise exception 'The fare can no longer be changed.'; end if;
  if v_rate is null or v_rate <= 0 or v_rate > 500 then raise exception 'Enter the agreed rate per km.'; end if;
  update public.trips set fare_rate = round(v_rate, 2),
         fare_min_km_per_day = nullif(p->>'fare_min_km_per_day', '')::int,
         fare_driver_allowance = nullif(p->>'fare_driver_allowance', '')::numeric,
         fare_extras = left(coalesce(p->>'fare_extras', ''), 300),
         fare_confirmed_at = null, fare_disputed_at = null, fare_dispute_note = '',
         status = 'awaiting_confirmation', customer_ack_at = null, updated_at = now()
   where lead_id = p_lead;
  select code into v_code from public.leads where id = p_lead;
  perform public.log_event(p_lead, me, 'partner', 'fare', format('Agreed fare entered: ₹%s/km', round(v_rate, 2)));
  perform public.app_notify(public.app_lead_customer_user(p_lead), 'customer', 'Please confirm your fare: ' || v_code,
    format('₹%s per km as agreed with your partner. Open the trip to confirm.', round(v_rate, 2)), v_code, 'info');
  return jsonb_build_object('ok', true);
end $$;

-- customer confirms the trip details AND the fare (replaces customer_ack_trip's body; same name and arguments)
create or replace function public.customer_ack_trip(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t public.trips; v_code text;
begin
  if not public.app_customer_owns(p_lead) then raise exception 'Trip not found'; end if;
  select * into t from public.trips where lead_id = p_lead for update;
  if t.lead_id is null or t.status <> 'awaiting_confirmation' then raise exception 'There are no new trip details to confirm.'; end if;
  update public.trips set status = 'confirmed', customer_ack_at = now(),
         fare_confirmed_at = case when fare_rate is not null then now() end, fare_disputed_at = null, updated_at = now()
   where lead_id = p_lead;
  select code into v_code from public.leads where id = p_lead;
  perform public.log_event(p_lead, t.partner_id, 'customer', 'trip_acknowledged',
    case when t.fare_rate is not null then format('Customer confirmed the trip details and the fare (₹%s/km)', t.fare_rate)
         else 'Customer confirmed the trip details' end);
  perform public.app_notify((select user_id from public.partners where id = t.partner_id), 'partner',
    'Customer confirmed ' || v_code, 'The customer accepted the trip details and fare.', v_code, 'success');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.customer_dispute_fare(p_lead uuid, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t public.trips; v_code text;
begin
  if not public.app_customer_owns(p_lead) then raise exception 'Trip not found'; end if;
  select * into t from public.trips where lead_id = p_lead for update;
  if t.lead_id is null or t.status not in ('awaiting_confirmation','confirmed') then raise exception 'This trip can no longer be changed here.'; end if;
  update public.trips set fare_disputed_at = now(), fare_dispute_note = left(coalesce(p_note, ''), 300),
         fare_confirmed_at = null, status = 'awaiting_confirmation', customer_ack_at = null, updated_at = now()
   where lead_id = p_lead;
  select code into v_code from public.leads where id = p_lead;
  insert into public.followups(lead_id, audience, kind, note)
  values (p_lead, 'admin', 'fare_dispute', 'Customer says the fare or trip details are wrong: ' || coalesce(nullif(p_note, ''), '-'))
  on conflict do nothing;
  perform public.log_event(p_lead, t.partner_id, 'customer', 'fare_disputed', 'Customer disputed the fare: ' || coalesce(nullif(p_note, ''), '-'));
  perform public.app_notify((select user_id from public.partners where id = t.partner_id), 'partner',
    'Customer queried the fare: ' || v_code, coalesce(nullif(p_note, ''), 'Please call the customer and update the trip.'), v_code, 'warning');
  return jsonb_build_object('ok', true);
end $$;

-- start: partner's reading + photo (required)
create or replace function public.partner_start_trip(p_lead uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); v_odo int := nullif(p->>'odo_start', '')::int; v_photo text := coalesce(p->>'odo_photo', ''); v_code text;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  if v_odo is null or v_odo < 0 or v_odo > 9999999 then raise exception 'Enter the starting odometer reading.'; end if;
  if v_photo = '' or v_photo not like 'p/' || me::text || '/%' then raise exception 'Take a photo of the odometer.'; end if;
  update public.trips set status = 'in_progress', odo_start = v_odo, odo_start_photo = v_photo, started_at = now(), updated_at = now()
   where lead_id = p_lead and partner_id = me and status in ('awaiting_confirmation','confirmed')
     and exists (select 1 from public.leads l where l.id = p_lead and l.assigned_partner = me and l.status = 'contacted');
  if not found then raise exception 'This trip cannot be started.'; end if;
  select code into v_code from public.leads where id = p_lead;
  perform public.log_event(p_lead, me, 'partner', 'trip_started', format('Trip started · odometer %s', v_odo));
  perform public.app_notify(public.app_lead_customer_user(p_lead), 'customer', 'Trip started: ' || v_code,
    'Please enter the odometer reading the driver shows you.', v_code, 'info');
  return jsonb_build_object('ok', true);
end $$;

-- end: partner's reading + photo (required); closes the trip when the customer's readings agree
create or replace function public.partner_end_trip(p_lead uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); t public.trips; v_odo int := nullif(p->>'odo_end', '')::int;
  v_photo text := coalesce(p->>'odo_photo', ''); v_code text; r jsonb;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into t from public.trips where lead_id = p_lead and partner_id = me for update;
  if t.lead_id is null or t.status <> 'in_progress' then raise exception 'Start the trip first.'; end if;
  if v_odo is null or v_odo <= t.odo_start then raise exception 'The final reading must be higher than the starting reading (%).', t.odo_start; end if;
  if v_odo - t.odo_start > 5000 then raise exception 'That is more than 5000 km. Check the reading.'; end if;
  if v_photo = '' or v_photo not like 'p/' || me::text || '/%' then raise exception 'Take a photo of the odometer.'; end if;
  update public.trips set status = 'ended', odo_end = v_odo, odo_photo = v_photo, ended_at = now(),
         completion_notes = left(coalesce(p->>'notes', ''), 1000), updated_at = now()
   where lead_id = p_lead;
  select code into v_code from public.leads where id = p_lead;
  perform public.log_event(p_lead, me, 'partner', 'trip_ended', format('Trip ended · odometer %s (%s km)', v_odo, v_odo - t.odo_start));
  r := public.app_try_verify(p_lead);
  if r->>'state' = 'waiting_customer' then
    perform public.app_notify(public.app_lead_customer_user(p_lead), 'customer', 'Trip ended: ' || v_code,
      'Please enter the final odometer reading the driver shows you.', v_code, 'info');
  end if;
  return r;
end $$;

-- the customer's own odometer readings
create or replace function public.customer_submit_reading(p_lead uuid, p_kind text, p_value int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t public.trips;
begin
  if not public.app_customer_owns(p_lead) then raise exception 'Trip not found'; end if;
  if p_value is null or p_value < 0 or p_value > 9999999 then raise exception 'Enter the reading shown on the odometer.'; end if;
  select * into t from public.trips where lead_id = p_lead for update;
  if t.lead_id is null or t.status not in ('in_progress','ended') then raise exception 'You can enter readings once the trip has started.'; end if;
  if t.km_status in ('matched','auto','resolved','flagged') then raise exception 'The readings for this trip are already settled.'; end if;
  if p_kind = 'start' then
    update public.trips set cust_odo_start = p_value, cust_odo_start_at = now() where lead_id = p_lead;
  elsif p_kind = 'end' then
    if t.cust_odo_start is null then raise exception 'Enter the starting reading first.'; end if;
    if p_value <= t.cust_odo_start then raise exception 'The final reading must be higher than the starting reading (%).', t.cust_odo_start; end if;
    update public.trips set cust_odo_end = p_value, cust_odo_end_at = now() where lead_id = p_lead;
  else
    raise exception 'Unknown reading';
  end if;
  perform public.log_event(p_lead, t.partner_id, 'customer', 'reading', format('Customer entered the %s reading: %s', p_kind, p_value));
  return public.app_try_verify(p_lead);
end $$;

-- the old start without a reading is replaced by partner_start_trip(uuid, jsonb)
create or replace function public.partner_start_trip(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  raise exception 'Please update the baste travels app: trips now start with the odometer photo.';
end $$;

-- the old one-step completion is replaced by start + end readings
create or replace function public.partner_complete_trip(p_lead uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  raise exception 'Please update the baste travels app: trips are now ended with the odometer photo.';
end $$;

-- a started trip is ended with the reading (charged on the km run), not cancelled
create or replace function public.partner_cancel_trip(p_lead uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); r jsonb;
begin
  if exists (select 1 from public.trips where lead_id = p_lead and partner_id = me and status in ('in_progress','ended','completed')) then
    raise exception 'This trip has started. End it with the odometer reading instead; the km run so far are charged.';
  end if;
  r := public.partner_update_trip(p_lead, 'cancel', null, p_reason);  -- existing path: admin reviews every cancellation
  update public.trips set status = 'cancelled', updated_at = now() where lead_id = p_lead and partner_id = me and status <> 'completed';
  perform public.app_notify(public.app_lead_customer_user(p_lead), 'customer', 'Trip cancelled by the partner',
    'baste travels will contact you to help.', (select code from public.leads where id = p_lead), 'warning');
  return r;
end $$;

------------------------------------------------------------------------------------------------
-- 8. Admin
------------------------------------------------------------------------------------------------
create or replace function public.admin_resolve_km(p_lead uuid, p_km int, p_note text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  if not exists (select 1 from public.trips where lead_id = p_lead and status in ('in_progress','ended')) then
    raise exception 'Only a started or ended trip can be closed here.';
  end if;
  perform public.log_event(p_lead, null, 'admin', 'km_resolved', format('Admin set the km to %s: %s', p_km, coalesce(nullif(p_note, ''), '-')));
  return public.app_finalize_trip(p_lead, p_km, 'resolved', coalesce(p_note, ''));
end $$;

create or replace function public.admin_board(p_lead uuid, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare s public.app_settings;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  select * into s from public.app_settings where id = 1;
  update public.leads set on_board = p_on,
         on_board_until = case when p_on and s.lead_distribution = 'board_then_admin' then now() + make_interval(mins => s.board_minutes) end
   where id = p_lead and assigned_partner is null and status in ('new','unassigned','offered');
  if not found then raise exception 'Only an enquiry without a partner can go on the board.'; end if;
  perform public.log_event(p_lead, null, 'admin', case when p_on then 'board_on' else 'board_off' end,
    case when p_on then 'Admin put the enquiry on the partner board' else 'Admin took the enquiry off the board' end);
end $$;

create or replace function public.admin_unassign(p_lead uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
declare l public.leads;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  select * into l from public.leads where id = p_lead for update;
  if l.assigned_partner is null or l.status not in ('assigned','contacted') then raise exception 'This enquiry has no active partner.'; end if;
  if exists (select 1 from public.trips where lead_id = p_lead and status in ('in_progress','ended','completed')) then
    raise exception 'The trip has started; close it with the km instead.';
  end if;
  delete from public.trips where lead_id = p_lead and status in ('awaiting_confirmation','confirmed');
  update public.leads set assigned_partner = null, assigned_at = null, status = 'unassigned', partner_response = null,
         fee_km = null, fee_amount = null where id = p_lead;
  perform public.log_event(p_lead, l.assigned_partner, 'admin', 'unassigned', 'Admin took the trip back: ' || coalesce(nullif(p_reason, ''), '-'));
  perform public.app_notify((select user_id from public.partners where id = l.assigned_partner), 'partner',
    'Trip taken back: ' || l.code, coalesce(nullif(p_reason, ''), 'baste travels reassigned this trip.'), l.code, 'warning');
end $$;

create or replace function public.admin_set_partner_limits(p_partner uuid, p_rate numeric, p_due_limit numeric) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  if p_rate is not null and (p_rate <= 0 or p_rate > 50) then raise exception 'Rate must be between ₹0.01 and ₹50 per km'; end if;
  if p_due_limit is not null and p_due_limit < 0 then raise exception 'The due limit cannot be negative'; end if;
  update public.partners set billing_mode = 'postpaid', rate_per_km = p_rate, due_limit = p_due_limit where id = p_partner;
  if not found then raise exception 'Partner not found'; end if;
  perform public.log_event(null, p_partner, 'admin', 'billing', format('Pay after trip · rate %s · due limit %s',
    coalesce('₹' || p_rate::text || '/km', 'default'), coalesce('₹' || p_due_limit::text, 'default')));
end $$;

create or replace function public.admin_update_settings(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  update public.app_settings set
    lead_distribution = coalesce(p->>'lead_distribution', lead_distribution),
    board_minutes = coalesce(nullif(p->>'board_minutes', '')::int, board_minutes),
    call_deadline_minutes = coalesce(nullif(p->>'call_deadline_minutes', '')::int, call_deadline_minutes),
    max_uncalled_claims = coalesce(nullif(p->>'max_uncalled_claims', '')::int, max_uncalled_claims),
    odo_tolerance_km = coalesce(nullif(p->>'odo_tolerance_km', '')::int, odo_tolerance_km),
    low_km_ratio = coalesce(nullif(p->>'low_km_ratio', '')::numeric, low_km_ratio),
    customer_reading_hours = coalesce(nullif(p->>'customer_reading_hours', '')::int, customer_reading_hours),
    charge_due_days = coalesce(nullif(p->>'charge_due_days', '')::int, charge_due_days),
    due_limit = coalesce(nullif(p->>'due_limit', '')::numeric, due_limit),
    partner_fee_per_km = coalesce(nullif(p->>'default_rate', '')::numeric, partner_fee_per_km)
  where id = 1;
  perform public.log_event(null, null, 'admin', 'settings', 'Settings changed: ' || left(p::text, 400));
end $$;

-- recording a payment also settles charges (wraps the Phase 2 function)
create or replace function public.admin_record_payment(p_partner uuid, p_amount numeric, p_method text, p_reference text, p_note text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 1000000 then raise exception 'Enter the amount received'; end if;
  insert into public.partner_payments(partner_id, amount, method, reference, note, recorded_by)
  values (p_partner, round(p_amount, 2), p_method, left(trim(coalesce(p_reference, '')), 80), left(coalesce(p_note, ''), 300), auth.uid())
  returning id into v_id;
  perform public.app_allocate_payments(p_partner);
  perform public.log_event(null, p_partner, 'admin', 'payment', format('Payment received ₹%s (%s %s)', round(p_amount, 2), p_method, coalesce(p_reference, '')));
  perform public.app_notify((select user_id from public.partners where id = p_partner), 'partner', 'Payment recorded',
    format('₹%s received. Thank you.', round(p_amount, 2)), '', 'success');
  return jsonb_build_object('ok', true, 'id', v_id);
exception when unique_violation then
  raise exception 'This payment reference is already recorded for this partner.';
end $$;

------------------------------------------------------------------------------------------------
-- 9. Razorpay (service role only: called by the charge-pay and razorpay-webhook edge functions)
------------------------------------------------------------------------------------------------
-- what a partner can pay now: the chosen due charges, or all due charges
create or replace function public.app_pay_quote(p_user uuid, p_charge_ids uuid[]) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('partner_id', p.id, 'partner_code', p.code,
    'charge_ids', coalesce((select array_agg(c.id order by c.created_at) from public.partner_charges c
                            where c.partner_id = p.id and c.status = 'due'
                              and (cardinality(coalesce(p_charge_ids, '{}')) = 0 or c.id = any(p_charge_ids))), '{}'),
    'amount', (select coalesce(sum(c.amount), 0) from public.partner_charges c
               where c.partner_id = p.id and c.status = 'due'
                 and (cardinality(coalesce(p_charge_ids, '{}')) = 0 or c.id = any(p_charge_ids))),
    'codes', (select coalesce(string_agg(l.code, ',' order by c.created_at), '') from public.partner_charges c join public.leads l on l.id = c.lead_id
              where c.partner_id = p.id and c.status = 'due'
                and (cardinality(coalesce(p_charge_ids, '{}')) = 0 or c.id = any(p_charge_ids))))
  from public.partners p where p.user_id = p_user and p.status in ('approved','suspended')
$$;

-- Razorpay confirmed the money: record it once and settle the charges
create or replace function public.app_pay_order_paid(p_order text, p_payment text, p_amount_paise bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare o public.partner_pay_orders; v_code text;
begin
  select * into o from public.partner_pay_orders where razorpay_order_id = p_order for update;
  if o.id is null then return jsonb_build_object('ok', false, 'reason', 'unknown_order'); end if;
  if o.status = 'paid' then return jsonb_build_object('ok', true, 'already', true); end if;
  if p_amount_paise <> round(o.amount * 100) then
    update public.partner_pay_orders set status = 'failed' where id = o.id;
    return jsonb_build_object('ok', false, 'reason', 'amount_mismatch');
  end if;
  insert into public.partner_payments(partner_id, amount, method, reference, note)
  values (o.partner_id, o.amount, 'razorpay', p_payment, 'Swipe to pay ' || p_order)
  on conflict do nothing;
  update public.partner_pay_orders set status = 'paid', razorpay_payment_id = p_payment, paid_at = now() where id = o.id;
  perform public.app_allocate_payments(o.partner_id, o.charge_ids);
  perform public.log_event(null, o.partner_id, 'system', 'payment', format('Razorpay payment ₹%s (%s)', o.amount, p_payment));
  perform public.app_notify((select user_id from public.partners where id = o.partner_id), 'partner', 'Payment received',
    format('₹%s paid. Thank you.', o.amount), '', 'success');
  return jsonb_build_object('ok', true);
end $$;

------------------------------------------------------------------------------------------------
-- 10. Timers (every 5 minutes)
------------------------------------------------------------------------------------------------
create or replace function public.app_run_meter_timers() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.app_settings; r record; n_board int := 0; n_call int := 0; n_auto int := 0; n_due int := 0; v_km int;
begin
  select * into s from public.app_settings where id = 1;

  -- board time over: the admin takes it
  for r in select id, code from public.leads
            where on_board and on_board_until is not null and on_board_until <= now() and assigned_partner is null for update skip locked loop
    update public.leads set on_board = false, on_board_until = null, status = case when status = 'new' then 'unassigned' else status end where id = r.id;
    insert into public.followups(lead_id, audience, kind, note)
    values (r.id, 'admin', 'unassigned_lead', 'Nobody claimed this enquiry on the board. Assign a partner.') on conflict do nothing;
    perform public.log_event(r.id, null, 'system', 'board_expired', 'No partner claimed it in time; moved to the admin');
    n_board := n_board + 1;
  end loop;

  -- claimed from the board but the customer was not called in time: back to the board
  for r in select l.id, l.code, l.assigned_partner from public.leads l
            where l.claimed_via = 'board' and l.called_at is null and l.status in ('assigned','contacted')
              and l.assigned_at + make_interval(mins => s.call_deadline_minutes) <= now()
              and not exists (select 1 from public.trips t where t.lead_id = l.id)
            for update skip locked loop
    update public.leads set assigned_partner = null, assigned_at = null, status = 'unassigned', partner_response = null,
           on_board = true,
           on_board_until = case when s.lead_distribution = 'board_then_admin' then now() + make_interval(mins => s.board_minutes) end
     where id = r.id;
    update public.partners set missed_calls = missed_calls + 1 where id = r.assigned_partner;
    perform public.log_event(r.id, r.assigned_partner, 'system', 'call_missed', 'Customer not called in time; trip returned to the board');
    perform public.app_notify((select user_id from public.partners where id = r.assigned_partner), 'partner',
      'Trip returned: ' || r.code, 'You did not call the customer in time, so the trip went back to the board.', r.code, 'warning');
    n_call := n_call + 1;
  end loop;

  -- ended trips where the customer never entered the readings: use the partner's photo reading, unless it is too low
  for r in select t.lead_id, t.odo_start, t.odo_end, l.distance_km, l.code from public.trips t join public.leads l on l.id = t.lead_id
            where t.status = 'ended' and t.km_status in ('pending','waiting_customer')
              and t.ended_at + make_interval(hours => s.customer_reading_hours) <= now() loop
    v_km := r.odo_end - r.odo_start;
    if r.distance_km is not null and v_km < r.distance_km * s.low_km_ratio then
      update public.trips set km_status = 'flagged', km_note = format('Partner km %s is below %s%% of the Google estimate %s km; customer gave no reading',
             v_km, round(s.low_km_ratio * 100), r.distance_km) where lead_id = r.lead_id;
      insert into public.followups(lead_id, audience, kind, note)
      values (r.lead_id, 'admin', 'km_check', format('%s: partner km %s is low against the estimate %s km. Check the photos.', r.code, v_km, r.distance_km))
      on conflict do nothing;
    else
      perform public.app_finalize_trip(r.lead_id, v_km, 'auto', 'Customer gave no reading; partner photo reading used');
    end if;
    n_auto := n_auto + 1;
  end loop;

  -- overdue charges: one follow-up per partner for the admin
  for r in select distinct c.partner_id from public.partner_charges c
            where c.status = 'due' and c.due_at < now()
              and not exists (select 1 from public.followups f join public.leads l on l.id = f.lead_id
                              where f.kind = 'overdue_charge' and f.done_at is null and l.assigned_partner = c.partner_id) loop
    insert into public.followups(lead_id, audience, kind, note)
    select c.lead_id, 'admin', 'overdue_charge', format('Platform charge overdue: ₹%s due from this partner.', (public.app_partner_dues(r.partner_id)->>'due'))
    from public.partner_charges c where c.partner_id = r.partner_id and c.status = 'due' and c.due_at < now()
    order by c.due_at limit 1 on conflict do nothing;
    perform public.app_notify((select user_id from public.partners where id = r.partner_id), 'partner', 'Payment overdue',
      format('Pay ₹%s from Statement to keep getting new trips.', public.app_partner_dues(r.partner_id)->>'due'), '', 'warning');
    n_due := n_due + 1;
  end loop;

  return jsonb_build_object('board_expired', n_board, 'calls_missed', n_call, 'auto_closed', n_auto, 'overdue', n_due);
end $$;

------------------------------------------------------------------------------------------------
-- 11. What the apps read (replaces the Phase 2 versions: partner and driver numbers are never sent to
--     customers; fare, readings, call deadline and dues are added)
------------------------------------------------------------------------------------------------
create or replace function public.app_customer_trips() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(x.j order by x.created_at desc), '[]') from (
    select l.created_at, jsonb_build_object(
      'lead_id', l.id, 'code', l.code, 'created_at', l.created_at, 'status', l.status, 'stage', public.app_stage(l.id),
      'name', l.name, 'pickup', l.pickup, 'dropoff', l.dropoff, 'extra_stops', l.extra_stops,
      'distance_km', l.distance_km, 'vehicle', l.vehicle, 'trip_type', l.trip_type, 'travel_type', l.travel_type,
      'travel_date', l.travel_date, 'travel_time', l.travel_time, 'return_date', l.return_date, 'passengers', l.passengers,
      'luggage', l.luggage, 'message', l.message, 'special_requests', l.special_requests,
      'assigned_at', case when l.assigned_partner is not null then l.assigned_at end,
      'final_km', l.final_km,
      'partner', case when p.id is not null and l.status in ('assigned','contacted','completed','cancel_requested') then jsonb_build_object(
          'code', p.code, 'business_name', coalesce(nullif(p.business_name, ''), p.owner_name), 'owner_name', p.owner_name,
          'city', p.city, 'service_areas', p.service_areas, 'vehicle_types', p.vehicle_types, 'description', p.description,
          'logo_url', p.logo_url, 'verified', p.status = 'approved', 'trips_completed', p.trips_completed,
          'rating', case when p.rating_count > 0 then round(p.rating_sum::numeric / p.rating_count, 1) end,
          'rating_count', p.rating_count,
          'accepted', coalesce(l.partner_response, 'accepted') = 'accepted',
          'phone', null) end,
      'trip', case when t.lead_id is not null then jsonb_build_object(
          'status', t.status, 'travel_date', t.travel_date, 'pickup_time', t.pickup_time, 'pickup_address', t.pickup_address,
          'pickup_lat', t.pickup_lat, 'pickup_lng', t.pickup_lng, 'days', t.days, 'passengers', t.passengers,
          'pickup_schedule', t.pickup_schedule, 'return_schedule', t.return_schedule, 'extra_stops', t.extra_stops,
          'instructions', t.instructions, 'parking_toll', t.parking_toll, 'agreed_amount', t.agreed_amount, 'terms', t.terms,
          'customer_ack_at', t.customer_ack_at, 'actual_km', t.actual_km, 'completed_at', t.completed_at,
          'completion_notes', t.completion_notes,
          'fare_rate', t.fare_rate, 'fare_min_km_per_day', t.fare_min_km_per_day, 'fare_driver_allowance', t.fare_driver_allowance,
          'fare_extras', t.fare_extras, 'fare_confirmed_at', t.fare_confirmed_at, 'fare_disputed_at', t.fare_disputed_at,
          'started_at', t.started_at, 'ended_at', t.ended_at, 'partner_odo_start', t.odo_start, 'partner_odo_end', t.odo_end,
          'odo_start', t.cust_odo_start, 'odo_end', t.cust_odo_end, 'km_status', t.km_status,
          'driver', (select jsonb_build_object('name', d.name, 'phone', null) from public.partner_drivers d where d.id = t.driver_id),
          'vehicle', (select jsonb_build_object('category', v.category, 'model', v.model, 'reg_no', v.reg_no)
                      from public.partner_vehicles v where v.id = t.vehicle_id),
          'passenger_list', (select coalesce(jsonb_agg(jsonb_build_object('name', tp.full_name, 'phone', tp.phone, 'kind', tp.kind) order by tp.position), '[]')
                             from public.trip_passengers tp where tp.lead_id = t.lead_id)) end,
      'review', (select jsonb_build_object('overall', r.overall, 'service', r.service, 'driver', r.driver, 'cleanliness', r.cleanliness,
                        'punctuality', r.punctuality, 'comment', r.comment, 'at', r.created_at)
                 from public.trip_reviews r where r.lead_id = l.id)
    ) j
    from public.leads l
    left join public.partners p on p.id = l.assigned_partner
    left join public.trips t on t.lead_id = l.id
    where l.status <> 'spam'
      and (l.customer_id = public.my_customer_id()
           or l.phone = (select c.phone from public.customers c where c.user_id = auth.uid()))
    order by l.created_at desc limit 100) x
$$;

create or replace function public.partner_leads() returns jsonb
language sql stable security definer set search_path = '' as $$
  with me as (select public.my_partner_id() id), s as (select call_deadline_minutes m from public.app_settings where id = 1)
  select jsonb_build_object(
    'assigned', (select coalesce(jsonb_agg(x.j order by x.at desc), '[]') from (
      select coalesce(l.assigned_at, l.created_at) at, jsonb_build_object(
        'lead_id', l.id, 'code', l.code, 'status', l.status, 'stage', public.app_stage(l.id),
        'response', coalesce(l.partner_response, 'accepted'), 'assigned_at', l.assigned_at, 'created_at', l.created_at,
        'claimed_via', l.claimed_via, 'called_at', l.called_at,
        'call_by', case when l.called_at is null and l.claimed_via = 'board' then l.assigned_at + make_interval(mins => (select m from s)) end,
        'platform_rate', l.platform_rate,
        'customer_name', l.name,
        'customer_phone', case when coalesce(l.partner_response, 'accepted') = 'accepted' and l.status in ('assigned','contacted') then l.phone end,
        'pickup', l.pickup, 'dropoff', l.dropoff, 'extra_stops', l.extra_stops, 'distance_km', l.distance_km, 'vehicle', l.vehicle,
        'trip_type', l.trip_type, 'travel_type', l.travel_type, 'travel_date', l.travel_date, 'travel_time', l.travel_time,
        'return_date', l.return_date, 'passengers', l.passengers, 'luggage', l.luggage, 'message', l.message,
        'special_requests', l.special_requests, 'final_km', l.final_km, 'fee_amount', l.fee_amount,
        'trip', (select to_jsonb(t) - 'partner_id' || jsonb_build_object(
                   'passenger_list', (select coalesce(jsonb_agg(jsonb_build_object('name', tp.full_name, 'phone', tp.phone, 'kind', tp.kind) order by tp.position), '[]')
                                      from public.trip_passengers tp where tp.lead_id = t.lead_id))
                 from public.trips t where t.lead_id = l.id),
        'charge', (select jsonb_build_object('id', c.id, 'km', c.km, 'rate', c.rate, 'amount', c.amount, 'status', c.status, 'due_at', c.due_at, 'paid_at', c.paid_at)
                   from public.partner_charges c where c.lead_id = l.id),
        'review', (select jsonb_build_object('overall', r.overall, 'comment', r.comment) from public.trip_reviews r where r.lead_id = l.id)
      ) j
      from public.leads l where l.assigned_partner = (select id from me) and (select id from me) is not null
      order by coalesce(l.assigned_at, l.created_at) desc limit 200) x),
    'declined', (select coalesce(jsonb_agg(jsonb_build_object('lead_id', l.id, 'code', l.code, 'pickup', l.pickup, 'dropoff', l.dropoff,
                        'travel_date', l.travel_date, 'distance_km', l.distance_km, 'vehicle', l.vehicle, 'declined_at', e.created_at)
                        order by e.created_at desc), '[]')
                 from public.lead_events e join public.leads l on l.id = e.lead_id
                 where e.partner_id = (select id from me) and e.kind = 'declined' and (select id from me) is not null))
$$;

create or replace function public.partner_statement() returns jsonb
language sql stable security definer set search_path = '' as $$
  with me as (select public.my_partner_id() id),
  c as (select * from public.partner_charges where partner_id = (select id from me)),
  pay as (select * from public.partner_payments where partner_id = (select id from me))
  select jsonb_build_object(
    'billing_mode', (select billing_mode from public.partners where id = (select id from me)),
    'rate_per_km', public.app_rate((select id from me)),
    'completed_km', (select coalesce(sum(km), 0) from c where status in ('due','paid')),
    'charges_total', (select coalesce(sum(amount), 0) from c where status in ('due','paid')),
    'paid_total', (select coalesce(sum(amount), 0) from pay),
    'outstanding', (select coalesce(sum(amount), 0) from c where status = 'due'),
    'credit', greatest((select coalesce(sum(amount), 0) from pay) - (select coalesce(sum(amount), 0) from c where status = 'paid'), 0),
    'dues', public.app_partner_dues((select id from me)),
    'charges', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'code', l.code, 'customer', split_part(l.name, ' ', 1),
                       'km', c.km, 'rate', c.rate, 'amount', c.amount, 'status', c.status, 'at', c.created_at,
                       'due_at', c.due_at, 'paid_at', c.paid_at) order by c.created_at desc), '[]')
                from c join public.leads l on l.id = c.lead_id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'amount', amount, 'method', method, 'reference', reference,
                        'at', created_at) order by created_at desc), '[]') from pay))
  where (select id from me) is not null
$$;

-- the stage a customer sees: adds "ended / km check"
create or replace function public.app_stage(p_lead uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when l.status in ('cancelled','lost','cancel_requested','spam') or t.status = 'cancelled' then 'Cancelled'
    when l.status = 'completed' and exists (select 1 from public.trip_reviews r where r.lead_id = l.id) then 'Trip Completed'
    when l.status = 'completed' then 'Feedback Pending'
    when t.status = 'ended' then 'Trip Ended'
    when t.status = 'in_progress' then 'Trip In Progress'
    when t.status = 'confirmed' then 'Travel Confirmed'
    when t.status = 'awaiting_confirmation' then 'Trip Details Submitted'
    when l.status = 'contacted' then 'Negotiation in Progress'
    when l.status = 'assigned' and l.partner_response = 'pending' then 'Partner Assigned'
    when l.status = 'assigned' then 'Partner Contacted'
    when l.status in ('offered','unassigned') then 'Under Review'
    else 'Inquiry Received' end
  from public.leads l left join public.trips t on t.lead_id = l.id
  where l.id = p_lead
$$;

------------------------------------------------------------------------------------------------
-- 12. Who may call what
------------------------------------------------------------------------------------------------
revoke execute on function
  public.app_lead_distribute(), public.app_lead_freeze_rate(), public.app_partner_dues(uuid),
  public.app_allocate_payments(uuid, uuid[]), public.app_board_match(uuid, uuid), public.app_finalize_trip(uuid, int, text, text),
  public.app_try_verify(uuid), public.app_run_meter_timers(), public.app_pay_quote(uuid, uuid[]),
  public.app_pay_order_paid(text, text, bigint), public.app_city(text)
  from public, anon, authenticated;
revoke execute on function
  public.partner_board(), public.partner_claim(uuid), public.partner_mark_called(uuid), public.partner_set_fare(uuid, jsonb),
  public.customer_dispute_fare(uuid, text), public.partner_start_trip(uuid, jsonb), public.partner_end_trip(uuid, jsonb),
  public.customer_submit_reading(uuid, text, int), public.admin_resolve_km(uuid, int, text), public.admin_board(uuid, boolean),
  public.admin_unassign(uuid, text), public.admin_set_partner_limits(uuid, numeric, numeric), public.admin_update_settings(jsonb)
  from public, anon;
grant execute on function
  public.partner_board(), public.partner_claim(uuid), public.partner_mark_called(uuid), public.partner_set_fare(uuid, jsonb),
  public.customer_dispute_fare(uuid, text), public.partner_start_trip(uuid, jsonb), public.partner_end_trip(uuid, jsonb),
  public.customer_submit_reading(uuid, text, int), public.admin_resolve_km(uuid, int, text), public.admin_board(uuid, boolean),
  public.admin_unassign(uuid, text), public.admin_set_partner_limits(uuid, numeric, numeric), public.admin_update_settings(jsonb)
  to authenticated;
grant execute on function public.app_pay_quote(uuid, uuid[]), public.app_pay_order_paid(text, text, bigint) to service_role;

-- the timers run every 5 minutes next to the existing ones
select cron.schedule('baste-app-meter-timers', '*/5 * * * *', 'select public.app_run_meter_timers()');
