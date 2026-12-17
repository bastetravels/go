-- App phase 4b (owner approved 17 Dec 2026, plan decisions 1-4): booking advance, cancellation rules, partner strikes, payouts.
-- Additive. Switched OFF by default (advance_enabled = false) until the owner's own small live test payment.
-- Money is only ever worked out here; the app and the edge functions show or pass on what these functions return.
--   1 advance = advance_pct % of the agreed fare, at least advance_min, at most advance_max (never more than the fare)
--   2 the advance belongs to the partner: on trip close it pays the platform charge first, the rest is credit (paid out by admin)
--   3 customer cancels: more than advance_free_cancel_hours before the trip -> full refund; later -> the advance goes to the partner
--   4 partner cancels a confirmed trip -> full refund to the customer + a strike; strike_limit strikes in strike_window_days pause new trips

-- 1. settings
alter table public.app_settings
  add column if not exists advance_enabled boolean not null default false,
  add column if not exists advance_pct numeric(5,2) not null default 10 check (advance_pct > 0 and advance_pct <= 50),
  add column if not exists advance_min numeric(10,2) not null default 300 check (advance_min >= 1),
  add column if not exists advance_max numeric(10,2) not null default 1000 check (advance_max >= 1),
  add column if not exists advance_free_cancel_hours int not null default 24 check (advance_free_cancel_hours between 0 and 168),
  add column if not exists strike_limit int not null default 3 check (strike_limit between 1 and 20),
  add column if not exists strike_window_days int not null default 90 check (strike_window_days between 1 and 365);

-- 2. tables
create table if not exists public.advance_orders (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid not null references public.leads(id),
  partner_id uuid not null references public.partners(id),
  customer_user uuid not null,
  amount numeric(10,2) not null check (amount > 0),
  razorpay_order_id text not null unique,
  razorpay_payment_id text unique,
  status text not null default 'created' check (status in ('created','paid','failed')),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);
create index if not exists advance_orders_lead_idx on public.advance_orders (lead_id, created_at desc);

create table if not exists public.trip_advances (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid not null references public.leads(id),
  partner_id uuid not null references public.partners(id),
  order_id uuid not null unique references public.advance_orders(id),
  amount numeric(10,2) not null check (amount > 0),
  razorpay_payment_id text not null unique,
  status text not null default 'held'
    check (status in ('held','credited','forfeited','refund_pending','refunding','refunded')),
  refund_id text unique,
  note text not null default '',
  paid_at timestamptz not null default now(),
  settled_at timestamptz,
  updated_at timestamptz not null default now()
);
-- at most one live advance per trip (a new partner after a refund can take a new one)
create unique index if not exists trip_advances_live_uq on public.trip_advances (lead_id)
  where status in ('held','refund_pending','refunding');
create index if not exists trip_advances_partner_idx on public.trip_advances (partner_id, paid_at desc);
create index if not exists trip_advances_status_idx on public.trip_advances (status) where status in ('refund_pending','refunding');

create table if not exists public.partner_strikes (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id),
  lead_id uuid references public.leads(id),
  reason text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists partner_strikes_partner_idx on public.partner_strikes (partner_id, created_at desc);

create table if not exists public.partner_payouts (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id),
  amount numeric(10,2) not null check (amount > 0),
  reference text not null default '',
  note text not null default '',
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists partner_payouts_partner_idx on public.partner_payouts (partner_id, created_at desc);

alter table public.advance_orders enable row level security;
alter table public.trip_advances enable row level security;
alter table public.partner_strikes enable row level security;
alter table public.partner_payouts enable row level security;
drop policy if exists admin_read on public.advance_orders;
create policy admin_read on public.advance_orders for select to authenticated using (public.is_admin());
drop policy if exists admin_read on public.trip_advances;
create policy admin_read on public.trip_advances for select to authenticated using (public.is_admin());
drop policy if exists admin_read on public.partner_strikes;
create policy admin_read on public.partner_strikes for select to authenticated using (public.is_admin());
drop policy if exists admin_read on public.partner_payouts;
create policy admin_read on public.partner_payouts for select to authenticated using (public.is_admin());

-- an advance credited to the partner is recorded as a payment towards their platform charges
alter table public.partner_payments drop constraint if exists partner_payments_method_check;
alter table public.partner_payments add constraint partner_payments_method_check
  check (method = any (array['upi','bank','cash','razorpay','other','advance']));

