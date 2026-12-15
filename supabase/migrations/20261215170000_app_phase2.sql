-- Baste Travels app, Phase 2 (plan approved by the owner, 15 Dec 2026).
-- Additive only: new columns, new tables, new functions. Nothing existing is renamed or removed.
--
-- Option B (charge after the trip) applies only to partners whose billing_mode = 'postpaid'.
-- Every existing partner stays 'wallet' (prepaid, today's rules) until the owner switches them, so the live
-- website, wallet and lead marketplace behave exactly as before this migration.
-- The one existing function changed is admin_assign: for a 'wallet' partner it does exactly what it did;
-- for a 'postpaid' partner it charges nothing at assignment and waits for the partner to accept.

------------------------------------------------------------------------------------------------
-- 1. Additive columns
------------------------------------------------------------------------------------------------
alter table public.leads
  add column if not exists travel_type text not null default '',
  add column if not exists return_date date,
  add column if not exists extra_stops text[] not null default '{}',
  add column if not exists luggage text not null default '',
  add column if not exists special_requests text not null default '',
  add column if not exists partner_response text check (partner_response in ('pending','accepted')),
  add column if not exists partner_responded_at timestamptz;

alter table public.partners
  add column if not exists billing_mode text not null default 'wallet' check (billing_mode in ('wallet','postpaid')),
  add column if not exists rate_per_km numeric(6,2) check (rate_per_km > 0 and rate_per_km <= 50),
  add column if not exists description text not null default '',
  add column if not exists logo_url text not null default '',
  add column if not exists address text not null default '',
  add column if not exists state text not null default '',
  add column if not exists pincode text not null default '';
-- the admin website edits these profile fields directly (admin_all policy); money fields only via functions
grant update (description, logo_url, address, state, pincode) on public.partners to authenticated;

------------------------------------------------------------------------------------------------
-- 2. New tables
------------------------------------------------------------------------------------------------
create table if not exists public.partner_drivers (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 80),
  phone text check (phone ~ '^[6-9][0-9]{9}$'),
  licence_no text not null default '',
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists partner_drivers_partner_idx on public.partner_drivers(partner_id);

create table if not exists public.trips (
  lead_id uuid primary key references public.leads(id) on delete cascade,
  partner_id uuid not null references public.partners(id),
  status text not null default 'awaiting_confirmation'
    check (status in ('awaiting_confirmation','confirmed','in_progress','completed','cancelled')),
  travel_date date,
  pickup_time text not null default '',
  pickup_address text not null default '',
  pickup_lat numeric(9,6),
  pickup_lng numeric(9,6),
  days int check (days between 1 and 60),
  passengers int check (passengers between 1 and 60),
  pickup_schedule text not null default '',
  return_schedule text not null default '',
  extra_stops text[] not null default '{}',
  instructions text not null default '',
  parking_toll text not null default '',
  agreed_amount numeric(10,2) check (agreed_amount >= 0),
  terms text not null default '',
  driver_id uuid references public.partner_drivers(id) on delete set null,
  vehicle_id uuid references public.partner_vehicles(id) on delete set null,
  customer_ack_at timestamptz,
  odo_start int check (odo_start >= 0),
  odo_end int check (odo_end >= 0),
  actual_km int check (actual_km between 1 and 5000),
  odo_photo text not null default '',
  completion_notes text not null default '',
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists trips_partner_idx on public.trips(partner_id);
create index if not exists trips_driver_idx on public.trips(driver_id);
create index if not exists trips_vehicle_idx on public.trips(vehicle_id);

create table if not exists public.trip_passengers (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid not null references public.trips(lead_id) on delete cascade,
  position int not null default 0,
  full_name text not null check (length(trim(full_name)) between 1 and 80),
  phone text check (phone ~ '^[6-9][0-9]{9}$'),
  kind text not null default 'adult' check (kind in ('adult','child','senior'))
);
create index if not exists trip_passengers_lead_idx on public.trip_passengers(lead_id);

create table if not exists public.partner_charges (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id),
  lead_id uuid not null unique references public.leads(id),   -- one charge per trip, never two
  km int not null check (km between 1 and 5000),
  rate numeric(6,2) not null check (rate > 0),
  amount numeric(10,2) not null check (amount >= 0),
  status text not null default 'due' check (status in ('due','waived')),
  note text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists partner_charges_partner_idx on public.partner_charges(partner_id);

create table if not exists public.partner_payments (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id),
  amount numeric(10,2) not null check (amount > 0),
  method text not null check (method in ('upi','bank','cash','razorpay','other')),
  reference text not null default '',
  note text not null default '',
  recorded_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists partner_payments_partner_idx on public.partner_payments(partner_id);
-- the same payment reference can never be recorded twice for a partner
create unique index if not exists partner_payments_ref_uq on public.partner_payments(partner_id, reference) where reference <> '';

create table if not exists public.partner_documents (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id) on delete cascade,
  kind text not null check (kind in ('pan','gstin','registration','id_proof','permit','insurance','other')),
  number text not null default '',
  file_path text not null default '',
  status text not null default 'submitted' check (status in ('submitted','verified','rejected')),
  created_at timestamptz not null default now()
);
create index if not exists partner_documents_partner_idx on public.partner_documents(partner_id);

create table if not exists public.trip_reviews (
  lead_id uuid primary key references public.leads(id) on delete cascade,
  customer_id uuid references public.customers(id) on delete set null,
  partner_id uuid references public.partners(id),
  overall int not null check (overall between 1 and 5),
  service int check (service between 1 and 5),
  driver int check (driver between 1 and 5),
  cleanliness int check (cleanliness between 1 and 5),
  punctuality int check (punctuality between 1 and 5),
  comment text not null default '',
  photos text[] not null default '{}',
  created_at timestamptz not null default now()
);
create index if not exists trip_reviews_partner_idx on public.trip_reviews(partner_id);
create index if not exists trip_reviews_customer_idx on public.trip_reviews(customer_id);

create table if not exists public.saved_places (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.customers(id) on delete cascade,
  label text not null default '' check (length(label) <= 40),
  address text not null check (length(trim(address)) between 1 and 200),
  lat numeric(9,6),
  lng numeric(9,6),
  created_at timestamptz not null default now()
);
create index if not exists saved_places_customer_idx on public.saved_places(customer_id);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('customer','partner')),
  title text not null,
  body text not null default '',
  ref_code text not null default '',
  kind text not null default 'info' check (kind in ('info','success','warning')),
  read_at timestamptz,
  created_at timestamptz not null default now()
);
create index if not exists notifications_user_idx on public.notifications(user_id, created_at desc);

