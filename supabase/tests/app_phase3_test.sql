-- Result of the 16 Dec 2026 run (all 47 as intended): board 15 min; A sees Pune → Shirdi, no name/phone; 7-seater partner sees nothing;
-- A wins the claim, B refused; customer sees no partner phone; rate frozen ₹1 (later change to ₹1.50 ignored); 10001→10463 vs 10000→10462
-- = 462 km × ₹1 = ₹462 due in 3 days; overdue blocks board + claims; Razorpay ₹462 settles once, retry ignored, wrong amount refused;
-- mismatch flagged → admin 140 km; board time over → admin; uncalled claim after 30 min → back to board, miss counted; 100 km vs 450
-- estimate with no customer reading → flagged; anon and partners cannot change settings.
-- App Phase 3 test: board + claim, call deadline, fare, two-sided odometer, km check, charge, dues block, Razorpay settle.
-- Run as: begin; <20261216090000_app_phase3_meter_board.sql>; <this file>; select * from r order by n; rollback;
-- Users: customer C1; partners A and B (postpaid, 5-seaters, Pune), D (7-seaters only); admin AD.
update public.app_settings set auto_offer = false, lead_distribution = 'board_then_admin', board_minutes = 15, partner_fee_per_km = 1 where id = 1;
insert into auth.users(id, email, aud, role) values
 ('00000000-0000-0000-0000-0000000003c1', 'zz3c1@m.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000003a1', 'zz3a@partner.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000003b1', 'zz3b@partner.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000003d1', 'zz3d@partner.bastetravels.com', 'authenticated', 'authenticated'),
 ('00000000-0000-0000-0000-0000000003ad', 'zz3admin@bastetravels.com', 'authenticated', 'authenticated');
insert into public.admins(user_id) values ('00000000-0000-0000-0000-0000000003ad');
insert into public.partners(id, user_id, owner_name, business_name, phone, status, vehicle_types, service_areas, billing_mode) values
 ('00000000-0000-0000-0000-00000003a00d', '00000000-0000-0000-0000-0000000003a1', 'ZZ A', 'ZZ A Travels', '9000000031', 'approved', '{5}', '{Pune}', 'postpaid'),
 ('00000000-0000-0000-0000-00000003b00d', '00000000-0000-0000-0000-0000000003b1', 'ZZ B', 'ZZ B Travels', '9000000032', 'approved', '{5}', '{Pune}', 'postpaid'),
 ('00000000-0000-0000-0000-00000003d00d', '00000000-0000-0000-0000-0000000003d1', 'ZZ D', 'ZZ D Travels', '9000000033', 'approved', '{7}', '{}', 'postpaid');
select public.identity_login('9444444461', '00000000-0000-0000-0000-0000000003c1', 'customer');
create temp table r(n serial, k text, v text) on commit drop;
create temp table ids(k text primary key, v uuid) on commit drop;
grant all on r, ids, r_n_seq to anon, authenticated;
create or replace function pg_temp.act(u text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true) $$;
create or replace function pg_temp.try(label text, q text) returns void language plpgsql as $$
begin execute q; insert into r(k,v) values (label, 'ALLOWED');
exception when others then insert into r(k,v) values (label, 'refused: ' || left(sqlerrm, 90)); end $$;

-- 1. C1 sends an enquiry: it goes on the board for 15 minutes
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
do $$ declare j jsonb; begin
  j := public.customer_create_enquiry('{"pickup":"Kothrud, Pune, Maharashtra","dropoff":"Shirdi Sai Baba Temple, Shirdi, Maharashtra","distance_km":"460","vehicle":"5","travel_type":"Round trip","travel_date":"2027-01-10","return_date":"2027-01-11","passengers":"4"}'::jsonb);
  insert into ids values ('L1', (j->>'lead_id')::uuid);
end $$;
reset role;
insert into r(k,v) select '01 on board / minutes left', on_board || ' / ' || round(extract(epoch from on_board_until - now()) / 60) from public.leads where id = (select v from ids where k='L1');

-- 2. A sees it without the customer's details; D (7-seaters) does not
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
insert into r(k,v) select '02 A board item', (public.partner_board()->'items'->0->>'code' is not null)::text || ' from=' || (public.partner_board()->'items'->0->>'from_city')
  || ' to=' || (public.partner_board()->'items'->0->>'to_place') || ' est=' || (public.partner_board()->'items'->0->>'est_charge')
  || ' has_phone=' || (public.partner_board()->'items'->0 ? 'phone')::text || ' has_name=' || (public.partner_board()->'items'->0 ? 'name')::text;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003d1'); set local role authenticated;
insert into r(k,v) select '03 D (7-seater) board count', jsonb_array_length(public.partner_board()->'items')::text;
reset role;