-- 3. helpers
-- when the trip starts (IST): travel date + pickup time when it can be read, else the start of the travel date
create or replace function public.app_trip_start(p_lead uuid)
returns timestamptz language plpgsql stable security definer set search_path = '' as $$
declare d date; tm text; m text[]; h int; mi int;
begin
  select coalesce(t.travel_date, l.travel_date), t.pickup_time into d, tm
    from public.leads l left join public.trips t on t.lead_id = l.id where l.id = p_lead;
  if d is null then return null; end if;
  m := regexp_match(upper(coalesce(tm, '')), '^\s*(\d{1,2})[:.](\d{2})\s*(AM|PM)?');
  if m is not null then
    h := m[1]::int; mi := m[2]::int;
    if m[3] = 'PM' and h < 12 then h := h + 12; elsif m[3] = 'AM' and h = 12 then h := 0; end if;
    if h <= 23 and mi <= 59 then return (d + make_time(h, mi, 0)) at time zone 'Asia/Kolkata'; end if;
  end if;
  return d::timestamp at time zone 'Asia/Kolkata';
end $$;

-- the advance for a trip, from the agreed fare and the settings (null when there is no agreed fare yet)
create or replace function public.app_advance_amount(p_lead uuid)
returns numeric language sql stable security definer set search_path = '' as $$
  with f as (
    select greatest(coalesce(l.distance_km, 0), coalesce(t.fare_min_km_per_day, 0) * coalesce(t.days, 1)) * t.fare_rate
           + coalesce(t.fare_driver_allowance, 0) * coalesce(t.days, 1) as fare
      from public.leads l join public.trips t on t.lead_id = l.id
     where l.id = p_lead and t.fare_rate > 0)
  select least(f.fare, greatest(s.advance_min, least(s.advance_max, round(f.fare * s.advance_pct / 100))))
    from f, public.app_settings s where s.id = 1 and f.fare > 0
$$;

