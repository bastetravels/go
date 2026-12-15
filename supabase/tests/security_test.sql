-- Role-by-role attack and money-path test. Run as: begin; <this file>; rollback;
-- Expected (15 Dec 2026 run): every "B_*", "C1_*" attack refused or 0 rows; A_wallet_after 740 (1000 − 200 fee − 60 true-up);
-- ledger_sum_matches_balance true; credit_unknown_order/credit_wrong_amount ok:false; credit_duplicate_webhook already:true;
-- expired lead → unassigned with 1 admin follow-up; pending partner D gets 0 offers; B (₹100) is never offered a ₹200 lead.
insert into auth.users(id, email, aud, role) values
 ('00000000-0000-0000-0000-0000000000c1', 'zzc@m.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000c2', 'zzc2@m.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000a1', 'zza@partner.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000b1', 'zzb@partner.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000d1', 'zzd@partner.bastetravels.com', 'authenticated', 'authenticated');
insert into public.partners(id, user_id, owner_name, phone, status, vehicle_types, wallet_balance) values
 ('00000000-0000-0000-0000-00000000aaaa', '00000000-0000-0000-0000-0000000000a1', 'ZZ A', '9000000011', 'approved', '{5}', 1000),
 ('00000000-0000-0000-0000-00000000bbbb', '00000000-0000-0000-0000-0000000000b1', 'ZZ B', '9000000012', 'approved', '{5}', 100),
 ('00000000-0000-0000-0000-00000000dddd', '00000000-0000-0000-0000-0000000000d1', 'ZZ D pending', '9000000013', 'pending', '{5}', 5000);
select public.identity_login('9444444441', '00000000-0000-0000-0000-0000000000c1', 'customer');
select public.identity_login('9444444442', '00000000-0000-0000-0000-0000000000c2', 'customer');
select public.submit_lead('{"name":"C1","phone":"9444444441","pickup":"Pune","dropoff":"Shirdi","distance_km":"200","vehicle":"5"}'::jsonb);
select public.submit_lead('{"name":"C2","phone":"9444444442","pickup":"Pune","dropoff":"Goa","distance_km":"450","vehicle":"5"}'::jsonb);
create temp table t on commit drop as
 select l.code, l.id lead_id, o.id offer_id, o.partner_id, o.fee_amount from public.leads l left join public.lead_offers o on o.lead_id = l.id where l.phone in ('9444444441','9444444442');