create table if not exists public.device_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('customer','partner')),
  platform text not null check (platform in ('android','ios','web')),
  token text not null unique check (length(token) between 20 and 4096),
  active boolean not null default true,
  last_seen timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create index if not exists device_tokens_user_idx on public.device_tokens(user_id);

------------------------------------------------------------------------------------------------
-- 3. Row-level security: the app reads and writes only through the functions below.
--    Admin (website) may read every new table; partners may read their own drivers, charges,
--    payments and documents. Nobody but the database functions can write.
------------------------------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['partner_drivers','trips','trip_passengers','partner_charges','partner_payments',
                           'partner_documents','trip_reviews','saved_places','notifications','device_tokens'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
    execute format('drop policy if exists admin_read on public.%I', t);
    if t <> 'device_tokens' then
      execute format('grant select on public.%I to authenticated', t);
      execute format('create policy admin_read on public.%I for select to authenticated using ((select public.is_admin()))', t);
    end if;
  end loop;
  foreach t in array array['partner_drivers','partner_charges','partner_payments','partner_documents'] loop
    execute format('drop policy if exists partner_own on public.%I', t);
    execute format('create policy partner_own on public.%I for select to authenticated using (partner_id = (select public.my_partner_id()))', t);
  end loop;
end $$;
drop policy if exists own_read on public.notifications;
create policy own_read on public.notifications for select to authenticated using (user_id = (select auth.uid()));

------------------------------------------------------------------------------------------------
-- 4. Helpers (internal: not callable from the app)
------------------------------------------------------------------------------------------------
-- the signed-in user's partner row in any status (an applicant is 'pending'; my_partner_id() covers approved only)
create or replace function public.app_partner_row_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select id from public.partners where user_id = auth.uid()
$$;

-- the per-km platform rate for a partner: their own rate, else the default in app_settings
create or replace function public.app_rate(p_partner uuid) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce((select rate_per_km from public.partners where id = p_partner),
                  (select partner_fee_per_km from public.app_settings where id = 1))
$$;

-- true when the lead belongs to the signed-in customer (linked account, or same verified mobile number)
create or replace function public.app_customer_owns(p_lead uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.leads l
    where l.id = p_lead and l.status <> 'spam'
      and (l.customer_id = public.my_customer_id()
           or l.phone = (select c.phone from public.customers c where c.user_id = auth.uid())))
$$;

-- in-app notification (Phase 5 adds the push message for each new row)
create or replace function public.app_notify(p_user uuid, p_role text, p_title text, p_body text, p_ref text, p_kind text default 'info')
returns void language sql security definer set search_path = '' as $$
  insert into public.notifications(user_id, role, title, body, ref_code, kind)
  select p_user, p_role, left(p_title, 120), left(coalesce(p_body, ''), 500), coalesce(p_ref, ''), p_kind
  where p_user is not null
$$;

-- the customer login (if any) behind a lead
create or replace function public.app_lead_customer_user(p_lead uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select c.user_id from public.leads l
  join public.customers c on c.id = l.customer_id or (l.customer_id is null and c.phone = l.phone)
  where l.id = p_lead and c.user_id is not null
  order by (c.id = l.customer_id) desc limit 1
$$;

-- the Figma status a customer sees for a lead
create or replace function public.app_stage(p_lead uuid) returns text
language sql stable security definer set search_path = '' as $$
  select case
    when l.status in ('cancelled','lost','cancel_requested','spam') or t.status = 'cancelled' then 'Cancelled'
    when l.status = 'completed' and exists (select 1 from public.trip_reviews r where r.lead_id = l.id) then 'Trip Completed'
    when l.status = 'completed' then 'Feedback Pending'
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
-- 5. Shared (customer and partner)
------------------------------------------------------------------------------------------------
create or replace function public.app_me() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'phone', (select phone from public.phone_identities where user_id = auth.uid()),
    'customer', (select jsonb_build_object('id', c.id, 'name', c.name, 'email', c.email) from public.customers c where c.user_id = auth.uid()),
    'partner', (select jsonb_build_object('id', p.id, 'code', p.code, 'status', p.status, 'business_name', p.business_name,
                       'owner_name', p.owner_name, 'billing_mode', p.billing_mode, 'rules_version', p.rules_version)
                from public.partners p where p.user_id = auth.uid()),
    'unread', (select count(*) from public.notifications n where n.user_id = auth.uid() and n.read_at is null))
$$;

create or replace function public.my_notifications(p_role text default null, p_limit int default 50) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'role', n.role, 'title', n.title, 'body', n.body, 'ref', n.ref_code,
                                               'kind', n.kind, 'read', n.read_at is not null, 'at', n.created_at) order by n.created_at desc), '[]')
  from (select * from public.notifications
        where user_id = auth.uid() and (p_role is null or role = p_role)
        order by created_at desc limit least(greatest(coalesce(p_limit, 50), 1), 200)) n
$$;

create or replace function public.mark_notifications_read(p_ids uuid[] default null) returns void
language sql security definer set search_path = '' as $$
  update public.notifications set read_at = now()
  where user_id = auth.uid() and read_at is null and (p_ids is null or id = any(p_ids))
$$;

