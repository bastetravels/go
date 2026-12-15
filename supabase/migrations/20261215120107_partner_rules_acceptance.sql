-- Partner applications must accept the strict partner rules (/partners.html, version stamped by the page).
-- Apply only after the page with the tick-box is live, otherwise the old page cannot submit.
alter table public.partners add column if not exists rules_version text not null default '';
alter table public.partners add column if not exists rules_accepted_at timestamptz;

do $$
declare d text;
begin
  select pg_get_functiondef('public.submit_partner_application(jsonb)'::regprocedure) into d;
  -- 1) refuse applications without the accepted rules version
  d := replace(d, $q$  if coalesce(trim(p->>'owner_name'), '') = '' then raise exception 'Please enter your name'; end if;$q$,
                  $q$  if coalesce(trim(p->>'owner_name'), '') = '' then raise exception 'Please enter your name'; end if;
  if coalesce(p->>'rules_version', '') !~ '^\d{4}-\d{2}-\d{2}$' then
    raise exception 'Please read the Baste Travels partner rules and tick the box to accept them.';
  end if;$q$);
  -- 2) store which version was accepted, and when
  d := replace(d, $q$insert into public.partners(owner_name, business_name, phone, whatsapp, email, city, base_area, vehicle_types, fleet_size, admin_notes)$q$,
                  $q$insert into public.partners(owner_name, business_name, phone, whatsapp, email, city, base_area, vehicle_types, fleet_size, admin_notes, rules_version, rules_accepted_at)$q$);
  d := replace(d, $q$left(coalesce(p->>'message', ''), 500))$q$,
                  $q$left(coalesce(p->>'message', ''), 500), p->>'rules_version', now())$q$);
  if d not like '%rules_accepted_at%' or d not like '%tick the box%' then raise exception 'patch did not apply'; end if;
  execute d;
end $$;
