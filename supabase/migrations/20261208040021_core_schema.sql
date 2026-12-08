
-- Baste Travels lead marketplace: customers' trip requests are sold to verified
-- partners at a per-km fee from a prepaid wallet. Money only moves in the
-- SECURITY DEFINER functions of the next migration; tables are RLS-locked.

create table public.app_settings (
  id smallint primary key default 1 check (id = 1),
  partner_fee_per_km numeric(8,2) not null default 1,
  min_lead_fee numeric(10,2) not null default 0,
  offer_minutes int not null default 30,
  auto_offer boolean not null default true,
  contact_confirm_minutes int not null default 30,
  customer_check_hours int not null default 24,
  true_up boolean not null default true,
  low_balance_alert numeric(10,2) not null default 500,
  max_leads_per_phone_hour int not null default 5,
  updated_at timestamptz not null default now()
);
insert into public.app_settings default values;

create table public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade,
  name text not null default '',
  created_at timestamptz not null default now()
);

create table public.partners (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users(id) on delete set null,
  code text unique not null default ('BTP' || upper(substr(md5(gen_random_uuid()::text), 1, 5))),
  business_name text not null default '',
  owner_name text not null,
  phone text not null unique check (phone ~ '^[6-9][0-9]{9}$'),
  whatsapp text,
  email text,
  city text not null default 'Pune',
  base_area text not null default '',
  service_areas text[] not null default '{}',
  vehicle_types text[] not null default '{}',   -- '5','7','tempo'
  fleet_size int not null default 1 check (fleet_size between 1 and 500),
  status text not null default 'pending' check (status in ('pending','approved','suspended','rejected')),
  wallet_balance numeric(12,2) not null default 0,
  trips_completed int not null default 0,
  rating_sum int not null default 0,
  rating_count int not null default 0,
  admin_notes text not null default '',
  source text not null default 'website',
  created_at timestamptz not null default now(),
  approved_at timestamptz,
  updated_at timestamptz not null default now()
);
create index partners_status_idx on public.partners(status);

create table public.partner_vehicles (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id) on delete cascade,
  category text not null check (category in ('5','7','tempo')),
  model text not null default '',
  reg_no text not null default '',
  permit_valid_till date,
  insurance_valid_till date,
  created_at timestamptz not null default now()
);
create index on public.partner_vehicles(partner_id);