create or replace function public.register_device(p_token text, p_platform text, p_role text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  if p_role not in ('customer','partner') or p_platform not in ('android','ios','web') then raise exception 'Bad request'; end if;
  insert into public.device_tokens(user_id, role, platform, token)
  values (auth.uid(), p_role, p_platform, p_token)
  on conflict (token) do update set user_id = excluded.user_id, role = excluded.role, platform = excluded.platform,
                                    active = true, last_seen = now();
end $$;

create or replace function public.unregister_device(p_token text) returns void
language sql security definer set search_path = '' as $$
  delete from public.device_tokens where token = p_token and user_id = auth.uid()
$$;

------------------------------------------------------------------------------------------------
-- 6. Customer
------------------------------------------------------------------------------------------------
-- new enquiry from the app: the website's submit_lead (same checks, codes and follow-ups), then the app's extra fields
create or replace function public.customer_create_enquiry(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c public.customers; r jsonb; v_ret date; v_lead uuid;
begin
  select * into c from public.customers where user_id = auth.uid();
  if c.id is null then raise exception 'Sign in first'; end if;
  r := public.submit_lead((p - 'phone' - 'website' - 'code') || jsonb_build_object(
         'phone', c.phone, 'name', coalesce(nullif(p->>'name', ''), c.name), 'email', coalesce(nullif(p->>'email', ''), c.email),
         'source_form', 'app', 'source_page', 'app'));
  if coalesce((r->>'duplicate')::boolean, false) then
    -- the same trip sent again within 30 minutes: keep the first enquiry's details, only link the account
    update public.leads set customer_id = c.id where code = r->>'code' and phone = c.phone and customer_id is null;
    return jsonb_build_object('ok', true, 'code', r->>'code', 'duplicate', true,
                              'lead_id', (select id from public.leads where code = r->>'code' and phone = c.phone));
  end if;
  begin v_ret := nullif(p->>'return_date', '')::date; exception when others then v_ret := null; end;
  update public.leads set
      customer_id = c.id,
      travel_type = left(coalesce(p->>'travel_type', ''), 40),
      return_date = v_ret,
      extra_stops = coalesce((select array_agg(left(x, 200)) from (select jsonb_array_elements_text(coalesce(p->'extra_stops', '[]')) x limit 5) s), '{}'),
      luggage = left(coalesce(p->>'luggage', ''), 200),
      special_requests = left(coalesce(p->>'special_requests', ''), 500)
    where code = r->>'code' and phone = c.phone and (customer_id is null or customer_id = c.id)
    returning id into v_lead;
  if v_lead is not null then
    perform public.app_notify(auth.uid(), 'customer', 'Enquiry received: ' || (r->>'code'),
      'Baste Travels will assign a suitable travel partner.', r->>'code', 'success');
  end if;
  return jsonb_build_object('ok', true, 'code', r->>'code', 'lead_id', v_lead);
end $$;

create or replace function public.customer_cancel_enquiry(p_lead uuid, p_reason text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare l public.leads;
begin
  if not public.app_customer_owns(p_lead) then raise exception 'Trip not found'; end if;
  select * into l from public.leads where id = p_lead for update;
  if l.status in ('new','offered','unassigned') then
    update public.leads set status = 'cancelled' where id = l.id;   -- trigger closes the open follow-ups and offers
    perform public.log_event(l.id, null, 'customer', 'cancelled', 'Customer cancelled in the app: ' || coalesce(nullif(p_reason, ''), '-'));
  elsif l.status in ('assigned','contacted') then
    update public.leads set status = 'cancel_requested' where id = l.id;
    update public.trips set status = 'cancelled', updated_at = now() where lead_id = l.id and status <> 'completed';
    insert into public.followups(lead_id, partner_id, audience, kind, note)
    values (l.id, l.assigned_partner, 'admin', 'cancel_review', 'Customer cancelled in the app: ' || coalesce(nullif(p_reason, ''), '-'))
    on conflict do nothing;
    perform public.log_event(l.id, l.assigned_partner, 'customer', 'cancel_requested', 'Customer cancelled in the app: ' || coalesce(nullif(p_reason, ''), '-'));
    perform public.app_notify((select user_id from public.partners where id = l.assigned_partner), 'partner',
      'Customer cancelled ' || l.code, coalesce(nullif(p_reason, ''), 'The customer cancelled this trip.'), l.code, 'warning');
  else
    raise exception 'This trip can no longer be cancelled here. Please call Baste Travels.';
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- everything the customer's My Trips and Partners tabs show; partner contact only once they have accepted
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
          'phone', case when coalesce(l.partner_response, 'accepted') = 'accepted' and l.status in ('assigned','contacted')
                        then coalesce(nullif(p.whatsapp, ''), p.phone) end) end,
      'trip', case when t.lead_id is not null then jsonb_build_object(
          'status', t.status, 'travel_date', t.travel_date, 'pickup_time', t.pickup_time, 'pickup_address', t.pickup_address,
          'pickup_lat', t.pickup_lat, 'pickup_lng', t.pickup_lng, 'days', t.days, 'passengers', t.passengers,
          'pickup_schedule', t.pickup_schedule, 'return_schedule', t.return_schedule, 'extra_stops', t.extra_stops,
          'instructions', t.instructions, 'parking_toll', t.parking_toll, 'agreed_amount', t.agreed_amount, 'terms', t.terms,
          'customer_ack_at', t.customer_ack_at, 'actual_km', t.actual_km, 'completed_at', t.completed_at,
          'completion_notes', t.completion_notes,
          'driver', (select jsonb_build_object('name', d.name, 'phone', case when t.status in ('confirmed','in_progress') then d.phone end)
                     from public.partner_drivers d where d.id = t.driver_id),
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

create or replace function public.customer_ack_trip(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare t public.trips; v_code text;
begin
  if not public.app_customer_owns(p_lead) then raise exception 'Trip not found'; end if;
  select * into t from public.trips where lead_id = p_lead for update;
  if t.lead_id is null or t.status <> 'awaiting_confirmation' then raise exception 'There are no new trip details to confirm.'; end if;
  update public.trips set status = 'confirmed', customer_ack_at = now(), updated_at = now() where lead_id = p_lead;
  select code into v_code from public.leads where id = p_lead;
  perform public.log_event(p_lead, t.partner_id, 'customer', 'trip_acknowledged', 'Customer confirmed the trip details');
  perform public.app_notify((select user_id from public.partners where id = t.partner_id), 'partner',
    'Customer confirmed ' || v_code, 'The customer accepted the trip details.', v_code, 'success');
  return jsonb_build_object('ok', true);
end $$;

-- review after a completed trip; also feeds the existing rating and trip-check logic (apply_customer_feedback)
create or replace function public.customer_review_trip(p_lead uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare l public.leads; v_overall int := nullif(p->>'overall', '')::int;
  sc int[];
begin
  if not public.app_customer_owns(p_lead) then raise exception 'Trip not found'; end if;
  select * into l from public.leads where id = p_lead;
  if l.status <> 'completed' then raise exception 'You can review a trip once it is completed.'; end if;
  if exists (select 1 from public.trip_reviews where lead_id = p_lead) then raise exception 'You have already reviewed this trip.'; end if;
  if v_overall is null or v_overall not between 1 and 5 then raise exception 'Please choose a rating from 1 to 5 stars.'; end if;
  sc := array[nullif(p->>'service','')::int, nullif(p->>'driver','')::int, nullif(p->>'cleanliness','')::int, nullif(p->>'punctuality','')::int];
  insert into public.trip_reviews(lead_id, customer_id, partner_id, overall, service, driver, cleanliness, punctuality, comment, photos)
  values (p_lead, public.my_customer_id(), l.assigned_partner, v_overall,
          case when sc[1] between 1 and 5 then sc[1] end, case when sc[2] between 1 and 5 then sc[2] end,
          case when sc[3] between 1 and 5 then sc[3] end, case when sc[4] between 1 and 5 then sc[4] end,
          left(coalesce(p->>'comment', ''), 1000),
          coalesce((select array_agg(x) from (select jsonb_array_elements_text(coalesce(p->'photos', '[]')) x limit 5) s
                    where x like 'c/' || public.my_customer_id()::text || '/%'), '{}'));
  perform public.apply_customer_feedback(p_lead, 'yes', v_overall, p->>'comment', true);
  perform public.app_notify((select user_id from public.partners where id = l.assigned_partner), 'partner',
    format('New %s-star review (%s)', v_overall, l.code), left(coalesce(p->>'comment', ''), 200), l.code, 'info');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.customer_places() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'label', label, 'address', address, 'lat', lat, 'lng', lng) order by created_at desc), '[]')
  from public.saved_places where customer_id = public.my_customer_id()
$$;

create or replace function public.customer_save_place(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid; me uuid := public.my_customer_id();
begin
  if me is null then raise exception 'Sign in first'; end if;
  if (select count(*) from public.saved_places where customer_id = me) >= 20 then raise exception 'You can save up to 20 places.'; end if;
  insert into public.saved_places(customer_id, label, address, lat, lng)
  values (me, left(coalesce(p->>'label', ''), 40), left(trim(coalesce(p->>'address', '')), 200),
          nullif(p->>'lat', '')::numeric, nullif(p->>'lng', '')::numeric)
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.customer_delete_place(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  delete from public.saved_places where id = p_id and customer_id = public.my_customer_id()
$$;

-- partner application from the app: the website's submit_partner_application (same rules and checks),
-- then the applicant's own login and the app's extra fields are attached to that one partner row
create or replace function public.app_apply_partner(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_phone text := (select phone from public.phone_identities where user_id = auth.uid()); r jsonb; v_id uuid;
begin
  if v_phone is null then raise exception 'Sign in with your mobile number first'; end if;
  r := public.submit_partner_application((p - 'phone' - 'website') || jsonb_build_object('phone', v_phone));
  update public.partners set
      user_id = coalesce(user_id, auth.uid()),
      description = case when description = '' then left(coalesce(p->>'description', ''), 600) else description end,
      address = case when address = '' then left(coalesce(p->>'address', ''), 200) else address end,
      state = case when state = '' then left(coalesce(p->>'state', ''), 60) else state end,
      pincode = case when pincode = '' and coalesce(p->>'pincode', '') ~ '^[1-9][0-9]{5}$' then p->>'pincode' else pincode end
    where phone = v_phone and (user_id is null or user_id = auth.uid())
    returning id into v_id;
  return jsonb_build_object('ok', true, 'existing', coalesce((r->>'existing')::boolean, false), 'partner_id', v_id);
end $$;

------------------------------------------------------------------------------------------------
-- 7. Partner
------------------------------------------------------------------------------------------------
-- an applicant (pending) can add documents and complete the profile; approved partners too
create or replace function public.partner_update_profile(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.app_partner_row_id();
begin
  if me is null then raise exception 'Partner account not found'; end if;
  update public.partners set
      description = left(coalesce(p->>'description', description), 600),
      address = left(coalesce(p->>'address', address), 200),
      state = left(coalesce(p->>'state', state), 60),
      pincode = case when coalesce(p->>'pincode', '') ~ '^[1-9][0-9]{5}$' then p->>'pincode' else pincode end,
      email = left(coalesce(p->>'email', email), 120),
      service_areas = coalesce((select array_agg(left(x, 60)) from (select jsonb_array_elements_text(p->'service_areas') x limit 30) s), service_areas),
      logo_url = case when coalesce(p->>'logo_url', '') like 'p/' || me::text || '/%' then p->>'logo_url' else logo_url end
    where id = me;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.partner_add_document(p_kind text, p_number text, p_file text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.app_partner_row_id(); v_id uuid;
begin
  if me is null then raise exception 'Partner account not found'; end if;
  if coalesce(p_file, '') <> '' and p_file not like 'p/' || me::text || '/%' then raise exception 'Upload the file again'; end if;
  if (select count(*) from public.partner_documents where partner_id = me) >= 30 then raise exception 'Too many documents'; end if;
  insert into public.partner_documents(partner_id, kind, number, file_path)
  values (me, p_kind, left(upper(trim(coalesce(p_number, ''))), 40), coalesce(p_file, ''))
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.partner_profile() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', p.id, 'code', p.code, 'status', p.status, 'business_name', p.business_name, 'owner_name', p.owner_name,
    'phone', p.phone, 'whatsapp', p.whatsapp, 'email', p.email, 'city', p.city, 'base_area', p.base_area, 'service_areas', p.service_areas,
    'vehicle_types', p.vehicle_types, 'fleet_size', p.fleet_size, 'description', p.description, 'logo_url', p.logo_url,
    'address', p.address, 'state', p.state, 'pincode', p.pincode, 'billing_mode', p.billing_mode, 'rate_per_km', public.app_rate(p.id),
    'wallet_balance', p.wallet_balance, 'trips_completed', p.trips_completed,
    'rating', case when p.rating_count > 0 then round(p.rating_sum::numeric / p.rating_count, 1) end, 'rating_count', p.rating_count,
    'rules_version', p.rules_version, 'approved_at', p.approved_at,
    'documents', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'kind', d.kind, 'number', d.number, 'status', d.status) order by d.created_at), '[]')
                  from public.partner_documents d where d.partner_id = p.id),
    'vehicles', (select coalesce(jsonb_agg(jsonb_build_object('id', v.id, 'category', v.category, 'model', v.model, 'reg_no', v.reg_no,
                        'permit_valid_till', v.permit_valid_till, 'insurance_valid_till', v.insurance_valid_till) order by v.created_at), '[]')
                 from public.partner_vehicles v where v.partner_id = p.id),
    'drivers', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'phone', d.phone, 'licence_no', d.licence_no) order by d.created_at), '[]')
                from public.partner_drivers d where d.partner_id = p.id and d.active),
    'reviews', (select coalesce(jsonb_agg(jsonb_build_object('overall', r.overall, 'comment', r.comment, 'at', r.created_at, 'code', l.code) order by r.created_at desc), '[]')
                from (select * from public.trip_reviews where partner_id = p.id order by created_at desc limit 20) r join public.leads l on l.id = r.lead_id))
  from public.partners p where p.id = public.app_partner_row_id()
