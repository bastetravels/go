
-- Column-level lockdown (a table-level UPDATE grant would cover every column).
revoke update on public.partners from authenticated, anon;
grant update (business_name, owner_name, whatsapp, email, city, base_area, service_areas, vehicle_types,
              fleet_size, status, admin_notes) on public.partners to authenticated;
revoke update on public.leads from authenticated, anon;
grant update (name, email, trip_type, pickup, dropoff, travel_date, travel_time, vehicle, passengers, distance_km,
              est_fare, message, status, flagged, flag_reason, admin_notes) on public.leads to authenticated;
revoke insert, delete on public.leads, public.lead_offers, public.wallet_ledger, public.lead_events, public.topup_orders from authenticated, anon;
revoke all on all tables in schema public from anon;

-- ── helpers ─────────────────────────────────────────────────────────
create or replace function public.log_event(p_lead uuid, p_partner uuid, p_actor text, p_kind text, p_msg text, p_data jsonb default '{}')
returns void language sql security definer set search_path = '' as $$
  insert into public.lead_events(lead_id, partner_id, actor, kind, message, data) values (p_lead, p_partner, p_actor, p_kind, left(p_msg, 500), p_data)
$$;

create or replace function public.mask_phone(p text) returns text language sql immutable set search_path = '' as $$
  select case when p is null or length(p) < 6 then '' else left(p, 2) || '******' || right(p, 2) end
$$;

-- The only place a wallet balance changes. Locks the partner row.
create or replace function public.wallet_post(p_partner uuid, p_amount numeric, p_kind text, p_lead uuid, p_ref text, p_note text, p_by uuid)
returns numeric language plpgsql security definer set search_path = '' as $$
declare bal numeric;
begin
  update public.partners set wallet_balance = wallet_balance + p_amount where id = p_partner returning wallet_balance into bal;
  if bal is null then raise exception 'partner not found'; end if;
  insert into public.wallet_ledger(partner_id, amount, balance_after, kind, lead_id, reference, note, created_by)
  values (p_partner, p_amount, bal, p_kind, p_lead, coalesce(p_ref, ''), coalesce(p_note, ''), p_by);
  return bal;
end $$;

create or replace function public.lead_fee(p_km int) returns numeric language sql stable security definer set search_path = '' as $$
  select greatest(s.min_lead_fee, round(p_km * s.partner_fee_per_km, 2)) from public.app_settings s where s.id = 1
$$;

-- ── offering a lead to partners ─────────────────────────────────────
-- p_partners null = every approved partner who has the vehicle type and enough balance.
create or replace function public.offer_lead_internal(p_lead uuid, p_partners uuid[], p_actor text)
returns int language plpgsql security definer set search_path = '' as $$
declare l public.leads; s public.app_settings; fee numeric; n int := 0;
begin
  select * into l from public.leads where id = p_lead for update;
  if l.id is null then raise exception 'lead not found'; end if;
  if l.status not in ('new','offered','unassigned') then raise exception 'lead is %', l.status; end if;
  if l.distance_km is null then raise exception 'set the trip distance (km) before offering'; end if;
  select * into s from public.app_settings where id = 1;
  fee := public.lead_fee(l.distance_km);
  insert into public.lead_offers(lead_id, partner_id, fee_amount, expires_at)
  select l.id, p.id, fee, now() + make_interval(mins => s.offer_minutes)
  from public.partners p
  where p.status = 'approved'
    and (p_partners is null or p.id = any(p_partners))
    and (l.vehicle = 'any' or l.vehicle = any(p.vehicle_types) or cardinality(p.vehicle_types) = 0)
    and (p_partners is not null or p.wallet_balance >= fee)
  on conflict (lead_id, partner_id) do update
    set status = 'offered', fee_amount = excluded.fee_amount, offered_at = now(), expires_at = excluded.expires_at, responded_at = null
    where public.lead_offers.status in ('expired','declined','withdrawn');
  get diagnostics n = row_count;
  if n > 0 then
    update public.leads set status = 'offered', fee_km = l.distance_km where id = l.id;
    perform public.log_event(l.id, null, p_actor, 'offered', format('Offered to %s partner(s) at ₹%s lead fee', n, fee), jsonb_build_object('fee', fee, 'partners', n));
  elsif p_actor = 'system' then
    update public.leads set status = 'unassigned' where id = l.id and status in ('new','offered');
    insert into public.followups(lead_id, audience, kind, note) values (l.id, 'admin', 'unassigned_lead', 'No eligible partner (vehicle type or wallet balance).')
      on conflict do nothing;
    perform public.log_event(l.id, null, 'system', 'no_partner', 'No eligible partner to offer this lead to');
  end if;
  return n;
