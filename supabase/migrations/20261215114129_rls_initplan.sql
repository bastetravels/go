-- Same rules, evaluated once per query instead of once per row (Supabase performance advisor 0003).
alter policy admin_read on public.admins using (public.is_admin() or user_id = (select auth.uid()));
alter policy partner_self on public.partners using (user_id = (select auth.uid()));
alter policy customer_self on public.customers using (user_id = (select auth.uid()));