-- 3. A claims; B is too late; a customer cannot claim
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
insert into r(k,v) select '04 A claim gets phone', public.partner_claim((select v from ids where k='L1'))->>'customer_phone';
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003b1'); set local role authenticated;
select pg_temp.try('05 B claims the same trip', format('select public.partner_claim(%L)', (select v from ids where k='L1')));
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
select pg_temp.try('06 customer claims', format('select public.partner_claim(%L)', (select v from ids where k='L1')));
insert into r(k,v) select '07 C1 sees partner / phone', (public.app_customer_trips()->0->'partner'->>'business_name') || ' / ' || coalesce(public.app_customer_trips()->0->'partner'->>'phone', 'hidden');
reset role;
insert into r(k,v) select '08 lead after claim', status || ' via=' || claimed_via || ' rate=' || platform_rate || ' board=' || on_board from public.leads where id = (select v from ids where k='L1');

-- 4. A calls, adds trip details and the agreed fare; the customer confirms
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
select public.partner_mark_called((select v from ids where k='L1'));
select public.partner_save_trip((select v from ids where k='L1'), '{"pickup_time":"06:00 AM"}'::jsonb);
select pg_temp.try('09 fare without rate', format('select public.partner_set_fare(%L, %L::jsonb)', (select v from ids where k='L1'), '{}'));
select public.partner_set_fare((select v from ids where k='L1'), '{"fare_rate":"13","fare_min_km_per_day":"250","fare_driver_allowance":"300","fare_extras":"Tolls and parking extra"}'::jsonb);
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
insert into r(k,v) select '10 C1 sees fare', (public.app_customer_trips()->0->'trip'->>'fare_rate') || ' ' || (public.app_customer_trips()->0->'trip'->>'fare_extras');
select public.customer_ack_trip((select v from ids where k='L1'));
reset role;
insert into r(k,v) select '11 trip after ack', status || ' fare_confirmed=' || (fare_confirmed_at is not null) from public.trips where lead_id = (select v from ids where k='L1');

-- 5. Start needs the reading and a photo in A's own folder; old one-step calls are retired
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
select pg_temp.try('12 start without photo', format('select public.partner_start_trip(%L, %L::jsonb)', (select v from ids where k='L1'), '{"odo_start":"10000"}'));
select pg_temp.try('13 start with B''s photo path', format('select public.partner_start_trip(%L, %L::jsonb)', (select v from ids where k='L1'), '{"odo_start":"10000","odo_photo":"p/00000000-0000-0000-0000-00000003b00d/x.jpg"}'));
select pg_temp.try('14 old start (no reading)', format('select public.partner_start_trip(%L)', (select v from ids where k='L1')));
select public.partner_start_trip((select v from ids where k='L1'), '{"odo_start":"10000","odo_photo":"p/00000000-0000-0000-0000-00000003a00d/s.jpg"}'::jsonb);
select pg_temp.try('15 cancel a started trip', format('select public.partner_cancel_trip(%L, %L)', (select v from ids where k='L1'), 'x'));
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003b1'); set local role authenticated;
select pg_temp.try('16 B ends A''s trip', format('select public.partner_end_trip(%L, %L::jsonb)', (select v from ids where k='L1'), '{"odo_end":"10462","odo_photo":"p/00000000-0000-0000-0000-00000003b00d/e.jpg"}'));
reset role;

-- 6. Customer start reading, partner ends, customer end reading → match → charge
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
insert into r(k,v) select '17 C1 start reading', public.customer_submit_reading((select v from ids where k='L1'), 'start', 10001)->>'state';
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
select pg_temp.try('18 end below start', format('select public.partner_end_trip(%L, %L::jsonb)', (select v from ids where k='L1'), '{"odo_end":"9000","odo_photo":"p/00000000-0000-0000-0000-00000003a00d/e.jpg"}'));
insert into r(k,v) select '19 A ends trip', public.partner_end_trip((select v from ids where k='L1'), '{"odo_end":"10462","odo_photo":"p/00000000-0000-0000-0000-00000003a00d/e.jpg"}'::jsonb)->>'state';
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
insert into r(k,v) select '20 C1 end reading', public.customer_submit_reading((select v from ids where k='L1'), 'end', 10463)::text;
select pg_temp.try('21 C1 changes reading after close', format('select public.customer_submit_reading(%L, %L, 99999)', (select v from ids where k='L1'), 'end'));
insert into r(k,v) select '22 C1 stage', public.app_customer_trips()->0->>'stage';
reset role;
insert into r(k,v) select '23 charge', km || ' km x ' || rate || ' = ' || amount || ' ' || status || ' due_in_days=' || round(extract(epoch from due_at - now()) / 86400) from public.partner_charges where lead_id = (select v from ids where k='L1');

