// Refunds of booking advances (app phase 4b). ADMIN ONLY: the website admin presses "Send refund" for an advance
// that the database put in the queue (status refund_pending: customer cancelled in time, partner cancelled, or a
// payment that arrived after the trip changed). The amount is always the full advance from trip_advances; nothing
// is taken from the request but the advance id. Razorpay's refund.processed / refund.failed webhook confirms it.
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
  if (!keyId || !keySecret) return json({ error: 'Razorpay keys are not set.' }, 503);

  const url = Deno.env.get('SUPABASE_URL')!;
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  // is_admin() is checked as the caller, never with the service key
  const asCaller = createClient(url, Deno.env.get('SUPABASE_ANON_KEY')!, {
    auth: { persistSession: false }, global: { headers: { Authorization: `Bearer ${token}` } },
  });
  const { data: admin } = await asCaller.rpc('is_admin');
  if (admin !== true) return json({ error: 'not allowed' }, 403);

  let id = '';
  try { id = String((await req.json())?.advance_id || ''); } catch { /* handled below */ }
  if (!UUID.test(id)) return json({ error: 'Advance not found.' }, 400);

  const db = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data: a } = await db.from('trip_advances').select('id, amount, status, razorpay_payment_id').eq('id', id).maybeSingle();
  if (!a) return json({ error: 'Advance not found.' }, 404);
  if (a.status !== 'refund_pending') return json({ error: `This advance is ${a.status}.` }, 409);
  // claim it first so two clicks can never send two refunds
  const { error: ce } = await db.rpc('app_advance_refund_started', { p_advance: a.id, p_refund: `claim_${a.id}` });
  if (ce) return json({ error: 'This refund is already being sent.' }, 409);
  const release = () => db.rpc('app_advance_refund_done', { p_payment: a.razorpay_payment_id, p_refund: null, p_ok: false });

  let rz: Response;
  try {
    rz = await fetch(`https://api.razorpay.com/v1/payments/${encodeURIComponent(a.razorpay_payment_id)}/refund`, {
      method: 'POST', signal: AbortSignal.timeout(15_000),
      headers: { 'Content-Type': 'application/json', Authorization: 'Basic ' + btoa(`${keyId}:${keySecret}`) },
      // idempotency: Razorpay rejects a second full refund of the same payment
      body: JSON.stringify({ amount: Math.round(Number(a.amount) * 100), speed: 'normal', notes: { kind: 'trip_advance_refund', advance: a.id } }),
    });
  } catch (e) {
    console.error('advance-refund: Razorpay not reachable:', e instanceof Error ? e.name : e);
    await release();
    return json({ error: 'Razorpay is not reachable right now. Try again in a minute.' }, 504);
  }
  const refund = await rz.json().catch(() => ({}));
  if (!rz.ok || !refund.id) {
    console.error('advance-refund: refused:', rz.status, refund?.error?.code || '');
    await release();
    return json({ error: refund?.error?.description || 'Razorpay could not start the refund.' }, 502);
  }
  const { error: se } = await db.from('trip_advances').update({ refund_id: refund.id, updated_at: new Date().toISOString() })
    .eq('id', a.id).eq('status', 'refunding');
  if (se) console.error('advance-refund: could not record the refund id:', se.message);
  if (refund.status === 'processed') {
    await db.rpc('app_advance_refund_done', { p_payment: a.razorpay_payment_id, p_refund: refund.id, p_ok: true });
  }
  return json({ ok: true, refund_id: refund.id, status: refund.status });
});
