// Razorpay webhook (events: payment.captured, order.paid, refund.processed, refund.failed). Verifies the
// X-Razorpay-Signature with RAZORPAY_WEBHOOK_SECRET, then records the payment:
//   - an app "Swipe to pay" order (partner_pay_orders) -> public.app_pay_order_paid (pays the trip charges)
//   - a customer booking advance (advance_orders) -> public.app_advance_paid
//   - otherwise a wallet top-up -> public.credit_topup
//   - refund events for advances -> public.app_advance_refund_done
// Both are idempotent, so Razorpay retries are safe; both check the amount against the stored order.
// Deployed with verify_jwt = false (Razorpay cannot send a Supabase JWT).
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

async function hmacHex(secret: string, body: string): Promise<string> {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(body));
  return Array.from(new Uint8Array(sig), (b) => b.toString(16).padStart(2, '0')).join('');
}
function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return new Response('POST only', { status: 405 });
  const secret = Deno.env.get('RAZORPAY_WEBHOOK_SECRET');
  if (!secret) return new Response('webhook secret not set', { status: 503 });
  const raw = await req.text();
  const expected = await hmacHex(secret, raw);
  if (!safeEqual(expected, req.headers.get('x-razorpay-signature') || '')) return new Response('bad signature', { status: 401 });
  let ev: any;
  try { ev = JSON.parse(raw); } catch { return new Response('bad json', { status: 400 }); }
  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  if (ev?.event === 'refund.processed' || ev?.event === 'refund.failed') {
    const rf = ev?.payload?.refund?.entity;
    if (!rf?.payment_id) return new Response(JSON.stringify({ ok: true, ignored: ev.event }), { status: 200 });
    const { data: adv } = await db.from('trip_advances').select('id').eq('razorpay_payment_id', rf.payment_id).maybeSingle();
    if (!adv) return new Response(JSON.stringify({ ok: true, ignored: 'not an advance' }), { status: 200 });
    const { data, error } = await db.rpc('app_advance_refund_done', { p_payment: rf.payment_id, p_refund: rf.id, p_ok: ev.event === 'refund.processed' });
    if (error) return new Response(JSON.stringify({ ok: false, error: error.message }), { status: 500 });
    return new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } });
  }
  const pay = ev?.payload?.payment?.entity;
  if (!['payment.captured', 'order.paid'].includes(ev?.event) || !pay?.order_id) return new Response(JSON.stringify({ ok: true, ignored: ev?.event }), { status: 200 });
  const [{ data: due }, { data: adv }] = await Promise.all([
    db.from('partner_pay_orders').select('id').eq('razorpay_order_id', pay.order_id).maybeSingle(),
    db.from('advance_orders').select('id').eq('razorpay_order_id', pay.order_id).maybeSingle(),
  ]);
  const { data, error } = due
    ? await db.rpc('app_pay_order_paid', { p_order: pay.order_id, p_payment: pay.id, p_amount_paise: pay.amount })
    : adv
      ? await db.rpc('app_advance_paid', { p_order: pay.order_id, p_payment: pay.id, p_amount_paise: pay.amount })
      : await db.rpc('credit_topup', { p_order: pay.order_id, p_payment: pay.id, p_amount_paise: pay.amount });
  if (data && (data as { ok?: boolean }).ok === false) console.error('razorpay-webhook: not recorded:', (data as { reason?: string }).reason, pay.order_id);
  if (error) return new Response(JSON.stringify({ ok: false, error: error.message }), { status: 500 });
  return new Response(JSON.stringify(data), { status: 200, headers: { 'Content-Type': 'application/json' } });
});
