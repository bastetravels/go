
-- Called only by the razorpay-webhook edge function (service role). Idempotent.
create or replace function public.credit_topup(p_order text, p_payment text, p_amount_paise bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare t public.topup_orders; bal numeric;
begin
  select * into t from public.topup_orders where razorpay_order_id = p_order for update;
  if t.id is null then return jsonb_build_object('ok', false, 'reason', 'unknown order'); end if;
  if t.status = 'paid' then return jsonb_build_object('ok', true, 'already', true); end if;
  if p_amount_paise <> round(t.amount * 100) then return jsonb_build_object('ok', false, 'reason', 'amount mismatch'); end if;
  bal := public.wallet_post(t.partner_id, t.amount, 'topup', null, p_payment, 'Razorpay top-up', null);
  update public.topup_orders set status = 'paid', paid_at = now(), razorpay_payment_id = p_payment where id = t.id;
  perform public.log_event(null, t.partner_id, 'system', 'wallet', format('Wallet top-up ₹%s via Razorpay → ₹%s', t.amount, bal));
  return jsonb_build_object('ok', true, 'balance', bal);
end $$;
revoke execute on function public.credit_topup(text, text, bigint) from public, anon, authenticated;
grant execute on function public.credit_topup(text, text, bigint) to service_role;;
