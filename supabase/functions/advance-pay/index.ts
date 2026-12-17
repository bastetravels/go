// Booking advance (app phase 4b, owner decisions 17 Dec 2026): the customer pays a small advance to confirm a trip.
// The amount is decided ONLY by the database (app_advance_quote: % of the agreed fare, with a floor and a cap);
// the app sends just the trip id. This creates the Razorpay order (trip code + partner code in its notes),
// records it with app_advance_order_created, and returns the PUBLIC key id. The payment is recorded only by
// razorpay-webhook (signature-checked) via app_advance_paid. Kept separate from charge-pay (partner dues).
// Secrets: RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET. Switched on/off by app_settings.advance_enabled (admin).
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const REASONS: Record<string, string> = {
  disabled: 'Advance payment is not switched on yet. Please confirm the trip with the button below.',
  not_found: 'Trip not found.',
  not_ready: 'This trip is not waiting for your confirmation.',
  already_paid: 'The advance for this trip is already paid.',
  no_fare: 'Your partner has not sent the fare yet.',
};

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  const keyId = Deno.env.get('RAZORPAY_KEY_ID');
  const keySecret = Deno.env.get('RAZORPAY_KEY_SECRET');
  if (!keyId || !keySecret) return json({ configured: false, error: 'Online payment is not available right now.' });

  const db = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const { data: who } = await db.auth.getUser(token);
  if (!who?.user) return json({ error: 'Please sign in again.' }, 401);

  let lead = '';
  try { lead = String((await req.json())?.lead_id || ''); } catch { /* handled below */ }
  if (!UUID.test(lead)) return json({ error: 'Trip not found.' }, 400);

  const { data: q, error: qe } = await db.rpc('app_advance_quote', { p_user: who.user.id, p_lead: lead });
  if (qe) {
    console.error('advance-pay: quote failed:', qe.message);
    return json({ error: 'Could not read the trip. Please try again.' }, 500);
  }
  if (!q?.ok) {
    const reason = String(q?.reason || 'not_ready');
    return json({ error: REASONS[reason] || REASONS.not_ready, reason, configured: reason !== 'disabled' }, reason === 'disabled' ? 200 : 400);
  }
  const amount = Number(q.amount);
  if (!(amount > 0) || amount > 100000) return json({ error: 'This amount cannot be paid online. Please contact baste travels.' }, 400);
  const paise = Math.round(amount * 100);

  const { data: c } = await db.from('customers').select('name, email, phone').eq('user_id', who.user.id).maybeSingle();
  const prefill = { name: c?.name || '', contact: c?.phone ? `+91${String(c.phone).replace(/\D/g, '').slice(-10)}` : '', email: c?.email || '' };
  const description = `Advance for trip ${q.code}`;

  // a recent unpaid order for the same trip and amount is reused (double swipe, app reopened)
  const { data: open } = await db.rpc('app_advance_open_order', { p_user: who.user.id, p_lead: lead, p_amount: amount });
  if (open) return json({ ok: true, key_id: keyId, order_id: open, amount: paise, currency: 'INR', code: q.code, description, prefill });

  let rz: Response;
  try {
    rz = await fetch('https://api.razorpay.com/v1/orders', {
      method: 'POST', signal: AbortSignal.timeout(15_000),
      headers: { 'Content-Type': 'application/json', Authorization: 'Basic ' + btoa(`${keyId}:${keySecret}`) },
      body: JSON.stringify({
        amount: paise, currency: 'INR', receipt: `adv_${String(q.code)}_${Date.now().toString(36)}`.slice(0, 40),
        notes: { kind: 'trip_advance', trip: q.code, partner: q.partner_code },
      }),
    });
  } catch (e) {
    console.error('advance-pay: Razorpay not reachable:', e instanceof Error ? e.name : e);
    return json({ error: 'Razorpay is not reachable right now. Please try again in a minute.' }, 504);
  }
  const order = await rz.json().catch(() => ({}));
  if (!rz.ok || !order.id) {
    console.error('advance-pay: Razorpay refused the order:', rz.status, order?.error?.code || '');
    return json(rz.status === 401
      ? { configured: false, error: 'Online payment is not available right now.' }
      : { error: 'Razorpay could not create the payment. Please try again.' }, rz.status === 401 ? 200 : 502);
  }
  const { error: ie } = await db.rpc('app_advance_order_created', { p_user: who.user.id, p_lead: lead, p_amount: amount, p_order: order.id });
  if (ie) {
    console.error('advance-pay: could not record the order:', ie.message);
    return json({ error: 'Could not start the payment. Please try again.' }, 500);
  }
  return json({ ok: true, key_id: keyId, order_id: order.id, amount: paise, currency: 'INR', code: q.code, description, prefill });
});
