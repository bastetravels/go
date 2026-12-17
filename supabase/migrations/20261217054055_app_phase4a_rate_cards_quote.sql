-- App phase 4a (owner approved 17 Dec 2026): partner rate cards + instant fare estimate.
-- Additive only. No money moves here: the estimate is a range shown to the customer before they send an enquiry.

-- 1. Settings for the estimate (admin-editable, never hard-coded in the app)
alter table public.app_settings
  add column if not exists est_min_partners int not null default 3 check (est_min_partners between 1 and 50),
  add column if not exists default_rate_5 numeric(8,2) not null default 13 check (default_rate_5 > 0),
  add column if not exists default_rate_7 numeric(8,2) not null default 18 check (default_rate_7 > 0),
  add column if not exists default_rate_tempo numeric(8,2) not null default 26 check (default_rate_tempo > 0),
  add column if not exists default_min_km_day int not null default 300 check (default_min_km_day between 0 and 1000),
  add column if not exists default_driver_allowance numeric(8,2) not null default 300 check (default_driver_allowance >= 0);

-- 2. Partner rate cards: one row per partner and car type
create table if not exists public.partner_rate_cards (
  partner_id uuid not null references public.partners(id) on delete cascade,
  vehicle text not null check (vehicle in ('5','7','tempo')),
  rate_per_km numeric(8,2) not null check (rate_per_km between 5 and 150),
  min_km_per_day int not null default 0 check (min_km_per_day between 0 and 1000),
  driver_allowance numeric(8,2) not null default 0 check (driver_allowance between 0 and 5000),
  updated_at timestamptz not null default now(),
  primary key (partner_id, vehicle)
);
create index if not exists partner_rate_cards_vehicle_idx on public.partner_rate_cards (vehicle);
alter table public.partner_rate_cards enable row level security;
-- no table policies: read and written only through the functions below
drop policy if exists admin_read on public.partner_rate_cards;
create policy admin_read on public.partner_rate_cards for select to authenticated using (public.is_admin());

-- 3. Partner: read and save own rate cards
create or replace function public.partner_rate_cards()
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('vehicle', r.vehicle, 'rate_per_km', r.rate_per_km,
           'min_km_per_day', r.min_km_per_day, 'driver_allowance', r.driver_allowance, 'updated_at', r.updated_at)
         order by r.vehicle), '[]'::jsonb)
  from public.partner_rate_cards r where r.partner_id = public.my_partner_id()
$$;

