-- Phase 2 checks. Run inside BEGIN … ROLLBACK after the migration.
do $$
declare u uuid := gen_random_uuid(); r jsonb; i int; cid uuid; l1 uuid; l2 uuid; p uuid; n int;
begin
  insert into auth.users(id, email, aud, role) values (u, '9222222222@m.bastetravels.com', 'authenticated', 'authenticated');
  insert into public.partners(owner_name, business_name, phone, status, whatsapp) values ('ZZ p', 'ZZ Cabs', '9000000003', 'approved', '9000000003') returning id into p;
  insert into public.leads(code, name, phone, pickup, dropoff) values ('BTZZT101', 'Asha', '9222222222', 'Pune', 'Konkan') returning id into l1;
  insert into public.leads(code, phone, pickup, dropoff, status, assigned_partner) values ('BTZZT102', '9222222222', 'Pune', 'Shirdi', 'assigned', p) returning id into l2;
  insert into public.leads(code, phone, pickup, dropoff) values ('BTZZT103', '9333333333', 'Pune', 'Goa');

  -- OTP: create, cooldown, wrong, right, reuse
  r := public.otp_create('9222222222', 'customer', 'H1', 300);  assert (r->>'ok')::boolean, 'create';
  r := public.otp_create('9222222222', 'customer', 'H2', 300);  assert r->>'error' = 'cooldown', 'cooldown';
  r := public.otp_check('9222222222', 'customer', 'BAD');       assert r->>'error' = 'wrong', 'wrong';
  r := public.otp_check('9222222222', 'partner', 'H1');         assert r->>'error' = 'expired', 'purpose isolation';
  r := public.otp_check('9222222222', 'customer', 'H1');        assert (r->>'ok')::boolean, 'right';
  r := public.otp_check('9222222222', 'customer', 'H1');        assert r->>'error' = 'expired', 'reuse';
  -- 5 wrong tries lock the code
  update public.otp_challenges set created_at = created_at - interval '2 minutes' where phone = '9222222222';
  r := public.otp_create('9222222222', 'customer', 'H3', 300);  assert (r->>'ok')::boolean, 'create2';
  for i in 1..5 loop r := public.otp_check('9222222222', 'customer', 'BAD'); end loop;
  assert r->>'error' = 'locked', 'lock';
  r := public.otp_check('9222222222', 'customer', 'H3');        assert r->>'error' = 'expired', 'locked code dead';
  -- expired code
  update public.otp_challenges set created_at = created_at - interval '2 minutes' where phone = '9222222222';
  r := public.otp_create('9222222222', 'customer', 'H4', 300);
  update public.otp_challenges set expires_at = now() - interval '1 second' where code_hash = 'H4';
  r := public.otp_check('9222222222', 'customer', 'H4');        assert r->>'error' = 'expired', 'expiry';
  -- hourly limit (5 per hour; 3 used)
  for i in 1..2 loop
    update public.otp_challenges set created_at = created_at - interval '2 minutes' where phone = '9222222222';
    r := public.otp_create('9222222222', 'customer', 'X', 300); assert (r->>'ok')::boolean, 'within limit';
  end loop;
  update public.otp_challenges set created_at = created_at - interval '2 minutes' where phone = '9222222222';
  r := public.otp_create('9222222222', 'customer', 'X', 300);   assert r->>'error' = 'too_many', 'hourly limit';

  -- identity + customer linking
  r := public.identity_for_phone('9222222222');                 assert r->>'user_id' is null, 'no identity yet';
  r := public.identity_login('9222222222', u, 'customer');      assert (r->>'linked')::int = 2, 'links both enquiries';
  cid := (r->>'customer_id')::uuid;
  assert (select name from public.customers where id = cid) = 'Asha', 'name from enquiry';
  r := public.identity_for_phone('9222222222');                 assert (r->>'user_id')::uuid = u, 'identity found';
  r := public.identity_login('9222222222', u, 'customer');      assert (r->>'linked')::int = 0, 'second login no duplicates';
  assert (select count(*) from public.customers where phone = '9222222222') = 1, 'one customer';
  begin perform public.identity_login('9222222222', gen_random_uuid(), 'customer'); raise exception 'FAIL dup identity';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;

  -- signed in as the customer
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
  select count(*) into n from public.customer_trips();           assert n = 2, 'sees own 2 trips only';
  assert (select partner_name from public.customer_trips() where code = 'BTZZT102') = 'ZZ Cabs', 'partner shown once assigned';
  assert (select partner_phone from public.customer_trips() where code = 'BTZZT101') is null, 'no partner before assignment';
  assert (select stage from public.customer_trips() where code = 'BTZZT101') = 'finding', 'stage';
  r := public.customer_confirm_trip(l2, 'yes', 5, 'good');       assert (r->>'ok')::boolean, 'confirm';
  assert (select customer_feedback_verified from public.leads where id = l2), 'verified flag';
  begin perform public.customer_confirm_trip((select id from public.leads where code = 'BTZZT103'), 'yes', 5, ''); raise exception 'FAIL other';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  r := public.my_account();                                      assert r->>'phone' = '9222222222' and r->'customer' is not null, 'my_account';
  perform public.customer_update_profile('Asha K', 'asha@example.com');
  assert (select name from public.customers where id = cid) = 'Asha K', 'profile';

  -- link feedback stays unverified
  perform set_config('request.jwt.claims', '{}', true);
  r := public.customer_feedback('BTZZT101', '2222', 'no', null, '');
  assert (r->>'ok')::boolean and not (select customer_feedback_verified from public.leads where id = l1), 'link unverified';
end $$;