$$;

create or replace function public.partner_save_vehicle(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.app_partner_row_id(); v_id uuid;
begin
  if me is null then raise exception 'Partner account not found'; end if;
  if coalesce(p->>'category', '') not in ('5','7','tempo') then raise exception 'Choose the vehicle category'; end if;
  if (select count(*) from public.partner_vehicles where partner_id = me) >= 200 then raise exception 'Too many vehicles'; end if;
  insert into public.partner_vehicles(partner_id, category, model, reg_no, permit_valid_till, insurance_valid_till)
  values (me, p->>'category', left(coalesce(p->>'model', ''), 60), left(upper(regexp_replace(coalesce(p->>'reg_no', ''), '\s', '', 'g')), 15),
          nullif(p->>'permit_valid_till', '')::date, nullif(p->>'insurance_valid_till', '')::date)
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.partner_save_driver(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); v_id uuid; v_phone text := nullif(right(regexp_replace(coalesce(p->>'phone', ''), '\D', '', 'g'), 10), '');
begin
  if me is null then raise exception 'Partner account not active'; end if;
  if (select count(*) from public.partner_drivers where partner_id = me and active) >= 200 then raise exception 'Too many drivers'; end if;
  if nullif(p->>'id', '') is not null then
    update public.partner_drivers set name = left(trim(coalesce(p->>'name', name)), 80), phone = v_phone,
           licence_no = left(upper(trim(coalesce(p->>'licence_no', licence_no))), 30)
     where id = (p->>'id')::uuid and partner_id = me returning id into v_id;
    if v_id is null then raise exception 'Driver not found'; end if;
  else
    insert into public.partner_drivers(partner_id, name, phone, licence_no)
    values (me, left(trim(coalesce(p->>'name', '')), 80), v_phone, left(upper(trim(coalesce(p->>'licence_no', ''))), 30))
    returning id into v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.partner_remove_driver(p_id uuid) returns void
language sql security definer set search_path = '' as $$
  update public.partner_drivers set active = false where id = p_id and partner_id = public.my_partner_id()
$$;

-- the partner's Dashboard, Leads and Trips tabs; the customer's phone only after the partner accepted
create or replace function public.partner_leads() returns jsonb
language sql stable security definer set search_path = '' as $$
  with me as (select public.my_partner_id() id)
  select jsonb_build_object(
    'assigned', (select coalesce(jsonb_agg(x.j order by x.at desc), '[]') from (
      select coalesce(l.assigned_at, l.created_at) at, jsonb_build_object(
        'lead_id', l.id, 'code', l.code, 'status', l.status, 'stage', public.app_stage(l.id),
        'response', coalesce(l.partner_response, 'accepted'), 'assigned_at', l.assigned_at, 'created_at', l.created_at,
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
        'charge', (select jsonb_build_object('km', c.km, 'rate', c.rate, 'amount', c.amount, 'status', c.status)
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

-- accept or decline an enquiry the admin assigned (postpaid partners; wallet partners already paid when assigned)
create or replace function public.partner_respond_assignment(p_lead uuid, p_accept boolean, p_reason text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); l public.leads; v_name text;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into l from public.leads where id = p_lead and assigned_partner = me for update;
  if l.id is null then raise exception 'Lead not found'; end if;
  if l.status <> 'assigned' or l.partner_response is distinct from 'pending' then raise exception 'This lead has already been answered.'; end if;
  select coalesce(nullif(business_name, ''), owner_name) into v_name from public.partners where id = me;
  if p_accept then
    update public.leads set partner_response = 'accepted', partner_responded_at = now(), status = 'contacted' where id = l.id;
    update public.followups set done_at = now(), outcome = 'accepted' where lead_id = l.id and kind = 'partner_contact' and done_at is null;
    perform public.log_event(l.id, me, 'partner', 'accepted', 'Partner accepted the lead');
    perform public.app_notify(public.app_lead_customer_user(l.id), 'customer', 'Partner accepted ' || l.code,
      v_name || ' accepted your enquiry and will call you shortly.', l.code, 'success');
  else
    update public.leads set partner_response = null, partner_responded_at = now(), status = 'unassigned',
           assigned_partner = null, assigned_at = null, fee_km = null, fee_amount = null where id = l.id;
    update public.followups set done_at = now(), outcome = 'partner_declined'
     where lead_id = l.id and kind in ('partner_contact','customer_check') and done_at is null;
    insert into public.followups(lead_id, audience, kind, note)
    values (l.id, 'admin', 'unassigned_lead', 'Partner declined: ' || coalesce(nullif(p_reason, ''), '-') || '. Assign another partner.')
    on conflict do nothing;
    perform public.log_event(l.id, me, 'partner', 'declined', 'Partner declined the lead: ' || coalesce(nullif(p_reason, ''), '-'));
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- trip details after the price is agreed: date, pickup, passengers, driver, car, optional agreed amount
create or replace function public.partner_save_trip(p_lead uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); l public.leads; v_driver uuid := nullif(p->>'driver_id', '')::uuid;
  v_vehicle uuid := nullif(p->>'vehicle_id', '')::uuid; v_date date; i int := 0; px jsonb;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into l from public.leads where id = p_lead and assigned_partner = me for update;
  if l.id is null then raise exception 'Lead not found'; end if;
  if l.status not in ('assigned','contacted') or coalesce(l.partner_response, 'accepted') <> 'accepted' then
    raise exception 'Accept the lead before adding trip details.';
  end if;
  if exists (select 1 from public.trips where lead_id = l.id and status in ('in_progress','completed','cancelled')) then
    raise exception 'This trip can no longer be edited.';
  end if;
  if v_driver is not null and not exists (select 1 from public.partner_drivers where id = v_driver and partner_id = me and active) then
    raise exception 'Choose one of your drivers';
  end if;
  if v_vehicle is not null and not exists (select 1 from public.partner_vehicles where id = v_vehicle and partner_id = me) then
    raise exception 'Choose one of your vehicles';
  end if;
  begin v_date := nullif(p->>'travel_date', '')::date; exception when others then raise exception 'Check the travel date'; end;
  insert into public.trips as t (lead_id, partner_id, status, travel_date, pickup_time, pickup_address, pickup_lat, pickup_lng, days, passengers,
                                 pickup_schedule, return_schedule, extra_stops, instructions, parking_toll, agreed_amount, terms, driver_id, vehicle_id)
  values (l.id, me, 'awaiting_confirmation', coalesce(v_date, l.travel_date), left(coalesce(p->>'pickup_time', ''), 30),
          left(coalesce(nullif(p->>'pickup_address', ''), l.pickup), 200), nullif(p->>'pickup_lat', '')::numeric, nullif(p->>'pickup_lng', '')::numeric,
          nullif(p->>'days', '')::int, coalesce(nullif(p->>'passengers', '')::int, l.passengers),
          left(coalesce(p->>'pickup_schedule', ''), 300), left(coalesce(p->>'return_schedule', ''), 300),
          coalesce((select array_agg(left(x, 200)) from (select jsonb_array_elements_text(coalesce(p->'extra_stops', '[]')) x limit 10) s), '{}'),
          left(coalesce(p->>'instructions', ''), 1000), left(coalesce(p->>'parking_toll', ''), 300),
          nullif(p->>'agreed_amount', '')::numeric, left(coalesce(p->>'terms', ''), 1000), v_driver, v_vehicle)
  on conflict (lead_id) do update set
    status = 'awaiting_confirmation', customer_ack_at = null,   -- changed details are confirmed again by the customer
    travel_date = excluded.travel_date, pickup_time = excluded.pickup_time, pickup_address = excluded.pickup_address,
    pickup_lat = excluded.pickup_lat, pickup_lng = excluded.pickup_lng, days = excluded.days, passengers = excluded.passengers,
    pickup_schedule = excluded.pickup_schedule, return_schedule = excluded.return_schedule, extra_stops = excluded.extra_stops,
    instructions = excluded.instructions, parking_toll = excluded.parking_toll, agreed_amount = excluded.agreed_amount,
    terms = excluded.terms, driver_id = excluded.driver_id, vehicle_id = excluded.vehicle_id, updated_at = now();
  delete from public.trip_passengers where lead_id = l.id;
  for px in select value from jsonb_array_elements(coalesce(p->'passenger_list', '[]')) limit 60 loop
    if coalesce(trim(px->>'name'), '') <> '' then
      insert into public.trip_passengers(lead_id, position, full_name, phone, kind)
      values (l.id, i, left(trim(px->>'name'), 80),
              nullif(right(regexp_replace(coalesce(px->>'phone', ''), '\D', '', 'g'), 10), ''),
              case when px->>'kind' in ('adult','child','senior') then px->>'kind' else 'adult' end);
      i := i + 1;
    end if;
  end loop;
  if l.status = 'assigned' then update public.leads set status = 'contacted' where id = l.id; end if;
  perform public.log_event(l.id, me, 'partner', 'trip_details', 'Partner submitted trip details');
  perform public.app_notify(public.app_lead_customer_user(l.id), 'customer', 'Trip details ready: ' || l.code,
    'Please review the pickup, passengers and car, and confirm.', l.code, 'info');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.partner_start_trip(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id();
begin
  update public.trips set status = 'in_progress', updated_at = now()
   where lead_id = p_lead and partner_id = me and status in ('awaiting_confirmation','confirmed')
     and exists (select 1 from public.leads l where l.id = p_lead and l.assigned_partner = me and l.status = 'contacted');
  if not found then raise exception 'This trip cannot be started.'; end if;
  perform public.log_event(p_lead, me, 'partner', 'trip_started', 'Trip started');
  return jsonb_build_object('ok', true);
end $$;

-- trip completed with the actual kilometres. Wallet partners: the existing completion and true-up (unchanged).
-- Postpaid partners: one charge of actual km x their rate, worked out here and nowhere else.
create or replace function public.partner_complete_trip(p_lead uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); l public.leads; pr public.partners; v_km int; v_start int; v_end int;
  v_rate numeric; v_amount numeric;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into l from public.leads where id = p_lead and assigned_partner = me for update;
  if l.id is null then raise exception 'Trip not found'; end if;
  if l.status not in ('assigned','contacted') or coalesce(l.partner_response, 'accepted') <> 'accepted' then
    raise exception 'This trip cannot be completed.';
  end if;
  v_start := nullif(p->>'odo_start', '')::int; v_end := nullif(p->>'odo_end', '')::int;
  if v_start is not null and v_end is not null then
    if v_end <= v_start then raise exception 'The final odometer reading must be higher than the starting reading.'; end if;
    v_km := v_end - v_start;
    if nullif(p->>'actual_km', '') is not null and (p->>'actual_km')::int <> v_km then
      raise exception 'Actual km (%) does not match the odometer readings (% km).', p->>'actual_km', v_km;
    end if;
  else
    v_km := nullif(p->>'actual_km', '')::int;
  end if;
  if v_km is null or v_km < 1 or v_km > 5000 then raise exception 'Enter the total kilometres driven (1 to 5000).'; end if;
  if coalesce(p->>'odo_photo', '') <> '' and p->>'odo_photo' not like 'p/' || me::text || '/%' then raise exception 'Upload the photo again'; end if;
  select * into pr from public.partners where id = me;

  insert into public.trips(lead_id, partner_id, status) values (l.id, me, 'completed') on conflict (lead_id) do nothing;
  update public.trips set status = 'completed', odo_start = v_start, odo_end = v_end, actual_km = v_km,
         odo_photo = coalesce(p->>'odo_photo', ''), completion_notes = left(coalesce(p->>'notes', ''), 1000),
         completed_at = now(), updated_at = now()
   where lead_id = l.id;

  if pr.billing_mode = 'wallet' then
    perform public.partner_update_trip(l.id, 'completed', v_km, coalesce(p->>'notes', ''));
  else
    update public.leads set status = 'completed', final_km = v_km where id = l.id;
    update public.partners set trips_completed = trips_completed + 1 where id = me;
    update public.followups set done_at = now(), outcome = 'completed'
     where lead_id = l.id and kind in ('partner_contact','partner_report') and done_at is null;
    v_rate := public.app_rate(me);
    v_amount := round(v_km * v_rate, 2);
    insert into public.partner_charges(partner_id, lead_id, km, rate, amount) values (me, l.id, v_km, v_rate, v_amount);
    perform public.log_event(l.id, me, 'partner', 'completed', format('Trip completed · %s km · platform charge ₹%s (%s km × ₹%s)', v_km, v_amount, v_km, v_rate));
    perform public.app_notify(pr.user_id, 'partner', 'Platform charge added: ' || l.code,
      format('%s km × ₹%s/km = ₹%s', v_km, v_rate, v_amount), l.code, 'info');
  end if;
  perform public.app_notify(public.app_lead_customer_user(l.id), 'customer', 'Trip completed: ' || l.code,
    'Thank you for travelling. Please rate your trip.', l.code, 'success');
  return jsonb_build_object('ok', true, 'km', v_km, 'charge', v_amount);
end $$;

create or replace function public.partner_cancel_trip(p_lead uuid, p_reason text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); r jsonb;
begin
  r := public.partner_update_trip(p_lead, 'cancel', null, p_reason);  -- existing path: admin reviews every cancellation
  update public.trips set status = 'cancelled', updated_at = now() where lead_id = p_lead and partner_id = me and status <> 'completed';
  perform public.app_notify(public.app_lead_customer_user(p_lead), 'customer', 'Trip cancelled by the partner',
    'Baste Travels will contact you to help.', (select code from public.leads where id = p_lead), 'warning');
  return r;
end $$;

-- the partner's platform-charge statement (Option B); amounts come only from partner_charges and partner_payments
create or replace function public.partner_statement() returns jsonb
language sql stable security definer set search_path = '' as $$
  with me as (select public.my_partner_id() id),
  c as (select * from public.partner_charges where partner_id = (select id from me)),
  pay as (select * from public.partner_payments where partner_id = (select id from me))
  select jsonb_build_object(
    'billing_mode', (select billing_mode from public.partners where id = (select id from me)),
    'rate_per_km', public.app_rate((select id from me)),
    'completed_km', (select coalesce(sum(km), 0) from c where status = 'due'),
    'charges_total', (select coalesce(sum(amount), 0) from c where status = 'due'),
    'paid_total', (select coalesce(sum(amount), 0) from pay),
    'outstanding', greatest((select coalesce(sum(amount), 0) from c where status = 'due') - (select coalesce(sum(amount), 0) from pay), 0),
    'credit', greatest((select coalesce(sum(amount), 0) from pay) - (select coalesce(sum(amount), 0) from c where status = 'due'), 0),
    'charges', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'code', l.code, 'km', c.km, 'rate', c.rate, 'amount', c.amount,
                       'status', c.status, 'at', c.created_at) order by c.created_at desc), '[]')
                from c join public.leads l on l.id = c.lead_id),
    'payments', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'amount', amount, 'method', method, 'reference', reference,
                        'at', created_at) order by created_at desc), '[]') from pay))
  where (select id from me) is not null
