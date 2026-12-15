-- App Phase 2 test (Option B flow, security, wallet partners unchanged). Run as: begin; <migration>; <this file>; rollback;
-- Result of the 15 Dec 2026 run (all 58 as intended): every cross-user attempt refused; P assigned with no wallet charge and
-- 'pending'; phones hidden until acceptance; decline returns the lead to admin; 1000→1350 odometer = 350 km × ₹1.50 = ₹525 charged once;
-- ₹300 paid → ₹225 outstanding; duplicate payment reference refused; wallet partner W unchanged (fee ₹200 at assignment, true-up to ₹740).
-- Users: customers C1, C2; partner P (postpaid ₹1.50/km); partner W (wallet ₹1000, today's rules); admin AD.
insert into auth.users(id, email, aud, role) values
 ('00000000-0000-0000-0000-0000000000c1', 'zzc1@m.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000c2', 'zzc2@m.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000f1', 'zzp@partner.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000e1', 'zzw@partner.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000000ad', 'zzadmin@bastetravels.com', 'authenticated', 'authenticated');
insert into public.admins(user_id) values ('00000000-0000-0000-0000-0000000000ad');
insert into public.partners(id, user_id, owner_name, business_name, phone, status, vehicle_types, wallet_balance) values
 ('00000000-0000-0000-0000-00000000f00d', '00000000-0000-0000-0000-0000000000f1', 'ZZ P', 'ZZ Postpaid Travels', '9000000021', 'approved', '{5}', 0),
 ('00000000-0000-0000-0000-00000000e00d', '00000000-0000-0000-0000-0000000000e1', 'ZZ W', 'ZZ Wallet Travels', '9000000022', 'approved', '{5}', 1000);
select public.identity_login('9444444451', '00000000-0000-0000-0000-0000000000c1', 'customer');
select public.identity_login('9444444452', '00000000-0000-0000-0000-0000000000c2', 'customer');
create temp table r(n serial, k text, v text) on commit drop;
create temp table ids(k text primary key, v uuid) on commit drop;
grant all on r, ids, r_n_seq to anon, authenticated;

-- helper: act as a user
create or replace function pg_temp.act(u text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true) $$;

-- 1. C1 sends an enquiry from the app
select pg_temp.act('00000000-0000-0000-0000-0000000000c1'); set local role authenticated;
do $$ declare j jsonb; begin
  j := public.customer_create_enquiry('{"pickup":"Pune","dropoff":"Shirdi","distance_km":"230","vehicle":"5","travel_type":"Round trip","return_date":"2027-01-12","travel_date":"2027-01-10","passengers":"4","extra_stops":["Nashik"],"luggage":"3 bags","special_requests":"child seat"}'::jsonb);
  insert into ids values ('L1', (j->>'lead_id')::uuid);
  insert into r(k,v) values ('01 C1 enquiry code', j->>'code');
end $$;
insert into r(k,v) select '02 C1 trips (1) stage', jsonb_array_length(public.app_customer_trips()) || ' ' || (public.app_customer_trips()->0->>'stage');
insert into r(k,v) select '03 C1 notifications', count(*)::text from public.notifications;
do $$ begin perform public.customer_create_enquiry('{"pickup":"Pune","dropoff":"Shirdi","phone":"9999999999","distance_km":"230"}'::jsonb); end $$;
insert into r(k,v) select '04 same trip again = 1 lead (dup)', jsonb_array_length(public.app_customer_trips())::text;
reset role;
insert into r(k,v) select '05 lead saved (customer, extras)', (customer_id is not null)::text || ' ' || travel_type || ' ' || array_to_string(extra_stops, ',') || ' ' || return_date || ' ' || phone
  from public.leads where id = (select v from ids where k='L1');

-- 2. C2 cannot see or touch C1's trip; anon cannot call app functions
select pg_temp.act('00000000-0000-0000-0000-0000000000c2'); set local role authenticated;
insert into r(k,v) select '06 C2 sees C1 trips', jsonb_array_length(public.app_customer_trips())::text;
do $$ begin perform public.customer_cancel_enquiry((select v from ids where k='L1'), 'x'); insert into r(k,v) values ('07 C2 cancels C1','ALLOWED'); exception when others then insert into r(k,v) values ('07 C2 cancels C1','refused: '||sqlerrm); end $$;
reset role; set local role anon;
do $$ begin perform public.customer_create_enquiry('{}'::jsonb); insert into r(k,v) values ('08 anon app enquiry','ALLOWED'); exception when others then insert into r(k,v) values ('08 anon app enquiry','refused: '||sqlerrm); end $$;
reset role;

-- 3. Admin makes P postpaid at ₹1.50 and assigns; P is not charged
select pg_temp.act('00000000-0000-0000-0000-0000000000f1'); set local role authenticated;
do $$ begin perform public.admin_set_partner_billing('00000000-0000-0000-0000-00000000f00d', 'postpaid', 1.5); insert into r(k,v) values ('09 P sets own billing','ALLOWED'); exception when others then insert into r(k,v) values ('09 P sets own billing','refused: '||sqlerrm); end $$;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000ad'); set local role authenticated;
select public.admin_set_partner_billing('00000000-0000-0000-0000-00000000f00d', 'postpaid', 1.5);
select public.admin_assign((select v from ids where k='L1'), '00000000-0000-0000-0000-00000000f00d');
reset role;
insert into r(k,v) select '10 after assign: status/response/fee/wallet', l.status||'/'||l.partner_response||'/'||l.fee_amount||'/'||p.wallet_balance
  from public.leads l join public.partners p on p.id = l.assigned_partner where l.id = (select v from ids where k='L1');
insert into r(k,v) select '11 P ledger rows', count(*)::text from public.wallet_ledger where partner_id='00000000-0000-0000-0000-00000000f00d';
select pg_temp.act('00000000-0000-0000-0000-0000000000c1'); set local role authenticated;
insert into r(k,v) select '12 C1 stage / partner name / phone', (public.app_customer_trips()->0->>'stage') || ' / ' || (public.app_customer_trips()->0->'partner'->>'business_name') || ' / ' || coalesce(public.app_customer_trips()->0->'partner'->>'phone','hidden');
reset role;

-- 4. P sees the lead without the customer's phone; W cannot answer it; P declines; admin assigns again; P accepts
select pg_temp.act('00000000-0000-0000-0000-0000000000f1'); set local role authenticated;
insert into r(k,v) select '13 P lead response / phone', (public.partner_leads()->'assigned'->0->>'response') || ' / ' || coalesce(public.partner_leads()->'assigned'->0->>'customer_phone','hidden');
insert into r(k,v) select '14 P notifications', string_agg(title, ' | ') from public.notifications;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000e1'); set local role authenticated;
do $$ begin perform public.partner_respond_assignment((select v from ids where k='L1'), true); insert into r(k,v) values ('15 W accepts P lead','ALLOWED'); exception when others then insert into r(k,v) values ('15 W accepts P lead','refused: '||sqlerrm); end $$;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000f1'); set local role authenticated;
select public.partner_respond_assignment((select v from ids where k='L1'), false, 'no car that day');
insert into r(k,v) select '16 P declined list', jsonb_array_length(public.partner_leads()->'declined')::text || ' / assigned ' || jsonb_array_length(public.partner_leads()->'assigned');
reset role;
insert into r(k,v) select '17 lead after decline', status || ' partner=' || coalesce(assigned_partner::text,'none') from public.leads where id = (select v from ids where k='L1');
insert into r(k,v) select '18 admin follow-up open', count(*)::text from public.followups where lead_id=(select v from ids where k='L1') and kind='unassigned_lead' and done_at is null;
select pg_temp.act('00000000-0000-0000-0000-0000000000ad'); set local role authenticated;
select public.admin_assign((select v from ids where k='L1'), '00000000-0000-0000-0000-00000000f00d');
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000f1'); set local role authenticated;
select public.partner_respond_assignment((select v from ids where k='L1'), true);
do $$ begin perform public.partner_respond_assignment((select v from ids where k='L1'), true); insert into r(k,v) values ('19 P accepts twice','ALLOWED'); exception when others then insert into r(k,v) values ('19 P accepts twice','refused: '||sqlerrm); end $$;
insert into r(k,v) select '20 P sees customer phone', coalesce(public.partner_leads()->'assigned'->0->>'customer_phone','hidden');
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000c1'); set local role authenticated;
insert into r(k,v) select '21 C1 stage / partner phone', (public.app_customer_trips()->0->>'stage') || ' / ' || coalesce(public.app_customer_trips()->0->'partner'->>'phone','hidden');
reset role;

-- 5. Drivers, trip details, customer confirmation
select pg_temp.act('00000000-0000-0000-0000-0000000000e1'); set local role authenticated;
do $$ declare j jsonb; begin j := public.partner_save_driver('{"name":"W Driver","phone":"9876500001"}'); insert into ids values ('DW', (j->>'id')::uuid); end $$;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000f1'); set local role authenticated;
do $$ declare j jsonb; begin j := public.partner_save_driver('{"name":"Ramesh","phone":"9876500002","licence_no":"mh12 2020"}'); insert into ids values ('DP', (j->>'id')::uuid); end $$;
do $$ declare j jsonb; begin j := public.partner_save_vehicle('{"category":"5","model":"Dzire","reg_no":"MH 12 AB 1234"}'); insert into ids values ('VP', (j->>'id')::uuid); end $$;
do $$ begin perform public.partner_save_trip((select v from ids where k='L1'), jsonb_build_object('driver_id', (select v from ids where k='DW'))); insert into r(k,v) values ('22 P uses W driver','ALLOWED'); exception when others then insert into r(k,v) values ('22 P uses W driver','refused: '||sqlerrm); end $$;
select public.partner_save_trip((select v from ids where k='L1'), jsonb_build_object('driver_id', (select v from ids where k='DP'), 'vehicle_id', (select v from ids where k='VP'),
  'travel_date', '2027-01-10', 'pickup_time', '06:00', 'agreed_amount', '7800', 'days', '3',
  'passenger_list', '[{"name":"Asha","kind":"adult"},{"name":"Kiran","kind":"child"},{"name":"  "}]'::jsonb));
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000c1'); set local role authenticated;
insert into r(k,v) select '23 C1 stage / driver / passengers / car', (public.app_customer_trips()->0->>'stage') || ' / ' || (public.app_customer_trips()->0->'trip'->'driver'->>'name') || ' phone=' || coalesce(public.app_customer_trips()->0->'trip'->'driver'->>'phone','hidden') || ' / ' || jsonb_array_length(public.app_customer_trips()->0->'trip'->'passenger_list') || ' / ' || (public.app_customer_trips()->0->'trip'->'vehicle'->>'reg_no');
select public.customer_ack_trip((select v from ids where k='L1'));
do $$ begin perform public.customer_ack_trip((select v from ids where k='L1')); insert into r(k,v) values ('24 C1 confirms twice','ALLOWED'); exception when others then insert into r(k,v) values ('24 C1 confirms twice','refused: '||sqlerrm); end $$;
insert into r(k,v) select '25 C1 stage / driver phone', (public.app_customer_trips()->0->>'stage') || ' / ' || coalesce(public.app_customer_trips()->0->'trip'->'driver'->>'phone','hidden');
do $$ begin perform public.customer_review_trip((select v from ids where k='L1'), '{"overall":5}'); insert into r(k,v) values ('26 review before completion','ALLOWED'); exception when others then insert into r(k,v) values ('26 review before completion','refused: '||sqlerrm); end $$;
insert into r(k,v) select '27 C1 reads trips table directly', count(*)::text from public.trips;
reset role;

-- 6. P completes: 1000 → 1350 = 350 km × ₹1.50 = ₹525, charged once, wallet untouched
select pg_temp.act('00000000-0000-0000-0000-0000000000f1'); set local role authenticated;
do $$ begin perform public.partner_complete_trip((select v from ids where k='L1'), '{"odo_start":"1000","odo_end":"1350","actual_km":"400"}'); insert into r(k,v) values ('28 km does not match odometer','ALLOWED'); exception when others then insert into r(k,v) values ('28 km does not match odometer','refused: '||sqlerrm); end $$;
insert into r(k,v) select '29 complete', public.partner_complete_trip((select v from ids where k='L1'), '{"odo_start":"1000","odo_end":"1350","notes":"tolls paid by customer"}')::text;
do $$ begin perform public.partner_complete_trip((select v from ids where k='L1'), '{"actual_km":"10"}'); insert into r(k,v) values ('30 complete twice','ALLOWED'); exception when others then insert into r(k,v) values ('30 complete twice','refused: '||sqlerrm); end $$;
insert into r(k,v) select '31 P statement charges/paid/outstanding', (s->>'charges_total')||'/'||(s->>'paid_total')||'/'||(s->>'outstanding') from (select public.partner_statement() s) x;
insert into r(k,v) select '32 P reads charges (own only)', count(*)::text from public.partner_charges;
do $$ begin perform public.admin_record_payment('00000000-0000-0000-0000-00000000f00d', 525, 'upi', 'x'); insert into r(k,v) values ('33 P records own payment','ALLOWED'); exception when others then insert into r(k,v) values ('33 P records own payment','refused: '||sqlerrm); end $$;
do $$ begin insert into public.partner_payments(partner_id, amount, method) values ('00000000-0000-0000-0000-00000000f00d', 525, 'upi'); insert into r(k,v) values ('34 P inserts payment row','ALLOWED'); exception when others then insert into r(k,v) values ('34 P inserts payment row','refused: '||sqlerrm); end $$;
reset role;
insert into r(k,v) select '35 P wallet / ledger rows', wallet_balance || ' / ' || (select count(*) from public.wallet_ledger where partner_id = p.id) from public.partners p where id='00000000-0000-0000-0000-00000000f00d';
select pg_temp.act('00000000-0000-0000-0000-0000000000ad'); set local role authenticated;
select public.admin_record_payment('00000000-0000-0000-0000-00000000f00d', 300, 'upi', 'UTR123');
do $$ begin perform public.admin_record_payment('00000000-0000-0000-0000-00000000f00d', 300, 'upi', 'UTR123'); insert into r(k,v) values ('36 same UTR twice','ALLOWED'); exception when others then insert into r(k,v) values ('36 same UTR twice','refused: '||sqlerrm); end $$;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000f1'); set local role authenticated;
insert into r(k,v) select '37 P outstanding after ₹300', public.partner_statement()->>'outstanding';
reset role;

-- 7. Review
select pg_temp.act('00000000-0000-0000-0000-0000000000c1'); set local role authenticated;
insert into r(k,v) select '38 C1 stage before review', public.app_customer_trips()->0->>'stage';
select public.customer_review_trip((select v from ids where k='L1'), '{"overall":5,"service":5,"driver":4,"cleanliness":5,"punctuality":4,"comment":"Very good","photos":["c/someone-else/x.jpg"]}');
do $$ begin perform public.customer_review_trip((select v from ids where k='L1'), '{"overall":1}'); insert into r(k,v) values ('39 review twice','ALLOWED'); exception when others then insert into r(k,v) values ('39 review twice','refused: '||sqlerrm); end $$;
insert into r(k,v) select '40 C1 stage after review', public.app_customer_trips()->0->>'stage';
reset role;
insert into r(k,v) select '41 P rating count / foreign photo kept', p.rating_count || ' / ' || cardinality(rv.photos) from public.partners p, public.trip_reviews rv where p.id='00000000-0000-0000-0000-00000000f00d' and rv.lead_id=(select v from ids where k='L1');

-- 8. Wallet partner W: assignment and completion exactly as before (fee at assignment, true-up, no platform charge)
select pg_temp.act('00000000-0000-0000-0000-0000000000c2'); set local role authenticated;
do $$ declare j jsonb; begin j := public.customer_create_enquiry('{"pickup":"Pune","dropoff":"Goa","distance_km":"200","vehicle":"5"}'::jsonb); insert into ids values ('L2', (j->>'lead_id')::uuid); end $$;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000000ad'); set local role authenticated;
select public.admin_assign((select v from ids where k='L2'), '00000000-0000-0000-0000-00000000e00d');
reset role;
insert into r(k,v) select '42 W after assign: response/fee/wallet', coalesce(l.partner_response,'none')||'/'||l.fee_amount||'/'||p.wallet_balance
  from public.leads l join public.partners p on p.id = l.assigned_partner where l.id = (select v from ids where k='L2');
select pg_temp.act('00000000-0000-0000-0000-0000000000e1'); set local role authenticated;
do $$ begin perform public.partner_respond_assignment((select v from ids where k='L2'), false); insert into r(k,v) values ('43 W declines a paid lead','ALLOWED'); exception when others then insert into r(k,v) values ('43 W declines a paid lead','refused: '||sqlerrm); end $$;
select public.partner_complete_trip((select v from ids where k='L2'), '{"actual_km":"260"}');
reset role;
insert into r(k,v) select '44 W wallet after 260 km (true-up)', wallet_balance::text from public.partners where id='00000000-0000-0000-0000-00000000e00d';
insert into r(k,v) select '45 W platform charges', count(*)::text from public.partner_charges where partner_id='00000000-0000-0000-0000-00000000e00d';
insert into r(k,v) select '46 W ledger sum = balance', ((select sum(amount) from public.wallet_ledger where partner_id='00000000-0000-0000-0000-00000000e00d') + 1000 = (select wallet_balance from public.partners where id='00000000-0000-0000-0000-00000000e00d'))::text;

-- 9. Devices, notifications, internal helpers, places, cancel
select pg_temp.act('00000000-0000-0000-0000-0000000000c1'); set local role authenticated;
select public.register_device('tok_c1_android_aaaaaaaaaaaaaaaa', 'android', 'customer');
do $$ begin perform public.app_notify('00000000-0000-0000-0000-0000000000c2', 'customer', 'spoof', 'x', '', 'info'); insert into r(k,v) values ('47 C1 calls app_notify','ALLOWED'); exception when others then insert into r(k,v) values ('47 C1 calls app_notify','refused: '||sqlerrm); end $$;
do $$ begin perform count(*) from public.device_tokens; insert into r(k,v) values ('48 C1 reads device tokens','ALLOWED'); exception when others then insert into r(k,v) values ('48 C1 reads device tokens','refused: '||sqlerrm); end $$;
insert into r(k,v) select '49 C1 sees notifications (own only)', count(*) || ' unread, other users: ' || (select count(*) from public.notifications where user_id <> '00000000-0000-0000-0000-0000000000c1') from public.notifications where read_at is null;
select public.mark_notifications_read(null);
insert into r(k,v) select '50 C1 unread after mark', (public.app_me()->>'unread');
select public.customer_save_place('{"label":"Home","address":"Kothrud, Pune"}');
insert into r(k,v) select '51 C1 places', jsonb_array_length(public.customer_places())::text;
do $$ declare j jsonb; begin j := public.customer_create_enquiry('{"pickup":"Pune","dropoff":"Lonavala","distance_km":"70"}'::jsonb); insert into ids values ('L3', (j->>'lead_id')::uuid); end $$;
select public.customer_cancel_enquiry((select v from ids where k='L3'), 'plans changed');
reset role;
insert into r(k,v) select '52 cancelled enquiry status', status from public.leads where id = (select v from ids where k='L3');
select pg_temp.act('00000000-0000-0000-0000-0000000000c2'); set local role authenticated;
select public.register_device('tok_c1_android_aaaaaaaaaaaaaaaa', 'android', 'customer');  -- phone handed to another user
reset role;
insert into r(k,v) select '53 token now belongs to', (select email from auth.users where id = user_id) from public.device_tokens where token = 'tok_c1_android_aaaaaaaaaaaaaaaa';

-- 10. A new applicant from the app becomes one pending partner row linked to their login
insert into auth.users(id, email, aud, role) values ('00000000-0000-0000-0000-0000000000a9', 'zzapp@m.bastetravels.com', 'authenticated', 'authenticated');
select public.identity_login('9444444459', '00000000-0000-0000-0000-0000000000a9', 'customer');
select pg_temp.act('00000000-0000-0000-0000-0000000000a9'); set local role authenticated;
do $$ begin perform public.app_apply_partner('{"owner_name":"ZZ App","city":"Pune"}'); insert into r(k,v) values ('54 apply without rules','ALLOWED'); exception when others then insert into r(k,v) values ('54 apply without rules','refused: '||sqlerrm); end $$;
insert into r(k,v) select '55 apply with rules', public.app_apply_partner('{"owner_name":"ZZ App","city":"Pune","rules_version":"2026-12-15","pincode":"411038","phone":"9000000099"}')::text;
insert into r(k,v) select '56 applicant profile status/phone/pincode', (s->>'status')||'/'||(s->>'phone')||'/'||(s->>'pincode') from (select public.partner_profile() s) x;
do $$ begin perform public.partner_leads(); perform public.partner_save_driver('{"name":"x"}'); insert into r(k,v) values ('57 pending partner adds driver','ALLOWED'); exception when others then insert into r(k,v) values ('57 pending partner adds driver','refused: '||sqlerrm); end $$;
reset role;
insert into r(k,v) select '58 partner rows for 9444444459', count(*)::text from public.partners where phone = '9444444459';

select n, k, v from r order by n;