-- why a partner cannot take new trips right now because of strikes (null = fine)
create or replace function public.app_partner_paused(p_partner uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case when count(*) >= s.strike_limit
    then format('New trips are paused: %s cancellations in %s days. Please call baste travels.', count(*), s.strike_window_days) end
  from public.partner_strikes k, public.app_settings s
  where s.id = 1 and k.partner_id = p_partner and k.created_at > now() - make_interval(days => s.strike_window_days)
  group by s.strike_limit, s.strike_window_days
$$;

-- 4. paying the advance (called only by the edge function advance-pay, with the signed-in user's id)
create or replace function public.app_advance_quote(p_user uuid, p_lead uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s public.app_settings; l public.leads; t public.trips; v_amount numeric;
begin
  select * into s from public.app_settings where id = 1;
  if not s.advance_enabled then return jsonb_build_object('ok', false, 'reason', 'disabled'); end if;
  select * into l from public.leads where id = p_lead;
  if l.id is null or public.app_lead_customer_user(l.id) is distinct from p_user then
    return jsonb_build_object('ok', false, 'reason', 'not_found');
  end if;
  select * into t from public.trips where lead_id = l.id;
  if t.lead_id is null or t.status <> 'awaiting_confirmation' or l.status not in ('assigned','contacted') then
    return jsonb_build_object('ok', false, 'reason', 'not_ready');
  end if;
  if exists (select 1 from public.trip_advances where lead_id = l.id and status in ('held','refund_pending','refunding')) then
    return jsonb_build_object('ok', false, 'reason', 'already_paid');
  end if;
  v_amount := public.app_advance_amount(l.id);
  if v_amount is null or v_amount <= 0 then return jsonb_build_object('ok', false, 'reason', 'no_fare'); end if;
  return jsonb_build_object('ok', true, 'lead_id', l.id, 'code', l.code, 'partner_id', t.partner_id,
    'partner_code', (select code from public.partners where id = t.partner_id), 'amount', v_amount);
end $$;

create or replace function public.app_advance_order_created(p_user uuid, p_lead uuid, p_amount numeric, p_order text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare q jsonb;
begin
  q := public.app_advance_quote(p_user, p_lead);
  if not (q->>'ok')::boolean then raise exception 'advance not payable: %', q->>'reason'; end if;
  if (q->>'amount')::numeric <> p_amount then raise exception 'amount changed'; end if;
  insert into public.advance_orders(lead_id, partner_id, customer_user, amount, razorpay_order_id)
  values (p_lead, (q->>'partner_id')::uuid, p_user, p_amount, p_order);
  return jsonb_build_object('ok', true);
end $$;

-- an unpaid order for the same trip and amount from the last 20 minutes (reused so double taps make one order)
create or replace function public.app_advance_open_order(p_user uuid, p_lead uuid, p_amount numeric)
returns text language sql stable security definer set search_path = '' as $$
  select razorpay_order_id from public.advance_orders
   where customer_user = p_user and lead_id = p_lead and amount = p_amount and status = 'created'
     and created_at > now() - interval '20 minutes'
   order by created_at desc limit 1
$$;

-- confirmed payment (only from the signed Razorpay webhook)
create or replace function public.app_advance_paid(p_order text, p_payment text, p_amount_paise bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o public.advance_orders; t public.trips; l public.leads; v_live boolean;
begin
  select * into o from public.advance_orders where razorpay_order_id = p_order for update;
  if o.id is null then return jsonb_build_object('ok', false, 'reason', 'unknown_order'); end if;
  if o.status = 'paid' then return jsonb_build_object('ok', true, 'already', true); end if;
  if p_amount_paise <> round(o.amount * 100) then
    update public.advance_orders set status = 'failed' where id = o.id;
    perform public.log_event(o.lead_id, o.partner_id, 'system', 'advance_mismatch',
      format('Advance payment %s amount %s paise does not match ₹%s; needs a manual refund', p_payment, p_amount_paise, o.amount));
    return jsonb_build_object('ok', false, 'reason', 'amount_mismatch');
  end if;
  update public.advance_orders set status = 'paid', razorpay_payment_id = p_payment, paid_at = now() where id = o.id;
  select * into l from public.leads where id = o.lead_id for update;
  select * into t from public.trips where lead_id = o.lead_id for update;
  -- still the same partner, still waiting for the customer, no other live advance: hold it and confirm the trip
  v_live := l.assigned_partner = o.partner_id and l.status in ('assigned','contacted')
            and t.lead_id is not null and t.status = 'awaiting_confirmation'
            and not exists (select 1 from public.trip_advances where lead_id = o.lead_id and status in ('held','refund_pending','refunding'));
  insert into public.trip_advances(lead_id, partner_id, order_id, amount, razorpay_payment_id, status, note, settled_at)
  values (o.lead_id, o.partner_id, o.id, o.amount, p_payment,
          case when v_live then 'held' else 'refund_pending' end,
          case when v_live then '' else 'Paid after the trip changed; refunded in full' end,
          case when v_live then null else now() end);
  if v_live then
    update public.trips set status = 'confirmed', customer_ack_at = now(), fare_confirmed_at = now(),
           fare_disputed_at = null, updated_at = now() where lead_id = o.lead_id;
    perform public.log_event(o.lead_id, o.partner_id, 'customer', 'advance_paid',
      format('Customer paid the advance ₹%s (%s) and confirmed the fare (₹%s/km)', o.amount, p_payment, t.fare_rate));
    perform public.app_notify((select user_id from public.partners where id = o.partner_id), 'partner',
      'Trip confirmed: ' || l.code, format('The customer paid an advance of ₹%s. It is credited to you when the trip ends.', o.amount), l.code, 'success');
    perform public.app_notify(o.customer_user, 'customer', 'Trip confirmed: ' || l.code,
      format('Advance of ₹%s received. Your partner will be on time.', o.amount), l.code, 'success');
  else
    perform public.log_event(o.lead_id, o.partner_id, 'system', 'advance_refund_due',
      format('Advance ₹%s (%s) arrived after the trip changed; full refund queued', o.amount, p_payment));
  end if;
  return jsonb_build_object('ok', true, 'held', v_live);
end $$;

-- 5. settling the advance
-- trip closed: the advance is paid to the partner (as a payment towards the platform charges; the rest is credit)
create or replace function public.app_advance_credit(p_lead uuid, p_kind text)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.trip_advances; v_code text;
begin
  select * into a from public.trip_advances where lead_id = p_lead and status = 'held' for update;
  if a.id is null then return; end if;
  select code into v_code from public.leads where id = p_lead;
  update public.trip_advances set status = p_kind, settled_at = now(), updated_at = now() where id = a.id;
  insert into public.partner_payments(partner_id, amount, method, reference, note)
  values (a.partner_id, a.amount, 'advance', 'adv:' || a.razorpay_payment_id,
          case when p_kind = 'forfeited' then 'Late cancellation fee (customer advance) ' else 'Customer advance ' end || v_code)
  on conflict do nothing;
  perform public.app_allocate_payments(a.partner_id,
    coalesce((select array_agg(id) from public.partner_charges where lead_id = p_lead and status = 'due'), '{}'));
  perform public.log_event(p_lead, a.partner_id, 'system', 'advance_' || p_kind,
    format('Advance ₹%s credited to the partner (%s)', a.amount, case when p_kind = 'forfeited' then 'late cancellation' else 'trip completed' end));
  perform public.app_notify((select user_id from public.partners where id = a.partner_id), 'partner',
    'Advance credited: ' || v_code, format('₹%s from the customer advance. It pays your platform charge first; the rest is paid out on Monday.', a.amount),
    v_code, 'success');
end $$;

create or replace function public.app_advance_refund_queue(p_lead uuid, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare a public.trip_advances; v_code text;
begin
  select * into a from public.trip_advances where lead_id = p_lead and status = 'held' for update;
  if a.id is null then return; end if;
  select code into v_code from public.leads where id = p_lead;
  update public.trip_advances set status = 'refund_pending', note = left(p_note, 300), settled_at = now(), updated_at = now() where id = a.id;
  perform public.log_event(p_lead, a.partner_id, 'system', 'advance_refund_due', format('Advance ₹%s: full refund queued (%s)', a.amount, p_note));
  perform public.app_notify(public.app_lead_customer_user(p_lead), 'customer', 'Refund on its way: ' || v_code,
    format('Your advance of ₹%s will be refunded in full to the same account (usually 5-7 working days).', a.amount), v_code, 'info');
end $$;

-- lead completed -> credit the advance to the partner
create or replace function public.app_advance_on_lead()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'completed' and old.status is distinct from 'completed' then
    perform public.app_advance_credit(new.id, 'credited');
  end if;
  return null;
end $$;
drop trigger if exists leads_advance on public.leads;
create trigger leads_advance after update of status on public.leads
  for each row when (new.status is distinct from old.status) execute function public.app_advance_on_lead();

-- trip cancelled -> who cancelled decides: customer (refund or late fee), partner (refund + strike), anyone else (refund)
create or replace function public.app_advance_on_trip()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_partner_user uuid; v_start timestamptz; s public.app_settings; v_code text;
begin
  if new.status <> 'cancelled' or old.status = 'cancelled' then return null; end if;
  select * into s from public.app_settings where id = 1;
  select user_id into v_partner_user from public.partners where id = new.partner_id;
  select code into v_code from public.leads where id = new.lead_id;
  if v_uid is not null and v_uid = v_partner_user then
    if old.status = 'confirmed' then
      insert into public.partner_strikes(partner_id, lead_id, reason) values (new.partner_id, new.lead_id, 'Cancelled a confirmed trip');
      perform public.log_event(new.lead_id, new.partner_id, 'system', 'strike', 'Strike: partner cancelled a confirmed trip');
      perform public.app_notify(v_partner_user, 'partner', 'Cancellation recorded: ' || v_code,
        format('Cancelling a confirmed trip counts as a strike. %s strikes in %s days pause new trips.', s.strike_limit, s.strike_window_days),
        v_code, 'warning');
    end if;
    perform public.app_advance_refund_queue(new.lead_id, 'Partner cancelled');
  elsif v_uid is not null and v_uid = public.app_lead_customer_user(new.lead_id) then
    v_start := public.app_trip_start(new.lead_id);
    if v_start is not null and now() > v_start - make_interval(hours => s.advance_free_cancel_hours) then
      perform public.app_advance_credit(new.lead_id, 'forfeited');
    else
      perform public.app_advance_refund_queue(new.lead_id, 'Customer cancelled in time');
    end if;
  else
    perform public.app_advance_refund_queue(new.lead_id, 'Trip cancelled');
  end if;
  return null;
end $$;
drop trigger if exists trips_advance on public.trips;
create trigger trips_advance after update of status on public.trips
  for each row when (new.status is distinct from old.status) execute function public.app_advance_on_trip();

-- 6. refunds (the edge function advance-refund calls Razorpay; these record what happened)
create or replace function public.app_advance_refund_started(p_advance uuid, p_refund text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.trip_advances set status = 'refunding', refund_id = p_refund, updated_at = now()
   where id = p_advance and status = 'refund_pending';
  if not found then raise exception 'advance is not waiting for a refund'; end if;
end $$;

create or replace function public.app_advance_refund_done(p_payment text, p_refund text, p_ok boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare a public.trip_advances;
begin
  select * into a from public.trip_advances where razorpay_payment_id = p_payment for update;
  if a.id is null then return jsonb_build_object('ok', false, 'reason', 'unknown_payment'); end if;
  if a.status = 'refunded' then return jsonb_build_object('ok', true, 'already', true); end if;
  if a.status not in ('refunding','refund_pending') then return jsonb_build_object('ok', false, 'reason', a.status); end if;
  if p_ok then
    update public.trip_advances set status = 'refunded', refund_id = coalesce(p_refund, refund_id), updated_at = now() where id = a.id;
    perform public.log_event(a.lead_id, a.partner_id, 'system', 'advance_refunded', format('Advance ₹%s refunded (%s)', a.amount, p_refund));
  else
    -- back in the queue so the admin can try again
    update public.trip_advances set status = 'refund_pending', refund_id = null, updated_at = now() where id = a.id;
    perform public.log_event(a.lead_id, a.partner_id, 'system', 'advance_refund_failed', format('Refund %s failed; back in the queue', p_refund));
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 7. what the apps see (separate read functions; the main trip lists stay unchanged)
create or replace function public.customer_advances()
returns jsonb language sql stable security definer set search_path = '' as $$
  with s as (select * from public.app_settings where id = 1),
  mine as (select l.id, l.code, t.status trip_status from public.leads l join public.trips t on t.lead_id = l.id
            where l.status <> 'spam' and (l.customer_id = public.my_customer_id()
               or l.phone = (select c.phone from public.customers c where c.user_id = auth.uid())))
  select jsonb_build_object(
    'enabled', (select advance_enabled from s),
    'free_cancel_hours', (select advance_free_cancel_hours from s),
    'items', coalesce((select jsonb_agg(jsonb_build_object(
        'lead_id', m.id, 'code', m.code,
        'due', case when (select advance_enabled from s) and m.trip_status = 'awaiting_confirmation'
                     and not exists (select 1 from public.trip_advances a where a.lead_id = m.id and a.status in ('held','refund_pending','refunding'))
                    then public.app_advance_amount(m.id) end,
        'paid', (select jsonb_build_object('amount', a.amount, 'status', a.status, 'paid_at', a.paid_at)
                   from public.trip_advances a where a.lead_id = m.id order by a.paid_at desc limit 1),
        'free_cancel_until', public.app_trip_start(m.id) - make_interval(hours => (select advance_free_cancel_hours from s))))
      from mine m), '[]'::jsonb))
$$;

create or replace function public.partner_advances()
returns jsonb language sql stable security definer set search_path = '' as $$
  with me as (select public.my_partner_id() id), s as (select * from public.app_settings where id = 1)
  select jsonb_build_object(
    'enabled', (select advance_enabled from s),
    'paused', public.app_partner_paused((select id from me)),
    'strikes', (select count(*) from public.partner_strikes k, s
                 where k.partner_id = (select id from me) and k.created_at > now() - make_interval(days => s.strike_window_days)),
    'strike_limit', (select strike_limit from s),
    'credit', greatest(
        (select coalesce(sum(amount), 0) from public.partner_payments where partner_id = (select id from me))
      - (select coalesce(sum(amount), 0) from public.partner_charges where partner_id = (select id from me) and status = 'paid')
      - (select coalesce(sum(amount), 0) from public.partner_payouts where partner_id = (select id from me)), 0),
    'items', coalesce((select jsonb_agg(jsonb_build_object('lead_id', a.lead_id, 'code', l.code, 'amount', a.amount,
                 'status', a.status, 'paid_at', a.paid_at, 'settled_at', a.settled_at) order by a.paid_at desc)
               from public.trip_advances a join public.leads l on l.id = a.lead_id where a.partner_id = (select id from me)), '[]'::jsonb),
    'payouts', coalesce((select jsonb_agg(jsonb_build_object('amount', amount, 'reference', reference, 'at', created_at) order by created_at desc)
               from public.partner_payouts where partner_id = (select id from me)), '[]'::jsonb))
  where (select id from me) is not null
$$;

-- 8. admin
create or replace function public.admin_advances(p_status text default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'code', l.code, 'partner', p.code, 'amount', a.amount,
            'status', a.status, 'note', a.note, 'payment', a.razorpay_payment_id, 'refund', a.refund_id,
            'paid_at', a.paid_at, 'settled_at', a.settled_at) order by a.paid_at desc)
    from public.trip_advances a join public.leads l on l.id = a.lead_id join public.partners p on p.id = a.partner_id
    where p_status is null or a.status = p_status), '[]'::jsonb);
end $$;

create or replace function public.admin_partner_credits()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  return coalesce((select jsonb_agg(x order by (x->>'credit')::numeric desc) from (
    select jsonb_build_object('partner_id', p.id, 'code', p.code, 'name', coalesce(nullif(p.business_name, ''), p.owner_name),
      'credit', (select coalesce(sum(amount), 0) from public.partner_payments where partner_id = p.id)
              - (select coalesce(sum(amount), 0) from public.partner_charges where partner_id = p.id and status = 'paid')
              - (select coalesce(sum(amount), 0) from public.partner_payouts where partner_id = p.id)) x
    from public.partners p) q where (x->>'credit')::numeric > 0), '[]'::jsonb);
end $$;

create or replace function public.admin_record_payout(p_partner uuid, p_amount numeric, p_reference text, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_credit numeric;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  perform 1 from public.partners where id = p_partner for update;
  v_credit := (select coalesce(sum(amount), 0) from public.partner_payments where partner_id = p_partner)
            - (select coalesce(sum(amount), 0) from public.partner_charges where partner_id = p_partner and status = 'paid')
            - (select coalesce(sum(amount), 0) from public.partner_payouts where partner_id = p_partner);
  if p_amount is null or p_amount <= 0 then raise exception 'Enter the amount paid.'; end if;
  if p_amount > v_credit then raise exception 'The partner credit is only ₹%.', v_credit; end if;
  if coalesce(trim(p_reference), '') = '' then raise exception 'Enter the bank or UPI reference.'; end if;
  insert into public.partner_payouts(partner_id, amount, reference, note, created_by)
  values (p_partner, round(p_amount, 2), left(p_reference, 100), left(coalesce(p_note, ''), 300), auth.uid());
  perform public.log_event(null, p_partner, 'admin', 'payout', format('Payout ₹%s (%s)', p_amount, p_reference));
  perform public.app_notify((select user_id from public.partners where id = p_partner), 'partner', 'Payout sent',
    format('₹%s sent to you (ref %s).', p_amount, p_reference), '', 'success');
  return jsonb_build_object('ok', true, 'credit_left', v_credit - p_amount);
end $$;

create or replace function public.admin_update_advance_settings(p jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  update public.app_settings set
    advance_enabled = coalesce((p->>'advance_enabled')::boolean, advance_enabled),
    advance_pct = coalesce(nullif(p->>'advance_pct','')::numeric, advance_pct),
    advance_min = coalesce(nullif(p->>'advance_min','')::numeric, advance_min),
    advance_max = coalesce(nullif(p->>'advance_max','')::numeric, advance_max),
    advance_free_cancel_hours = coalesce(nullif(p->>'advance_free_cancel_hours','')::int, advance_free_cancel_hours),
    strike_limit = coalesce(nullif(p->>'strike_limit','')::int, strike_limit),
    strike_window_days = coalesce(nullif(p->>'strike_window_days','')::int, strike_window_days)
  where id = 1;
  perform public.log_event(null, null, 'admin', 'settings', 'Advance settings changed: ' || left(p::text, 400));
end $$;

-- 9. existing functions: smallest possible changes
-- payouts reduce the pool that pays charges (no effect while there are no payouts)
create or replace function public.app_allocate_payments(p_partner uuid, p_first uuid[] default '{}'::uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare pool numeric; c record;
begin
  perform 1 from public.partners where id = p_partner for update;
  pool := (select coalesce(sum(amount), 0) from public.partner_payments where partner_id = p_partner)
        - (select coalesce(sum(amount), 0) from public.partner_charges where partner_id = p_partner and status = 'paid')
        - (select coalesce(sum(amount), 0) from public.partner_payouts where partner_id = p_partner);
  for c in select id, amount from public.partner_charges
            where partner_id = p_partner and status = 'due'
            order by (id = any(p_first)) desc, created_at loop
    exit when pool < c.amount;
    update public.partner_charges set status = 'paid', paid_at = now() where id = c.id;
    pool := pool - c.amount;
  end loop;
end $$;

-- the statement's credit also takes payouts off
create or replace function public.partner_statement()
returns jsonb language sql stable security definer set search_path = '' as $$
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
    'credit', greatest((select coalesce(sum(amount), 0) from pay) - (select coalesce(sum(amount), 0) from c where status = 'paid')
                       - (select coalesce(sum(amount), 0) from public.partner_payouts where partner_id = (select id from me)), 0),
    'dues', public.app_partner_dues((select id from me)),
    'charges', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'code', l.code, 'customer', split_part(l.name, ' ', 1),
                       'km', c.km, 'rate', c.rate, 'amount', c.amount, 'status', c.status, 'at', c.created_at,
                       'due_at', c.due_at, 'paid_at', c.paid_at) order by c.created_at desc), '[]')
                from c join public.leads l on l.id = c.lead_id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'amount', amount, 'method', method, 'reference', reference,
                        'at', created_at) order by created_at desc), '[]') from pay))
  where (select id from me) is not null