create or replace function public.partner_save_rate_card(p jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_partner uuid := public.my_partner_id(); v_vehicle text := p->>'vehicle';
  v_rate numeric; v_min int; v_allow numeric;
begin
  if v_partner is null then raise exception 'Partner account not active.'; end if;
  if v_vehicle not in ('5','7','tempo') then raise exception 'Choose a car type.'; end if;
  begin
    v_rate := nullif(p->>'rate_per_km','')::numeric;
    v_min := coalesce(nullif(p->>'min_km_per_day','')::int, 0);
    v_allow := coalesce(nullif(p->>'driver_allowance','')::numeric, 0);
  exception when others then raise exception 'Please enter numbers only.'; end;
  if v_rate is null or v_rate < 5 or v_rate > 150 then raise exception 'Rate per km must be between 5 and 150.'; end if;
  if v_min < 0 or v_min > 1000 then raise exception 'Minimum km per day must be between 0 and 1000.'; end if;
  if v_allow < 0 or v_allow > 5000 then raise exception 'Driver allowance must be between 0 and 5000.'; end if;
  if coalesce((p->>'remove')::boolean, false) then
    delete from public.partner_rate_cards where partner_id = v_partner and vehicle = v_vehicle;
    return jsonb_build_object('ok', true, 'removed', true);
  end if;
  insert into public.partner_rate_cards(partner_id, vehicle, rate_per_km, min_km_per_day, driver_allowance, updated_at)
  values (v_partner, v_vehicle, round(v_rate, 2), v_min, round(v_allow, 2), now())
  on conflict (partner_id, vehicle) do update set rate_per_km = excluded.rate_per_km,
    min_km_per_day = excluded.min_km_per_day, driver_allowance = excluded.driver_allowance, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- 4. Instant estimate (guests too): a fare range from active partners' rate cards on this route,
--    or from the admin's default rates when fewer than est_min_partners partners have a card.
--    Returns numbers only, never partner names or contacts.
create or replace function public.app_quote_trip(p jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s public.app_settings; v_km int; v_days int; v_vehicle text; v_pickup text; v_drop text;
  v_low numeric; v_high numeric; v_n int; v_rate numeric;
begin
  select * into s from public.app_settings where id = 1;
  begin v_km := nullif(p->>'km','')::int; exception when others then v_km := null; end;
  if v_km is null or v_km < 1 or v_km > 5000 then return jsonb_build_object('ok', false, 'reason', 'km'); end if;
  begin v_days := greatest(1, least(60, coalesce(nullif(p->>'days','')::int, 1))); exception when others then v_days := 1; end;
  v_vehicle := case when p->>'vehicle' in ('5','7','tempo') then p->>'vehicle' else '5' end;
  v_pickup := left(coalesce(p->>'pickup',''), 200);
  v_drop := left(coalesce(p->>'dropoff',''), 200);

  -- fare per partner = max(km, min km per day x days) x rate + allowance x days
  select count(*), min(f), max(f) into v_n, v_low, v_high from (
    select greatest(v_km, r.min_km_per_day * v_days) * r.rate_per_km + r.driver_allowance * v_days as f
    from public.partner_rate_cards r join public.partners pa on pa.id = r.partner_id
    where r.vehicle = v_vehicle and pa.status = 'approved'
      and (cardinality(pa.vehicle_types) = 0 or v_vehicle = any(pa.vehicle_types))
      and (cardinality(pa.service_areas) = 0 or exists (
            select 1 from unnest(pa.service_areas) a
            where length(trim(a)) > 1 and (v_pickup ilike '%' || trim(a) || '%' or v_drop ilike '%' || trim(a) || '%')))
  ) x;

  if v_n >= s.est_min_partners then
    return jsonb_build_object('ok', true, 'source', 'partners', 'partners', v_n, 'km', v_km, 'days', v_days,
      'low', (round(v_low / 50) * 50)::int, 'high', (round(v_high / 50) * 50)::int,
      'extras', 'Tolls, parking and state permits extra');
  end if;
  v_rate := case v_vehicle when '7' then s.default_rate_7 when 'tempo' then s.default_rate_tempo else s.default_rate_5 end;
  v_low := greatest(v_km, s.default_min_km_day * v_days) * v_rate + s.default_driver_allowance * case when v_days > 1 then v_days else 0 end;
  return jsonb_build_object('ok', true, 'source', 'standard', 'partners', v_n, 'km', v_km, 'days', v_days,
    'low', (round(v_low / 50) * 50)::int, 'high', (round(v_low * 1.1 / 50) * 50)::int,
    'km_billed', greatest(v_km, s.default_min_km_day * v_days), 'rate', v_rate,
    'extras', 'Tolls, parking and state permits extra');
end $$;

-- 5. Admin: estimate settings (separate from the other settings function)
create or replace function public.admin_update_quote_settings(p jsonb)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not allowed'; end if;
  update public.app_settings set
    est_min_partners = coalesce(nullif(p->>'est_min_partners','')::int, est_min_partners),
    default_rate_5 = coalesce(nullif(p->>'default_rate_5','')::numeric, default_rate_5),
    default_rate_7 = coalesce(nullif(p->>'default_rate_7','')::numeric, default_rate_7),
    default_rate_tempo = coalesce(nullif(p->>'default_rate_tempo','')::numeric, default_rate_tempo),
    default_min_km_day = coalesce(nullif(p->>'default_min_km_day','')::int, default_min_km_day),
    default_driver_allowance = coalesce(nullif(p->>'default_driver_allowance','')::numeric, default_driver_allowance)
  where id = 1;
  perform public.log_event(null, null, 'admin', 'settings', 'Estimate settings changed: ' || left(p::text, 400));
end $$;

revoke all on function public.partner_rate_cards() from public, anon;
revoke all on function public.partner_save_rate_card(jsonb) from public, anon;
revoke all on function public.admin_update_quote_settings(jsonb) from public, anon;
grant execute on function public.partner_rate_cards() to authenticated;
grant execute on function public.partner_save_rate_card(jsonb) to authenticated;
grant execute on function public.admin_update_quote_settings(jsonb) to authenticated;
revoke all on function public.app_quote_trip(jsonb) from public;
grant execute on function public.app_quote_trip(jsonb) to anon, authenticated;