end $$;

create or replace function public.admin_offer_lead(p_lead uuid, p_partners uuid[] default null)
returns int language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  return public.offer_lead_internal(p_lead, p_partners, 'admin');
end $$;

-- ── website: submit a lead (anonymous) ──────────────────────────────
create or replace function public.submit_lead(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s public.app_settings; v_code text; v_phone text; v_id uuid; dup public.leads; recent int; v_km int; v_vehicle text; v_date date;
begin
  if coalesce(p->>'website', '') <> '' then return jsonb_build_object('ok', true); end if;      -- honeypot
  v_phone := right(regexp_replace(coalesce(p->>'phone', ''), '\D', '', 'g'), 10);
  if v_phone !~ '^[6-9][0-9]{9}$' then raise exception 'Please enter a valid 10-digit mobile number'; end if;
  select * into s from public.app_settings where id = 1;
  select count(*) into recent from public.leads where phone = v_phone and created_at > now() - interval '1 hour';
  if recent >= s.max_leads_per_phone_hour then raise exception 'Too many requests. Please call or WhatsApp us.'; end if;
  -- the same trip sent twice in 30 minutes is one lead
  select * into dup from public.leads where phone = v_phone and created_at > now() - interval '30 minutes'
    and lower(pickup) = lower(left(coalesce(p->>'pickup', ''), 200)) and lower(dropoff) = lower(left(coalesce(p->>'dropoff', ''), 200))
    order by created_at desc limit 1;
  if dup.id is not null then return jsonb_build_object('ok', true, 'code', dup.code, 'duplicate', true); end if;

  v_code := upper(coalesce(p->>'code', ''));
  if v_code !~ '^BT[A-Z0-9]{6}$' or exists (select 1 from public.leads where code = v_code) then
    v_code := 'BT' || upper(substr(md5(gen_random_uuid()::text), 1, 6));
  end if;
  v_km := nullif(regexp_replace(coalesce(p->>'distance_km', ''), '\D', '', 'g'), '')::int;
  if v_km is not null and (v_km < 1 or v_km > 5000) then v_km := null; end if;
  v_vehicle := case when p->>'vehicle' in ('5','7','tempo') then p->>'vehicle' else 'any' end;
  begin v_date := nullif(p->>'travel_date', '')::date; exception when others then v_date := null; end;

  insert into public.leads(code, name, phone, email, trip_type, pickup, dropoff, travel_date, travel_time, vehicle, passengers,
                           distance_km, est_fare, message, source_page, source_form, utm)
  values (v_code, left(coalesce(p->>'name', ''), 80), v_phone, left(coalesce(p->>'email', ''), 120), left(coalesce(p->>'trip_type', ''), 60),
          left(coalesce(p->>'pickup', ''), 200), left(coalesce(p->>'dropoff', ''), 200), v_date, left(coalesce(p->>'travel_time', ''), 30),
          v_vehicle, nullif(regexp_replace(coalesce(p->>'passengers', ''), '\D', '', 'g'), '')::int, v_km,
          nullif(p->>'est_fare', '')::numeric, left(coalesce(p->>'message', ''), 1000), left(coalesce(p->>'source_page', ''), 200),
          left(coalesce(p->>'source_form', ''), 60), coalesce(p->'utm', '{}'::jsonb))
  returning id into v_id;
  perform public.log_event(v_id, null, 'customer', 'created', format('New request: %s → %s', coalesce(p->>'pickup', '?'), coalesce(p->>'dropoff', '?')));
  insert into public.followups(lead_id, audience, kind, due_at, note) values (v_id, 'admin', 'new_lead', now(), 'Check the request and confirm the trip with the customer.');
  if s.auto_offer and v_km is not null then
    begin perform public.offer_lead_internal(v_id, null, 'system'); exception when others then null; end;
  end if;
  return jsonb_build_object('ok', true, 'code', v_code);
end $$;

-- ── website: partner application (anonymous) ────────────────────────
create or replace function public.submit_partner_application(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_phone text; v_id uuid; v_types text[];
begin
  if coalesce(p->>'website', '') <> '' then return jsonb_build_object('ok', true); end if;
  v_phone := right(regexp_replace(coalesce(p->>'phone', ''), '\D', '', 'g'), 10);
  if v_phone !~ '^[6-9][0-9]{9}$' then raise exception 'Please enter a valid 10-digit mobile number'; end if;
  if coalesce(trim(p->>'owner_name'), '') = '' then raise exception 'Please enter your name'; end if;
  if exists (select 1 from public.partners where phone = v_phone) then
    return jsonb_build_object('ok', true, 'existing', true);
  end if;
  select coalesce(array_agg(x), '{}') into v_types from jsonb_array_elements_text(coalesce(p->'vehicle_types', '[]')) x where x in ('5','7','tempo');
  insert into public.partners(owner_name, business_name, phone, whatsapp, email, city, base_area, vehicle_types, fleet_size, admin_notes)
  values (left(p->>'owner_name', 80), left(coalesce(p->>'business_name', ''), 120), v_phone, v_phone, left(coalesce(p->>'email', ''), 120),
          left(coalesce(nullif(p->>'city', ''), 'Pune'), 60), left(coalesce(p->>'base_area', ''), 80), v_types,
          greatest(1, least(500, coalesce(nullif(regexp_replace(coalesce(p->>'fleet_size', ''), '\D', '', 'g'), '')::int, 1))),
          left(coalesce(p->>'message', ''), 500))
  returning id into v_id;
  insert into public.followups(partner_id, audience, kind, note) values (v_id, 'admin', 'new_partner', 'New partner application: verify documents and approve.');
  return jsonb_build_object('ok', true);
end $$;

-- ── partner: see open offers (customer details hidden) ──────────────
create or replace function public.partner_offers()
returns table(offer_id uuid, lead_code text, trip_type text, pickup text, dropoff text, travel_date date, travel_time text,
              vehicle text, passengers int, distance_km int, est_fare numeric, fee_amount numeric, expires_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select o.id, l.code, l.trip_type, l.pickup, l.dropoff, l.travel_date, l.travel_time, l.vehicle, l.passengers, l.distance_km,
         l.est_fare, o.fee_amount, o.expires_at
  from public.lead_offers o join public.leads l on l.id = o.lead_id
  where o.partner_id = public.my_partner_id() and o.status = 'offered' and o.expires_at > now() and l.status = 'offered'
  order by o.offered_at desc
$$;

-- ── partner: accept (pays the lead fee, then sees the customer) ─────
create or replace function public.accept_offer(p_offer uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); o public.lead_offers; l public.leads; pr public.partners; s public.app_settings; bal numeric; due timestamptz;
begin
  if me is null then raise exception 'Partner account not active'; end if;
  select * into o from public.lead_offers where id = p_offer and partner_id = me;
  if o.id is null then raise exception 'Offer not found'; end if;
  select * into l from public.leads where id = o.lead_id for update;          -- one winner per lead
  select * into pr from public.partners where id = me for update;
  if pr.status <> 'approved' then raise exception 'Your account is not active. Please contact Baste Travels.'; end if;
  if o.status <> 'offered' or o.expires_at <= now() or l.status <> 'offered' then
    raise exception 'Sorry, this trip is no longer available.';
  end if;
  if pr.wallet_balance < o.fee_amount then
    raise exception 'Wallet balance ₹% is less than the lead fee ₹%. Please top up.', pr.wallet_balance, o.fee_amount;
  end if;
  bal := public.wallet_post(me, -o.fee_amount, 'lead_fee', l.id, l.code, format('Lead fee %s km', l.fee_km), auth.uid());
  update public.lead_offers set status = 'accepted', responded_at = now() where id = o.id;
  update public.lead_offers set status = 'withdrawn', responded_at = now() where lead_id = l.id and id <> o.id and status = 'offered';
  update public.leads set status = 'assigned', assigned_partner = me, assigned_at = now(), fee_amount = o.fee_amount where id = l.id;
  select * into s from public.app_settings where id = 1;
  update public.followups set done_at = now(), outcome = 'assigned' where lead_id = l.id and kind in ('unassigned_lead') and done_at is null;
  insert into public.followups(lead_id, partner_id, audience, kind, due_at, note)
  values (l.id, me, 'partner', 'partner_contact', now() + make_interval(mins => s.contact_confirm_minutes), 'Partner must call the customer and mark "Contacted".');
  due := coalesce(l.travel_date::timestamptz + interval '20 hours', now()) + make_interval(hours => s.customer_check_hours);
  insert into public.followups(lead_id, partner_id, audience, kind, due_at, note)
  values (l.id, me, 'customer', 'customer_check', greatest(due, now() + interval '2 hours'), 'Ask the customer: did the trip happen, how was it?');
  perform public.log_event(l.id, me, 'partner', 'accepted', format('%s accepted · ₹%s lead fee · wallet ₹%s', coalesce(nullif(pr.business_name, ''), pr.owner_name), o.fee_amount, bal));
  if bal < s.low_balance_alert then
    insert into public.followups(partner_id, audience, kind, note) values (me, 'partner', 'low_balance', format('Wallet ₹%s after this lead.', bal));
  end if;
  return jsonb_build_object('lead_code', l.code, 'name', l.name, 'phone', l.phone, 'pickup', l.pickup, 'dropoff', l.dropoff,
                            'travel_date', l.travel_date, 'travel_time', l.travel_time, 'balance', bal);
end $$;

create or replace function public.decline_offer(p_offer uuid, p_reason text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); lid uuid;
begin
  update public.lead_offers set status = 'declined', responded_at = now(), note = left(coalesce(p_reason, ''), 200)
  where id = p_offer and partner_id = me and status = 'offered' returning lead_id into lid;
  if lid is not null then perform public.log_event(lid, me, 'partner', 'declined', 'Partner declined: ' || coalesce(nullif(p_reason, ''), 'no reason')); end if;
end $$;

-- ── partner: my trips (full customer details) ───────────────────────
create or replace function public.partner_trips()
returns table(lead_id uuid, lead_code text, status text, name text, phone text, trip_type text, pickup text, dropoff text,
              travel_date date, travel_time text, vehicle text, passengers int, distance_km int, fee_amount numeric,
              final_km int, message text, assigned_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select l.id, l.code, l.status, l.name, l.phone, l.trip_type, l.pickup, l.dropoff, l.travel_date, l.travel_time, l.vehicle,
         l.passengers, l.fee_km, l.fee_amount, l.final_km, l.message, l.assigned_at
  from public.leads l where l.assigned_partner = public.my_partner_id()
  order by l.assigned_at desc nulls last limit 200
$$;

-- ── partner: update a trip ──────────────────────────────────────────
create or replace function public.partner_update_trip(p_lead uuid, p_action text, p_final_km int default null, p_note text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare me uuid := public.my_partner_id(); l public.leads; s public.app_settings; diff numeric; bal numeric;
begin
  select * into l from public.leads where id = p_lead and assigned_partner = me for update;
  if l.id is null then raise exception 'Trip not found'; end if;
  select * into s from public.app_settings where id = 1;
  if p_action = 'contacted' then
    if l.status <> 'assigned' then return jsonb_build_object('ok', true); end if;
    update public.leads set status = 'contacted' where id = l.id;
    update public.followups set done_at = now(), outcome = 'contacted' where lead_id = l.id and kind = 'partner_contact' and done_at is null;
    perform public.log_event(l.id, me, 'partner', 'contacted', 'Partner contacted the customer');
  elsif p_action = 'completed' then
    if l.status not in ('assigned','contacted') then raise exception 'Trip is %', l.status; end if;
    if p_final_km is null or p_final_km < 1 or p_final_km > 5000 then raise exception 'Enter the total kilometres driven'; end if;
    update public.leads set status = 'completed', final_km = p_final_km where id = l.id;
    update public.partners set trips_completed = trips_completed + 1 where id = me;
    update public.followups set done_at = now(), outcome = 'completed' where lead_id = l.id and kind in ('partner_contact','partner_report') and done_at is null;
    if s.true_up and p_final_km <> coalesce(l.fee_km, p_final_km) then
      diff := public.lead_fee(p_final_km) - coalesce(l.fee_amount, 0);
      if diff <> 0 then
        bal := public.wallet_post(me, -diff, 'true_up', l.id, l.code, format('Actual %s km vs %s km charged', p_final_km, l.fee_km), auth.uid());
      end if;
    end if;
    perform public.log_event(l.id, me, 'partner', 'completed', format('Trip completed · %s km%s', p_final_km,
      case when diff is not null and diff <> 0 then format(' · fee adjusted ₹%s', -diff) else '' end));
  elsif p_action = 'cancel' then
    if l.status not in ('assigned','contacted') then raise exception 'Trip is %', l.status; end if;
    update public.leads set status = 'cancel_requested' where id = l.id;
    update public.followups set done_at = now(), outcome = 'cancel_requested' where lead_id = l.id and kind = 'partner_contact' and done_at is null;
    update public.followups set due_at = now() where lead_id = l.id and kind = 'customer_check' and done_at is null;
    insert into public.followups(lead_id, partner_id, audience, kind, note)
    values (l.id, me, 'admin', 'cancel_review', 'Partner reports cancellation: ' || coalesce(nullif(p_note, ''), '-') || '. Confirm with the customer before any refund.')
    on conflict do nothing;
    perform public.log_event(l.id, me, 'partner', 'cancel_requested', 'Partner reports the customer cancelled: ' || coalesce(nullif(p_note, ''), '-'));
  else
    raise exception 'Unknown action';
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ── customer: confirm the trip from the feedback link ───────────────
create or replace function public.trip_lookup(p_code text, p_phone_last4 text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('code', l.code, 'pickup', l.pickup, 'dropoff', l.dropoff, 'travel_date', l.travel_date,
                            'status', l.status, 'answered', l.customer_trip_done is not null)
  from public.leads l where l.code = upper(p_code) and right(l.phone, 4) = p_phone_last4
$$;

create or replace function public.customer_feedback(p_code text, p_phone_last4 text, p_trip_done text, p_rating int, p_comment text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare l public.leads;
begin
  select * into l from public.leads where code = upper(p_code) and right(phone, 4) = p_phone_last4 for update;
  if l.id is null then raise exception 'Booking not found. Check the code and the last 4 digits of your number.'; end if;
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

-- ── admin money actions ─────────────────────────────────────────────
create or replace function public.admin_wallet_adjust(p_partner uuid, p_amount numeric, p_kind text, p_reference text, p_note text)
returns numeric language plpgsql security definer set search_path = '' as $$
declare bal numeric;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  if p_kind not in ('topup','refund','adjustment','bonus') then raise exception 'bad kind'; end if;
  if p_amount = 0 then raise exception 'amount is zero'; end if;
  bal := public.wallet_post(p_partner, p_amount, p_kind, null, p_reference, p_note, auth.uid());
  perform public.log_event(null, p_partner, 'admin', 'wallet', format('Wallet %s ₹%s (%s) → ₹%s', p_kind, p_amount, coalesce(nullif(p_note, ''), '-'), bal));
  return bal;
end $$;

-- Assign by hand (phone booking, or a partner who called in). Charges the fee unless p_charge is false.
create or replace function public.admin_assign(p_lead uuid, p_partner uuid, p_charge boolean default true)
returns void language plpgsql security definer set search_path = '' as $$
declare l public.leads; s public.app_settings; fee numeric := 0; bal numeric;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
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

-- Close a cancellation: refund the fee only when the customer confirmed it really did not happen.
create or replace function public.admin_resolve_cancel(p_lead uuid, p_refund boolean, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
declare l public.leads;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  select * into l from public.leads where id = p_lead for update;
  if l.status <> 'cancel_requested' then raise exception 'lead is %', l.status; end if;
  if p_refund and coalesce(l.fee_amount, 0) > 0 then
    perform public.wallet_post(l.assigned_partner, l.fee_amount, 'refund', l.id, l.code, 'Customer cancelled: ' || coalesce(p_note, ''), auth.uid());
  end if;
  update public.leads set status = 'cancelled' where id = l.id;
  update public.followups set done_at = now(), done_by = auth.uid(), outcome = case when p_refund then 'refunded' else 'no_refund' end
    where lead_id = l.id and kind = 'cancel_review' and done_at is null;
  perform public.log_event(l.id, l.assigned_partner, 'admin', 'cancelled', format('Cancellation resolved · %s', case when p_refund then format('₹%s refunded', l.fee_amount) else 'no refund' end));
end $$;

-- Follow-up done (admin): records the outcome; customer answers taken on a call count like the feedback link.
create or replace function public.admin_close_followup(p_id uuid, p_outcome text, p_note text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare f public.followups;
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  select * into f from public.followups where id = p_id for update;
  if f.id is null or f.done_at is not null then return; end if;
  if p_outcome = 'no_answer' and f.attempts < 3 then
    update public.followups set attempts = attempts + 1, due_at = now() + interval '4 hours', note = note || ' · no answer' where id = f.id;
  else
    update public.followups set done_at = now(), done_by = auth.uid(), outcome = left(p_outcome, 40), note = note || case when p_note <> '' then ' · ' || p_note else '' end where id = f.id;
  end if;
  if f.lead_id is not null then
    perform public.log_event(f.lead_id, f.partner_id, 'admin', 'followup', format('Follow-up %s: %s%s', f.kind, p_outcome, case when p_note <> '' then ' · ' || p_note else '' end));
  end if;
end $$;

-- ── timers: expire offers, chase partners (pg_cron every 5 minutes) ─
create or replace function public.run_timers()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare expired int; stale int;
begin
  update public.lead_offers set status = 'expired', responded_at = now() where status = 'offered' and expires_at <= now();
  get diagnostics expired = row_count;
  with gone as (
    update public.leads l set status = 'unassigned'
    where l.status = 'offered' and not exists (select 1 from public.lead_offers o where o.lead_id = l.id and o.status = 'offered')
    returning l.id
  ), ev as (
    insert into public.lead_events(lead_id, actor, kind, message) select id, 'system', 'unassigned', 'No partner accepted in time' from gone
  )
  insert into public.followups(lead_id, audience, kind, note)
  select id, 'admin', 'unassigned_lead', 'No partner accepted in time: offer again, assign by hand, or call the customer.' from gone
  on conflict do nothing;
  get diagnostics stale = row_count;
  return jsonb_build_object('expired_offers', expired, 'unassigned', stale);
end $$;

-- ── dashboards ──────────────────────────────────────────────────────
create or replace function public.admin_stats()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare r jsonb; d0 timestamptz := date_trunc('day', now() at time zone 'Asia/Kolkata') at time zone 'Asia/Kolkata';
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  select jsonb_build_object(
    'leads_today', (select count(*) from public.leads where created_at >= d0),
    'leads_7d', (select count(*) from public.leads where created_at >= now() - interval '7 days'),
    'leads_30d', (select count(*) from public.leads where created_at >= now() - interval '30 days'),
    'assigned_30d', (select count(*) from public.leads where assigned_at >= now() - interval '30 days'),
    'completed_30d', (select count(*) from public.leads where status = 'completed' and updated_at >= now() - interval '30 days'),
    'open_unassigned', (select count(*) from public.leads where status in ('new','offered','unassigned')),
    'flagged', (select count(*) from public.leads where flagged),
    'fees_today', (select coalesce(-sum(amount), 0) from public.wallet_ledger where kind in ('lead_fee','true_up') and created_at >= d0),
    'fees_30d', (select coalesce(-sum(amount), 0) from public.wallet_ledger where kind in ('lead_fee','true_up','refund') and created_at >= now() - interval '30 days'),
    'topups_30d', (select coalesce(sum(amount), 0) from public.wallet_ledger where kind = 'topup' and created_at >= now() - interval '30 days'),
    'partners_approved', (select count(*) from public.partners where status = 'approved'),
    'partners_pending', (select count(*) from public.partners where status = 'pending'),
    'wallets_total', (select coalesce(sum(wallet_balance), 0) from public.partners where status = 'approved'),
    'followups_due', (select count(*) from public.followups where done_at is null and due_at <= now()),
    'by_source', (select coalesce(jsonb_agg(x), '[]') from (select coalesce(nullif(source_page, ''), '(direct)') src, count(*) n
                   from public.leads where created_at >= now() - interval '30 days' group by 1 order by 2 desc limit 12) x),
    'by_day', (select coalesce(jsonb_agg(x order by x.d), '[]') from (select (created_at at time zone 'Asia/Kolkata')::date d, count(*) n
                from public.leads where created_at >= now() - interval '14 days' group by 1) x)
  ) into r;
  return r;
end $$;

create or replace function public.partner_me()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', p.id, 'code', p.code, 'business_name', p.business_name, 'owner_name', p.owner_name, 'phone', p.phone,
    'status', p.status, 'wallet_balance', p.wallet_balance, 'trips_completed', p.trips_completed,
    'rating', case when p.rating_count > 0 then round(p.rating_sum::numeric / p.rating_count, 1) end,
    'fee_per_km', (select partner_fee_per_km from public.app_settings where id = 1),
    'open_offers', (select count(*) from public.lead_offers o join public.leads l on l.id = o.lead_id
                    where o.partner_id = p.id and o.status = 'offered' and o.expires_at > now() and l.status = 'offered'))
  from public.partners p where p.user_id = auth.uid()
$$;

-- grants: only these entry points are callable
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function public.submit_lead(jsonb), public.submit_partner_application(jsonb),
                          public.trip_lookup(text, text), public.customer_feedback(text, text, text, int, text) to anon, authenticated;
grant execute on function public.is_admin(), public.my_partner_id(), public.partner_offers(), public.accept_offer(uuid),
  public.decline_offer(uuid, text), public.partner_trips(), public.partner_update_trip(uuid, text, int, text), public.partner_me(),
  public.admin_offer_lead(uuid, uuid[]), public.admin_wallet_adjust(uuid, numeric, text, text, text), public.admin_assign(uuid, uuid, boolean),
  public.admin_resolve_cancel(uuid, boolean, text), public.admin_close_followup(uuid, text, text), public.admin_stats(),
  public.mask_phone(text) to authenticated;;