-- 7. Rate frozen: changing A's rate now does not change trips already assigned
select pg_temp.act('00000000-0000-0000-0000-0000000003ad'); set local role authenticated;
select public.admin_set_partner_limits('00000000-0000-0000-0000-00000003a00d', 1.5, null);
reset role;

-- 8. Dues: overdue blocks the board and claims
update public.partner_charges set due_at = now() - interval '1 day' where lead_id = (select v from ids where k='L1');
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
do $$ declare j jsonb; begin
  j := public.customer_create_enquiry('{"pickup":"Baner, Pune, Maharashtra","dropoff":"Lonavala","distance_km":"130","vehicle":"5","travel_date":"2027-02-01"}'::jsonb);
  insert into ids values ('L2', (j->>'lead_id')::uuid);
end $$;
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
insert into r(k,v) select '24 A blocked board', (public.partner_board()->'dues'->>'blocked') || ' ' || (public.partner_board()->'dues'->>'reason') || ' items=' || jsonb_array_length(public.partner_board()->'items');
select pg_temp.try('25 A claims while overdue', format('select public.partner_claim(%L)', (select v from ids where k='L2')));
reset role;

-- 9. Swipe to pay: server quote, Razorpay confirms, charge settled once; wrong amount refused; app users cannot call it
insert into r(k,v) select '26 quote', (public.app_pay_quote('00000000-0000-0000-0000-0000000003a1', '{}')->>'amount') || ' ' || (public.app_pay_quote('00000000-0000-0000-0000-0000000003a1', '{}')->>'codes');
insert into public.partner_pay_orders(partner_id, amount, charge_ids, razorpay_order_id)
select '00000000-0000-0000-0000-00000003a00d', 462, array[(select id from public.partner_charges where lead_id = (select v from ids where k='L1'))], 'order_ZZ1';
insert into public.partner_pay_orders(partner_id, amount, razorpay_order_id) values ('00000000-0000-0000-0000-00000003a00d', 100, 'order_ZZ2');
insert into r(k,v) select '27 wrong amount', public.app_pay_order_paid('order_ZZ2', 'pay_ZZ2', 5000)::text;
insert into r(k,v) select '28 paid', public.app_pay_order_paid('order_ZZ1', 'pay_ZZ1', 46200)::text;
insert into r(k,v) select '29 paid again (webhook retry)', public.app_pay_order_paid('order_ZZ1', 'pay_ZZ1', 46200)::text;
insert into r(k,v) select '30 charge status / payments', (select status from public.partner_charges where lead_id = (select v from ids where k='L1')) || ' / ' ||
  (select count(*) || ' ₹' || sum(amount) from public.partner_payments where partner_id = '00000000-0000-0000-0000-00000003a00d');
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
select pg_temp.try('31 partner calls app_pay_order_paid', $q$select public.app_pay_order_paid('order_ZZ1', 'pay_x', 1)$q$);
insert into r(k,v) select '32 A after paying: blocked / board items', (public.partner_board()->'dues'->>'blocked') || ' / ' || jsonb_array_length(public.partner_board()->'items');
insert into r(k,v) select '33 statement outstanding / charge', (public.partner_statement()->>'outstanding') || ' / ' || (public.partner_statement()->'charges'->0->>'status');
reset role;

-- 10. Mismatch: admin-assigned trip to B, readings differ → flagged → admin decides; B's rate is the default ₹1
select pg_temp.act('00000000-0000-0000-0000-0000000003ad'); set local role authenticated;
select public.admin_assign((select v from ids where k='L2'), '00000000-0000-0000-0000-00000003b00d');
reset role;
insert into r(k,v) select '34 L2 via / response', claimed_via || ' / ' || partner_response || ' board=' || on_board from public.leads where id = (select v from ids where k='L2');
select pg_temp.act('00000000-0000-0000-0000-0000000003b1'); set local role authenticated;
select public.partner_respond_assignment((select v from ids where k='L2'), true);
select public.partner_save_trip((select v from ids where k='L2'), '{}'::jsonb);
select public.partner_start_trip((select v from ids where k='L2'), '{"odo_start":"5000","odo_photo":"p/00000000-0000-0000-0000-00000003b00d/s.jpg"}'::jsonb);
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
select public.customer_submit_reading((select v from ids where k='L2'), 'start', 5100);
select public.customer_submit_reading((select v from ids where k='L2'), 'end', 5240);
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003b1'); set local role authenticated;
insert into r(k,v) select '35 B ends (readings differ)', public.partner_end_trip((select v from ids where k='L2'), '{"odo_end":"5240","odo_photo":"p/00000000-0000-0000-0000-00000003b00d/e.jpg"}'::jsonb)->>'state';
select pg_temp.try('36 B resolves own km', format('select public.admin_resolve_km(%L, 240, %L)', (select v from ids where k='L2'), 'x'));
reset role;
insert into r(k,v) select '37 admin follow-up km_check', count(*)::text from public.followups where lead_id = (select v from ids where k='L2') and kind = 'km_check' and done_at is null;
select pg_temp.act('00000000-0000-0000-0000-0000000003ad'); set local role authenticated;
select public.admin_resolve_km((select v from ids where k='L2'), 140, 'Customer photo checked');
reset role;
insert into r(k,v) select '38 L2 charge', km || ' x ' || rate || ' = ' || amount from public.partner_charges where lead_id = (select v from ids where k='L2');