create table public.leads (
  id uuid primary key default gen_random_uuid(),
  code text unique not null check (code ~ '^BT[A-Z0-9]{6}$'),
  name text not null default '',
  phone text not null check (phone ~ '^[6-9][0-9]{9}$'),
  email text not null default '',
  trip_type text not null default '',
  pickup text not null default '',
  dropoff text not null default '',
  travel_date date,
  travel_time text not null default '',
  vehicle text not null default 'any' check (vehicle in ('5','7','tempo','any')),
  passengers int,
  distance_km int check (distance_km between 1 and 5000),
  est_fare numeric(12,2),
  message text not null default '',
  source_page text not null default '',
  source_form text not null default '',
  utm jsonb not null default '{}',
  status text not null default 'new' check (status in
    ('new','offered','unassigned','assigned','contacted','completed','cancel_requested','cancelled','lost','spam')),
  assigned_partner uuid references public.partners(id),
  assigned_at timestamptz,
  fee_km int,
  fee_amount numeric(12,2),
  final_km int,
  customer_trip_done text check (customer_trip_done in ('yes','no','cancelled')),
  customer_rating int check (customer_rating between 1 and 5),
  customer_feedback text not null default '',
  flagged boolean not null default false,
  flag_reason text not null default '',
  admin_notes text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index leads_status_created_idx on public.leads(status, created_at desc);
create index leads_phone_idx on public.leads(phone, created_at desc);
create index leads_partner_idx on public.leads(assigned_partner, created_at desc);
create index leads_created_idx on public.leads(created_at desc);

create table public.lead_offers (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid not null references public.leads(id) on delete cascade,
  partner_id uuid not null references public.partners(id) on delete cascade,
  status text not null default 'offered' check (status in ('offered','accepted','declined','expired','withdrawn')),
  fee_amount numeric(12,2) not null,
  offered_at timestamptz not null default now(),
  expires_at timestamptz not null,
  responded_at timestamptz,
  note text not null default '',
  unique (lead_id, partner_id)
);
create index lead_offers_partner_idx on public.lead_offers(partner_id, status);
create index lead_offers_open_idx on public.lead_offers(status, expires_at);

create table public.wallet_ledger (
  id bigint generated always as identity primary key,
  partner_id uuid not null references public.partners(id) on delete cascade,
  amount numeric(12,2) not null check (amount <> 0),
  balance_after numeric(12,2) not null,
  kind text not null check (kind in ('topup','lead_fee','true_up','refund','adjustment','bonus')),
  lead_id uuid references public.leads(id),
  reference text not null default '',
  note text not null default '',
  created_by uuid,
  created_at timestamptz not null default now()
);
create index wallet_ledger_partner_idx on public.wallet_ledger(partner_id, id desc);
create unique index wallet_ledger_topup_ref_uq on public.wallet_ledger(reference) where kind = 'topup' and reference <> '';

create table public.followups (
  id uuid primary key default gen_random_uuid(),
  lead_id uuid references public.leads(id) on delete cascade,
  partner_id uuid references public.partners(id) on delete cascade,
  audience text not null check (audience in ('customer','partner','admin')),
  kind text not null check (kind in ('partner_contact','customer_check','unassigned_lead','partner_report',
                                     'cancel_review','low_balance','new_partner','new_lead')),
  due_at timestamptz not null default now(),
  attempts int not null default 0,
  done_at timestamptz,
  done_by uuid,
  outcome text not null default '',
  note text not null default '',
  created_at timestamptz not null default now()
);
create index followups_open_idx on public.followups(due_at) where done_at is null;
create index followups_lead_idx on public.followups(lead_id);
create unique index followups_one_open_per_kind on public.followups(lead_id, kind) where done_at is null and lead_id is not null;

create table public.lead_events (
  id bigint generated always as identity primary key,
  lead_id uuid references public.leads(id) on delete cascade,
  partner_id uuid references public.partners(id) on delete cascade,
  actor text not null check (actor in ('system','admin','partner','customer')),
  kind text not null,
  message text not null,
  data jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create index lead_events_lead_idx on public.lead_events(lead_id, id desc);
create index lead_events_partner_idx on public.lead_events(partner_id, id desc);
create index lead_events_created_idx on public.lead_events(id desc);

create table public.topup_orders (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references public.partners(id) on delete cascade,
  amount numeric(12,2) not null check (amount >= 100),
  razorpay_order_id text unique,
  razorpay_payment_id text,
  status text not null default 'created' check (status in ('created','paid','failed')),
  created_at timestamptz not null default now(),
  paid_at timestamptz
);

-- updated_at helper
create or replace function public.touch_updated_at() returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
create trigger leads_touch before update on public.leads for each row execute function public.touch_updated_at();
create trigger partners_touch before update on public.partners for each row execute function public.touch_updated_at();

-- Who is calling?
create or replace function public.is_admin() returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admins where user_id = auth.uid())
$$;
create or replace function public.my_partner_id() returns uuid language sql stable security definer set search_path = '' as $$
  select id from public.partners where user_id = auth.uid() and status in ('approved','suspended')
$$;

-- RLS: deny by default; admins read everything; partners read only their own rows.
alter table public.app_settings enable row level security;
alter table public.admins enable row level security;
alter table public.partners enable row level security;
alter table public.partner_vehicles enable row level security;
alter table public.leads enable row level security;
alter table public.lead_offers enable row level security;
alter table public.wallet_ledger enable row level security;
alter table public.followups enable row level security;
alter table public.lead_events enable row level security;
alter table public.topup_orders enable row level security;

create policy admin_all on public.app_settings for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_read on public.admins for select to authenticated using (public.is_admin() or user_id = auth.uid());
create policy admin_all on public.partners for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy partner_self on public.partners for select to authenticated using (user_id = auth.uid());
create policy admin_all on public.partner_vehicles for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy partner_own on public.partner_vehicles for all to authenticated
  using (partner_id = public.my_partner_id()) with check (partner_id = public.my_partner_id());
create policy admin_all on public.leads for select to authenticated using (public.is_admin());
create policy admin_update on public.leads for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_all on public.lead_offers for select to authenticated using (public.is_admin());
create policy admin_read on public.wallet_ledger for select to authenticated using (public.is_admin());
create policy partner_own on public.wallet_ledger for select to authenticated using (partner_id = public.my_partner_id());
create policy admin_all on public.followups for all to authenticated using (public.is_admin()) with check (public.is_admin());
create policy admin_read on public.lead_events for select to authenticated using (public.is_admin());
create policy admin_read on public.topup_orders for select to authenticated using (public.is_admin());
create policy partner_own on public.topup_orders for select to authenticated using (partner_id = public.my_partner_id());

-- Money columns are never writable from the client, even by an admin session.
revoke update (wallet_balance, trips_completed, rating_sum, rating_count) on public.partners from authenticated;
revoke update (fee_amount, fee_km, assigned_partner, final_km) on public.leads from authenticated;;
