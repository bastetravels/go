
create or replace function public.close_intake_followups() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.assigned_partner is not null and old.assigned_partner is null then
    update public.followups set done_at = now(), outcome = 'assigned'
    where lead_id = new.id and kind in ('new_lead','unassigned_lead') and done_at is null;
  end if;
  if new.status in ('spam','lost','cancelled') and old.status is distinct from new.status then
    update public.followups set done_at = now(), outcome = new.status
    where lead_id = new.id and kind in ('new_lead','unassigned_lead','partner_contact') and done_at is null;
    update public.lead_offers set status = 'withdrawn', responded_at = now() where lead_id = new.id and status = 'offered';
  end if;
  return new;
end $$;
create trigger leads_close_intake after update of assigned_partner, status on public.leads
  for each row execute function public.close_intake_followups();;
