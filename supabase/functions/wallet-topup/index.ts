// Partner wallet top-up: creates a Razorpay order for the signed-in partner.
// The wallet is credited only by razorpay-webhook after Razorpay confirms the payment.
// Needs secrets RAZORPAY_KEY_ID and RAZORPAY_KEY_SECRET (set by the owner in Supabase).
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  const keyId = Deno.env.get('RAZORPAY_KEY_ID');
  const keySecret = Deno.env.get('RAZORPAY_KEY_SECRET');
  if (!keyId || !keySecret) return json({ error: 'Online top-up is not switched on yet. Please pay Baste Travels by UPI and share the reference; your wallet is credited by the team.' }, 503);
  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const { data: who } = await db.auth.getUser(token);
  if (!who?.user) return json({ error: 'Sign in again' }, 401);
  const { data: p } = await db.from('partners').select('id, code, status').eq('user_id', who.user.id).maybeSingle();
  if (!p || p.status !== 'approved') return json({ error: 'Partner account not active' }, 403);
  let amount = 0;
  try { amount = Math.round(Number((await req.json()).amount)); } catch { /* ignore */ }
  if (!Number.isFinite(amount) || amount < 500 || amount > 100000) return json({ error: 'Top-up between ₹500 and ₹1,00,000' }, 400);

  const { data: row, error } = await db.from('topup_orders').insert({ partner_id: p.id, amount }).select('id').single();
  if (error) return json({ error: error.message }, 400);
  let rz: Response;
  try {
    rz = await fetch('https://api.razorpay.com/v1/orders', {
    method: 'POST', signal: AbortSignal.timeout(15_000),
    headers: { 'Content-Type': 'application/json', Authorization: 'Basic ' + btoa(`${keyId}:${keySecret}`) },
    body: JSON.stringify({ amount: amount * 100, currency: 'INR', receipt: `topup_${row.id.slice(0, 30)}`, notes: { partner: p.code, topup_id: row.id } }),
    });
  } catch (e) {
    console.error('wallet-topup: Razorpay not reachable:', e instanceof Error ? e.name : e);
    await db.from('topup_orders').update({ status: 'failed' }).eq('id', row.id);
    return json({ error: 'Razorpay is not reachable right now. Please try again in a minute.' }, 504);
  }
  const order = await rz.json().catch(() => ({}));
  if (!rz.ok || !order.id) {
    // Razorpay's own reason (e.g. "Authentication failed" = wrong key pair). Never logs the keys.
    const reason = `${rz.status} ${order?.error?.code || ''} ${order?.error?.description || ''}`.trim().slice(0, 200);
    console.error('wallet-topup: Razorpay refused the order:', reason, 'key mode:', keyId.startsWith('rzp_live_') ? 'live' : keyId.startsWith('rzp_test_') ? 'test' : 'unknown');
    await db.from('topup_orders').update({ status: 'failed' }).eq('id', row.id);
    return json({ error: rz.status === 401 ? 'Online top-up is not available right now. Please pay by UPI; the team will credit your wallet.' : 'Razorpay could not create the payment. Try again.' }, 502);
  }
  await db.from('topup_orders').update({ razorpay_order_id: order.id }).eq('id', row.id);
  return json({ key_id: keyId, order_id: order.id, amount: order.amount, currency: 'INR', partner_code: p.code });
});
