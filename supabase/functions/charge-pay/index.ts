// "Swipe to pay" (app Phase 3): a partner pays the platform charge for finished trips.
// The amount is decided ONLY by the database (app_pay_quote: the partner's due charges, oldest first);
// the app never sends an amount. This creates the Razorpay order with the trip codes and partner code
// in its notes (the payment reference), stores it in partner_pay_orders, and returns the PUBLIC key id.
// The payment is credited only by razorpay-webhook (signature-checked) via app_pay_order_paid.
// Secrets: RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET (owner sets them; Test Mode keys first).
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  const keyId = Deno.env.get('RAZORPAY_KEY_ID');
  const keySecret = Deno.env.get('RAZORPAY_KEY_SECRET');
  // 200 + configured:false so the app can show the UPI fallback without treating it as a crash
  if (!keyId || !keySecret) {
    return json({ configured: false, error: 'Online payment is not switched on yet. Please pay baste travels by UPI and share the trip codes with support.' });
  }

  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const { data: who } = await db.auth.getUser(token);
  if (!who?.user) return json({ error: 'Please sign in again.' }, 401);

  let ids: string[] = [];
  try {
    const body = await req.json();
    if (Array.isArray(body?.charge_ids)) ids = body.charge_ids.filter((x: unknown) => typeof x === 'string' && UUID.test(x)).slice(0, 200);
  } catch { /* empty body = pay everything due */ }

  const { data: q, error: qe } = await db.rpc('app_pay_quote', { p_user: who.user.id, p_charge_ids: ids });
  if (qe) {
    console.error('charge-pay: quote failed:', qe.message);
    return json({ error: 'Could not read your dues. Please try again.' }, 500);
  }
  if (!q?.partner_id) return json({ error: 'Partner account not active.' }, 403);
  const amount = Number(q.amount);
  const chargeIds: string[] = q.charge_ids || [];
  if (!(amount > 0) || chargeIds.length === 0) return json({ error: 'Nothing is due right now.' }, 400);
  if (amount > 500000) return json({ error: 'This amount is too large to pay online. Please contact baste travels.' }, 400);
  const paise = Math.round(amount * 100);

  // re-use a recent unpaid order for exactly the same charges (double swipe, app reopened)
  const { data: open } = await db.from('partner_pay_orders')
    .select('id, razorpay_order_id, amount, charge_ids, created_at')
    .eq('partner_id', q.partner_id).eq('status', 'created').not('razorpay_order_id', 'is', null)
    .gte('created_at', new Date(Date.now() - 20 * 60_000).toISOString())
    .order('created_at', { ascending: false }).limit(1).maybeSingle();
  const same = open && Math.round(Number(open.amount) * 100) === paise
    && [...(open.charge_ids || [])].sort().join(',') === [...chargeIds].sort().join(',');

  const { data: p } = await db.from('partners').select('owner_name, business_name, phone, email').eq('id', q.partner_id).maybeSingle();
  const prefill = { name: p?.owner_name || p?.business_name || '', contact: p?.phone ? `+91${String(p.phone).replace(/\D/g, '').slice(-10)}` : '', email: p?.email || '' };
  const codes = String(q.codes || '');
  const description = `Platform charge · ${chargeIds.length} trip${chargeIds.length > 1 ? 's' : ''}`;

  if (same) {
    return json({ ok: true, key_id: keyId, order_id: open!.razorpay_order_id, amount: paise, currency: 'INR', partner_code: q.partner_code, description, prefill });
  }

  const { data: row, error: ie } = await db.from('partner_pay_orders')
    .insert({ partner_id: q.partner_id, amount, charge_ids: chargeIds }).select('id').single();
  if (ie) {
    console.error('charge-pay: insert failed:', ie.message);
    return json({ error: 'Could not start the payment. Please try again.' }, 500);
  }

  let rz: Response;
  try {
    rz = await fetch('https://api.razorpay.com/v1/orders', {
      method: 'POST', signal: AbortSignal.timeout(15_000),
      headers: { 'Content-Type': 'application/json', Authorization: 'Basic ' + btoa(`${keyId}:${keySecret}`) },
      body: JSON.stringify({
        amount: paise, currency: 'INR', receipt: `due_${row.id.slice(0, 30)}`,
        notes: { kind: 'partner_due', partner: q.partner_code, pay_order: row.id, trips: codes.slice(0, 250) },
      }),
    });
  } catch (e) {
    console.error('charge-pay: Razorpay not reachable:', e instanceof Error ? e.name : e);
    await db.from('partner_pay_orders').update({ status: 'failed' }).eq('id', row.id);
    return json({ error: 'Razorpay is not reachable right now. Please try again in a minute.' }, 504);
  }
  const order = await rz.json().catch(() => ({}));
  if (!rz.ok || !order.id) {
    const reason = `${rz.status} ${order?.error?.code || ''} ${order?.error?.description || ''}`.trim().slice(0, 200);
    console.error('charge-pay: Razorpay refused the order:', reason, 'key mode:', keyId.startsWith('rzp_live_') ? 'live' : keyId.startsWith('rzp_test_') ? 'test' : 'unknown');
    await db.from('partner_pay_orders').update({ status: 'failed' }).eq('id', row.id);
    return json(rz.status === 401
      ? { configured: false, error: 'Online payment is not available right now. Please pay by UPI and share the trip codes with support.' }
      : { error: 'Razorpay could not create the payment. Please try again.' }, rz.status === 401 ? 200 : 502);
  }
  await db.from('partner_pay_orders').update({ razorpay_order_id: order.id }).eq('id', row.id);
  return json({ ok: true, key_id: keyId, order_id: order.id, amount: paise, currency: 'INR', partner_code: q.partner_code, description, prefill });
});