$$;

-- with the advance switched on, the customer confirms by paying it (customer_ack_trip refuses)
create or replace function public.customer_ack_trip(p_lead uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.trips; v_code text;
begin
  if not public.app_customer_owns(p_lead) then raise exception 'Trip not found'; end if;
  select * into t from public.trips where lead_id = p_lead for update;
  if t.lead_id is null or t.status <> 'awaiting_confirmation' then raise exception 'There are no new trip details to confirm.'; end if;
  if (select advance_enabled from public.app_settings where id = 1) and public.app_advance_amount(p_lead) is not null then
    raise exception 'Please pay the advance to confirm this trip.';
  end if;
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

-- strikes pause claims from the board (one added check)
create or replace function public.partner_claim(p_lead uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); l public.leads; s public.app_settings; d jsonb; v_name text; v_paused text;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into s from public.app_settings where id = 1;
  d := public.app_partner_dues(me);
  if (d->>'blocked')::boolean then
    raise exception 'Please pay your due of ₹% to get new trips.', d->>'due';
  end if;
  v_paused := public.app_partner_paused(me);
  if v_paused is not null then raise exception '%', v_paused; end if;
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

-- 10. grants: service-only functions are closed to the apps
revoke all on function public.app_trip_start(uuid) from public, anon, authenticated;
revoke all on function public.app_advance_amount(uuid) from public, anon, authenticated;
revoke all on function public.app_partner_paused(uuid) from public, anon, authenticated;
revoke all on function public.app_advance_quote(uuid, uuid) from public, anon, authenticated;
revoke all on function public.app_advance_order_created(uuid, uuid, numeric, text) from public, anon, authenticated;
revoke all on function public.app_advance_open_order(uuid, uuid, numeric) from public, anon, authenticated;
revoke all on function public.app_advance_paid(text, text, bigint) from public, anon, authenticated;
revoke all on function public.app_advance_credit(uuid, text) from public, anon, authenticated;
revoke all on function public.app_advance_refund_queue(uuid, text) from public, anon, authenticated;
revoke all on function public.app_advance_refund_started(uuid, text) from public, anon, authenticated;
revoke all on function public.app_advance_refund_done(text, text, boolean) from public, anon, authenticated;
revoke all on function public.app_advance_on_lead() from public, anon, authenticated;
revoke all on function public.app_advance_on_trip() from public, anon, authenticated;
grant execute on function public.app_trip_start(uuid), public.app_advance_amount(uuid), public.app_partner_paused(uuid),
  public.app_advance_quote(uuid, uuid), public.app_advance_order_created(uuid, uuid, numeric, text),
  public.app_advance_open_order(uuid, uuid, numeric), public.app_advance_paid(text, text, bigint),
  public.app_advance_refund_started(uuid, text), public.app_advance_refund_done(text, text, boolean) to service_role;
revoke all on function public.customer_advances() from public, anon;
revoke all on function public.partner_advances() from public, anon;
revoke all on function public.admin_advances(text) from public, anon;
revoke all on function public.admin_partner_credits() from public, anon;
revoke all on function public.admin_record_payout(uuid, numeric, text, text) from public, anon;
revoke all on function public.admin_update_advance_settings(jsonb) from public, anon;
grant execute on function public.customer_advances(), public.partner_advances(), public.admin_advances(text),
  public.admin_partner_credits(), public.admin_record_payout(uuid, numeric, text, text),
  public.admin_update_advance_settings(jsonb) to authenticated;