create temp table r(k text, v text) on commit drop;
grant all on r, t to authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000b1","role":"authenticated"}', true);
set local role authenticated;
insert into r select 'B_sees_offers', count(*)::text from public.partner_offers();
do $$ begin perform public.accept_offer((select offer_id from t where partner_id='00000000-0000-0000-0000-00000000aaaa' limit 1)); insert into r values ('B_accepts_A_offer (IDOR)','ALLOWED'); exception when others then insert into r values ('B_accepts_A_offer (IDOR)','refused: '||sqlerrm); end $$;
do $$ begin perform public.partner_update_trip((select lead_id from t limit 1), 'completed', 999, ''); insert into r values ('B_updates_unowned_trip','ALLOWED'); exception when others then insert into r values ('B_updates_unowned_trip','refused: '||sqlerrm); end $$;
do $$ begin update public.partners set wallet_balance = 99999; insert into r values ('B_sets_own_wallet','ALLOWED'); exception when others then insert into r values ('B_sets_own_wallet','refused: '||sqlerrm); end $$;
do $$ declare n int; begin update public.partners set status = 'approved', business_name = 'hack' where id = '00000000-0000-0000-0000-00000000bbbb'; get diagnostics n = row_count; insert into r values ('B_updates_own_partner_row', n || ' rows'); exception when others then insert into r values ('B_updates_own_partner_row','refused: '||sqlerrm); end $$;
do $$ begin insert into public.wallet_ledger(partner_id, amount, balance_after, kind) values ('00000000-0000-0000-0000-00000000bbbb', 5000, 5100, 'topup'); insert into r values ('B_inserts_ledger','ALLOWED'); exception when others then insert into r values ('B_inserts_ledger','refused: '||sqlerrm); end $$;
do $$ begin insert into public.admins(user_id) values ('00000000-0000-0000-0000-0000000000b1'); insert into r values ('B_makes_self_admin','ALLOWED'); exception when others then insert into r values ('B_makes_self_admin','refused: '||sqlerrm); end $$;
do $$ begin perform public.admin_wallet_adjust('00000000-0000-0000-0000-00000000bbbb', 5000, 'topup', 'x', 'x'); insert into r values ('B_calls_admin_wallet_adjust','ALLOWED'); exception when others then insert into r values ('B_calls_admin_wallet_adjust','refused: '||sqlerrm); end $$;
do $$ begin perform public.credit_topup('order_x', 'pay_x', 500000); insert into r values ('B_calls_credit_topup','ALLOWED'); exception when others then insert into r values ('B_calls_credit_topup','refused: '||sqlerrm); end $$;
do $$ begin insert into public.partner_vehicles(partner_id, category) values ('00000000-0000-0000-0000-00000000aaaa', '5'); insert into r values ('B_adds_car_to_A','ALLOWED'); exception when others then insert into r values ('B_adds_car_to_A','refused: '||sqlerrm); end $$;
insert into r select 'B_reads_other_ledgers', count(*)::text from public.wallet_ledger where partner_id <> '00000000-0000-0000-0000-00000000bbbb';
insert into r select 'B_reads_leads_table', count(*)::text from public.leads;
insert into r select 'B_reads_other_partners', count(*)::text from public.partners where id <> '00000000-0000-0000-0000-00000000bbbb';
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000d1","role":"authenticated"}', true);
set local role authenticated;
insert into r select 'D_pending_offers', count(*)::text from public.partner_offers();
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000c1","role":"authenticated"}', true);
set local role authenticated;
insert into r select 'C1_trips', string_agg(code, ',') || ' (' || count(*) || ')' from public.customer_trips();
do $$ begin perform public.customer_confirm_trip((select t.lead_id from t join public.leads l on l.id = t.lead_id where l.phone='9444444442' limit 1), 'yes', 5, 'fake'); insert into r values ('C1_reviews_C2_trip','ALLOWED'); exception when others then insert into r values ('C1_reviews_C2_trip','refused: '||sqlerrm); end $$;
insert into r select 'C1_customers_visible', count(*)::text from public.customers;
do $$ begin perform public.admin_stats(); insert into r values ('C1_admin_stats','ALLOWED'); exception when others then insert into r values ('C1_admin_stats','refused'); end $$;
do $$ begin perform public.partner_update_trip((select lead_id from t limit 1), 'cancel', null, ''); insert into r values ('C1_partner_action','ALLOWED'); exception when others then insert into r values ('C1_partner_action','refused: '||sqlerrm); end $$;
reset role;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000a1","role":"authenticated"}', true);
set local role authenticated;
insert into r select 'A_accept_returns_phone', (public.accept_offer((select offer_id from t where partner_id='00000000-0000-0000-0000-00000000aaaa' and fee_amount=200)))->>'phone';
do $$ begin perform public.accept_offer((select offer_id from t where partner_id='00000000-0000-0000-0000-00000000aaaa' and fee_amount=200)); insert into r values ('A_accepts_same_offer_twice','ALLOWED (double charge!)'); exception when others then insert into r values ('A_accepts_same_offer_twice','refused: '||sqlerrm); end $$;
insert into r select 'A_contacted', (public.partner_update_trip((select lead_id from t where fee_amount=200 limit 1), 'contacted', null, ''))::text;
insert into r select 'A_completed', (public.partner_update_trip((select lead_id from t where fee_amount=200 limit 1), 'completed', 260, ''))::text;
do $$ begin perform public.partner_update_trip((select lead_id from t where fee_amount=200 limit 1), 'completed', 300, ''); insert into r values ('A_completes_twice','ALLOWED'); exception when others then insert into r values ('A_completes_twice','refused: '||sqlerrm); end $$;
reset role;
insert into r select 'A_wallet_after (1000-200-60)', wallet_balance::text from public.partners where id='00000000-0000-0000-0000-00000000aaaa';
insert into r select 'A_ledger', string_agg(kind||':'||amount||'→'||balance_after, ' | ' order by id) from public.wallet_ledger where partner_id='00000000-0000-0000-0000-00000000aaaa';
insert into r select 'ledger_sum_matches_balance', ((select sum(amount) from public.wallet_ledger where partner_id='00000000-0000-0000-0000-00000000aaaa') = (select wallet_balance - 1000 from public.partners where id='00000000-0000-0000-0000-00000000aaaa'))::text;
insert into public.topup_orders(id, partner_id, amount, razorpay_order_id) values ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-00000000bbbb', 500, 'order_ZZTEST1');
insert into r select 'credit_unknown_order', public.credit_topup('order_NOPE', 'pay_1', 50000)::text;
insert into r select 'credit_wrong_amount', public.credit_topup('order_ZZTEST1', 'pay_1', 100)::text;
insert into r select 'credit_ok', public.credit_topup('order_ZZTEST1', 'pay_1', 50000)::text;
insert into r select 'credit_duplicate_webhook', public.credit_topup('order_ZZTEST1', 'pay_1', 50000)::text;
insert into r select 'B_wallet_after_topup (100+500)', wallet_balance::text from public.partners where id='00000000-0000-0000-0000-00000000bbbb';
update public.lead_offers set expires_at = now() - interval '1 minute' where lead_id = (select lead_id from t where fee_amount = 450 limit 1);
insert into r select 'run_timers', public.run_timers()::text;
insert into r select 'expired_lead_status', status from public.leads where id = (select lead_id from t where fee_amount = 450 limit 1);
insert into r select 'expired_lead_followup', count(*)::text from public.followups where lead_id = (select lead_id from t where fee_amount = 450 limit 1) and kind = 'unassigned_lead' and done_at is null;
select jsonb_object_agg(k, v order by k) from r;
