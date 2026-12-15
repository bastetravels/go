-- Phase 1 checks. Run inside BEGIN … ROLLBACK after the migration (nothing is kept).
do $$
declare adm uuid; p_ok uuid; p_pending uuid; l1 uuid; l2 uuid; r jsonb; ok boolean; i int; msg text;
begin
  select user_id into adm from public.admins limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', adm, 'role', 'authenticated')::text, true);

  insert into public.partners(owner_name, phone, status, vehicle_types) values ('ZZ test ok', '9000000001', 'approved', '{5}') returning id into p_ok;
  insert into public.partners(owner_name, phone, status) values ('ZZ test pending', '9000000002', 'pending') returning id into p_pending;
  insert into public.leads(code, phone, pickup, dropoff, distance_km) values ('BTZZT001', '9111111111', 'Pune', 'Shirdi', 200) returning id into l1;
  insert into public.leads(code, phone, pickup, dropoff, distance_km) values ('BTZZT002', '9111111112', 'Pune', 'Goa', 450) returning id into l2;

  -- S1: assigning with a ₹0 wallet must fail and change nothing
  begin perform public.admin_assign(l1, p_ok, true); raise exception 'FAIL S1: negative wallet allowed';
  exception when others then msg := sqlerrm; if msg like 'FAIL%' then raise; end if; end;
  assert (select wallet_balance from public.partners where id = p_ok) = 0, 'S1 balance changed';
  assert (select status from public.leads where id = l1) = 'new', 'S1 lead changed';
  -- …and works once topped up
  perform public.admin_wallet_adjust(p_ok, 500, 'topup', 'ZZTEST', 'test');
  perform public.admin_assign(l1, p_ok, true);
  assert (select wallet_balance from public.partners where id = p_ok) = 300, 'S1 fee not charged';
  -- negative adjustment below zero blocked
  begin perform public.admin_wallet_adjust(p_ok, -400, 'adjustment', '', 'test'); raise exception 'FAIL S1b';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  -- owner switch allows it
  update public.app_settings set allow_negative_wallet = true where id = 1;
  perform public.admin_wallet_adjust(p_ok, -400, 'adjustment', '', 'test');
  assert (select wallet_balance from public.partners where id = p_ok) = -100, 'S1c switch';
  update public.app_settings set allow_negative_wallet = false where id = 1;

  -- S2: pending partner cannot be assigned
  begin perform public.admin_assign(l2, p_pending, false); raise exception 'FAIL S2';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;

  -- S3: 6 wrong tries then blocked, even with the right digits
  for i in 1..6 loop
    r := public.trip_lookup('BTZZT002', '0000');
    assert r is null, 'S3 wrong digits found a trip';
  end loop;
  r := public.trip_lookup('BTZZT002', '1112');
  assert (r->>'blocked')::boolean, 'S3 not blocked after 6 tries';
  r := public.customer_feedback('BTZZT002', '1112', 'yes', 5, '');
  assert (r->>'ok')::boolean = false, 'S3 feedback not blocked';
  -- another code is unaffected
  r := public.trip_lookup('BTZZT001', '1111');
  assert r->>'code' = 'BTZZT001', 'S3 right digits failed';
  r := public.customer_feedback('BTZZT001', '9999', 'yes', 5, '');
  assert (r->>'ok')::boolean = false, 'S3 wrong digits accepted by feedback';
  r := public.customer_feedback('BTZZT001', '1111', 'yes', 5, 'great');
  assert (r->>'ok')::boolean, 'S3 right digits rejected by feedback';

  -- S5: partner stage without a partner is refused
  begin update public.leads set status = 'completed' where id = l2; raise exception 'FAIL S5';
  exception when check_violation then null; end;

  raise notice 'PHASE 1 TESTS PASSED';
end $$;