$$;

------------------------------------------------------------------------------------------------
-- 8. Admin (website)
------------------------------------------------------------------------------------------------
create or replace function public.admin_set_partner_billing(p_partner uuid, p_mode text, p_rate numeric) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  if p_mode not in ('wallet','postpaid') then raise exception 'Choose wallet or postpaid'; end if;
  if p_rate is not null and (p_rate <= 0 or p_rate > 50) then raise exception 'Rate must be between ₹0.01 and ₹50 per km'; end if;
  update public.partners set billing_mode = p_mode, rate_per_km = p_rate where id = p_partner;
  if not found then raise exception 'Partner not found'; end if;
  perform public.log_event(null, p_partner, 'admin', 'billing', format('Billing set to %s at %s', p_mode,
    coalesce('₹' || p_rate::text || '/km', 'the default rate')));
end $$;

create or replace function public.admin_record_payment(p_partner uuid, p_amount numeric, p_method text, p_reference text, p_note text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  if p_amount is null or p_amount <= 0 or p_amount > 1000000 then raise exception 'Enter the amount received'; end if;
  insert into public.partner_payments(partner_id, amount, method, reference, note, recorded_by)
  values (p_partner, round(p_amount, 2), p_method, left(trim(coalesce(p_reference, '')), 80), left(coalesce(p_note, ''), 300), auth.uid())
  returning id into v_id;
  perform public.log_event(null, p_partner, 'admin', 'payment', format('Payment received ₹%s (%s %s)', round(p_amount, 2), p_method, coalesce(p_reference, '')));
  perform public.app_notify((select user_id from public.partners where id = p_partner), 'partner', 'Payment recorded',
    format('₹%s received. Thank you.', round(p_amount, 2)), '', 'success');
  return jsonb_build_object('ok', true, 'id', v_id);
exception when unique_violation then
  raise exception 'This payment reference is already recorded for this partner.';
end $$;

create or replace function public.admin_waive_charge(p_charge uuid, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  update public.partner_charges set status = 'waived', note = left(coalesce(p_note, ''), 300) where id = p_charge and status = 'due';
  if not found then raise exception 'Charge not found or already waived'; end if;
end $$;

-- admin_assign: identical for wallet partners; a postpaid partner pays nothing now and must accept first.
do $$
declare d text;
begin
  select pg_get_functiondef('public.admin_assign(uuid,uuid,boolean)'::regprocedure) into d;
  d := replace(d, 'declare l public.leads; s public.app_settings; fee numeric := 0; bal numeric;',
                  'declare l public.leads; s public.app_settings; fee numeric := 0; bal numeric; v_postpaid boolean;');
  d := replace(d, '  if p_charge then',
                  '  v_postpaid := (select billing_mode = ''postpaid'' from public.partners where id = p_partner);' || chr(10) ||
                  '  if p_charge and not v_postpaid then');
  d := replace(d, 'update public.leads set status = ''assigned'', assigned_partner = p_partner, assigned_at = now(), fee_km = l.distance_km, fee_amount = fee where id = l.id;',
                  'update public.leads set status = ''assigned'', assigned_partner = p_partner, assigned_at = now(), fee_km = l.distance_km, fee_amount = fee,' || chr(10) ||
                  '         partner_response = case when v_postpaid then ''pending'' end, partner_responded_at = null where id = l.id;' || chr(10) ||
                  '  perform public.app_notify((select user_id from public.partners where id = p_partner), ''partner'', ''New lead assigned: '' || l.code,' || chr(10) ||
                  '    format(''%s → %s · %s km'', l.pickup, l.dropoff, l.distance_km), l.code, ''info'');' || chr(10) ||
                  '  perform public.app_notify(public.app_lead_customer_user(l.id), ''customer'', ''Travel partner assigned: '' || l.code,' || chr(10) ||
                  '    ''A verified Baste Travels partner has been assigned to your enquiry.'', l.code, ''info'');');
  if d not like '%v_postpaid%partner_response%app_notify%' then raise exception 'admin_assign patch did not apply'; end if;
  execute d;
end $$;

------------------------------------------------------------------------------------------------
-- 9. Who may call what. New functions get EXECUTE for PUBLIC by default; keep only signed-in users,
--    and nobody for the internal helpers.
------------------------------------------------------------------------------------------------
revoke execute on function
  public.app_partner_row_id(), public.app_rate(uuid), public.app_customer_owns(uuid),
  public.app_notify(uuid, text, text, text, text, text), public.app_lead_customer_user(uuid), public.app_stage(uuid)
  from public, anon, authenticated;
-- storage policies run as the signed-in user and need the partner-folder helper
grant execute on function public.app_partner_row_id() to authenticated;

revoke execute on function
  public.app_me(), public.my_notifications(text, int), public.mark_notifications_read(uuid[]),
  public.register_device(text, text, text), public.unregister_device(text),
  public.customer_create_enquiry(jsonb), public.customer_cancel_enquiry(uuid, text), public.app_customer_trips(),
  public.customer_ack_trip(uuid), public.customer_review_trip(uuid, jsonb), public.customer_places(),
  public.customer_save_place(jsonb), public.customer_delete_place(uuid), public.app_apply_partner(jsonb),
  public.partner_update_profile(jsonb), public.partner_add_document(text, text, text), public.partner_profile(),
  public.partner_save_vehicle(jsonb), public.partner_save_driver(jsonb), public.partner_remove_driver(uuid),
  public.partner_leads(), public.partner_respond_assignment(uuid, boolean, text), public.partner_save_trip(uuid, jsonb),
  public.partner_start_trip(uuid), public.partner_complete_trip(uuid, jsonb), public.partner_cancel_trip(uuid, text),
  public.partner_statement(), public.admin_set_partner_billing(uuid, text, numeric),
  public.admin_record_payment(uuid, numeric, text, text, text), public.admin_waive_charge(uuid, text)
  from public, anon;
grant execute on function
  public.app_me(), public.my_notifications(text, int), public.mark_notifications_read(uuid[]),
  public.register_device(text, text, text), public.unregister_device(text),
  public.customer_create_enquiry(jsonb), public.customer_cancel_enquiry(uuid, text), public.app_customer_trips(),
  public.customer_ack_trip(uuid), public.customer_review_trip(uuid, jsonb), public.customer_places(),
  public.customer_save_place(jsonb), public.customer_delete_place(uuid), public.app_apply_partner(jsonb),
  public.partner_update_profile(jsonb), public.partner_add_document(text, text, text), public.partner_profile(),
  public.partner_save_vehicle(jsonb), public.partner_save_driver(jsonb), public.partner_remove_driver(uuid),
  public.partner_leads(), public.partner_respond_assignment(uuid, boolean, text), public.partner_save_trip(uuid, jsonb),
  public.partner_start_trip(uuid), public.partner_complete_trip(uuid, jsonb), public.partner_cancel_trip(uuid, text),
  public.partner_statement(), public.admin_set_partner_billing(uuid, text, numeric),
  public.admin_record_payment(uuid, numeric, text, text, text), public.admin_waive_charge(uuid, text)
  to authenticated;

------------------------------------------------------------------------------------------------
-- 10. Private file storage: partner documents and odometer photos (folder = partner id),
--    review photos (folder = customer id). Files are never public.
------------------------------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('app-private', 'app-private', false, 8388608, array['image/jpeg','image/png','image/webp','application/pdf'])
on conflict (id) do nothing;

drop policy if exists app_private_partner_write on storage.objects;
create policy app_private_partner_write on storage.objects for insert to authenticated
  with check (bucket_id = 'app-private' and (storage.foldername(name))[1] = 'p'
              and (storage.foldername(name))[2] = (select public.app_partner_row_id())::text);
drop policy if exists app_private_customer_write on storage.objects;
create policy app_private_customer_write on storage.objects for insert to authenticated
  with check (bucket_id = 'app-private' and (storage.foldername(name))[1] = 'c'
              and (storage.foldername(name))[2] = (select public.my_customer_id())::text);
drop policy if exists app_private_read on storage.objects;
create policy app_private_read on storage.objects for select to authenticated
  using (bucket_id = 'app-private' and (
    (select public.is_admin())
    or ((storage.foldername(name))[1] = 'p' and (storage.foldername(name))[2] = (select public.app_partner_row_id())::text)
    or ((storage.foldername(name))[1] = 'c' and (storage.foldername(name))[2] = (select public.my_customer_id())::text)));