-- 11. Timers: unclaimed board time over → admin; claimed but not called → back to the board, miss counted
select pg_temp.act('00000000-0000-0000-0000-0000000003c1'); set local role authenticated;
do $$ declare j jsonb; begin
  j := public.customer_create_enquiry('{"pickup":"Hadapsar, Pune, Maharashtra","dropoff":"Goa","distance_km":"450","vehicle":"5","travel_date":"2027-03-01"}'::jsonb);
  insert into ids values ('L3', (j->>'lead_id')::uuid);
  j := public.customer_create_enquiry('{"pickup":"Wakad, Pune, Maharashtra","dropoff":"Mumbai Airport","distance_km":"150","vehicle":"5","travel_date":"2027-03-02"}'::jsonb);
  insert into ids values ('L4', (j->>'lead_id')::uuid);
end $$;
reset role;
update public.leads set on_board_until = now() - interval '1 minute' where id = (select v from ids where k='L3');
select pg_temp.act('00000000-0000-0000-0000-0000000003b1'); set local role authenticated;
select public.partner_claim((select v from ids where k='L4'));
reset role;
update public.leads set assigned_at = now() - interval '40 minutes' where id = (select v from ids where k='L4');
insert into r(k,v) select '39 timers', public.app_run_meter_timers()::text;
insert into r(k,v) select '40 L3 after board time', status || ' board=' || on_board || ' followup=' ||
  (select count(*) from public.followups f where f.lead_id = l.id and f.kind = 'unassigned_lead' and f.done_at is null) from public.leads l where id = (select v from ids where k='L3');
insert into r(k,v) select '41 L4 after missed call', status || ' partner=' || coalesce(assigned_partner::text, 'none') || ' board=' || on_board from public.leads where id = (select v from ids where k='L4');
insert into r(k,v) select '42 B missed calls', missed_calls::text from public.partners where id = '00000000-0000-0000-0000-00000003b00d';
select pg_temp.act('00000000-0000-0000-0000-0000000003b1'); set local role authenticated;
insert into r(k,v) select '43 B no longer sees L4', (not exists (select 1 from jsonb_array_elements(public.partner_board()->'items') e where e->>'code' = (select code from public.leads where id = (select v from ids where k='L4'))))::text;
reset role;

-- 12. Customer never enters readings: partner's reading is used after 24 h, unless it is far below the estimate
select pg_temp.act('00000000-0000-0000-0000-0000000003ad'); set local role authenticated;
select public.admin_assign((select v from ids where k='L3'), '00000000-0000-0000-0000-00000003d00d');
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003d1'); set local role authenticated;
select public.partner_respond_assignment((select v from ids where k='L3'), true);
select public.partner_save_trip((select v from ids where k='L3'), '{}'::jsonb);
select public.partner_start_trip((select v from ids where k='L3'), '{"odo_start":"1000","odo_photo":"p/00000000-0000-0000-0000-00000003d00d/s.jpg"}'::jsonb);
select public.partner_end_trip((select v from ids where k='L3'), '{"odo_end":"1100","odo_photo":"p/00000000-0000-0000-0000-00000003d00d/e.jpg"}'::jsonb);
reset role;
update public.trips set ended_at = now() - interval '25 hours' where lead_id = (select v from ids where k='L3');
select public.app_run_meter_timers();
insert into r(k,v) select '44 low km vs estimate 450', km_status || ' charge=' || coalesce((select amount::text from public.partner_charges where lead_id = t.lead_id), 'none') from public.trips t where lead_id = (select v from ids where k='L3');

-- 13. Anonymous visitors cannot use any of it
set local role anon;
select pg_temp.try('45 anon board', 'select public.partner_board()');
select pg_temp.try('46 anon settings', $q$select public.admin_update_settings('{"due_limit":"0"}'::jsonb)$q$);
reset role;
select pg_temp.act('00000000-0000-0000-0000-0000000003a1'); set local role authenticated;
select pg_temp.try('47 partner changes settings', $q$select public.admin_update_settings('{"due_limit":"0"}'::jsonb)$q$);
reset role;
