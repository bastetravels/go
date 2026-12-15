// "Delete my account" from the Baste Travels phone app (Google Play account-deletion requirement).
// POST { confirm: true } with the signed-in user's JWT. No tables or columns are added.
//
// Customer (no partner account, no trip in progress):
//   - saved places are deleted, the customer's name and email are blanked,
//   - the login is deleted (this also removes the phone login link, notifications and device tokens: ON DELETE CASCADE),
//   - past enquiry/trip records stay for accounting and legal reasons (as the privacy policy says), no longer linked to a login.
// Partner accounts are NOT deleted here (open charges and settlements): the request is recorded for the admin
// (lead_events kind 'deletion_request') and the app tells the partner the team will close it after the final settlement.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const ALLOWED = ['https://localhost', 'capacitor://localhost', 'http://localhost:5173'];
function cors(req: Request) {
  const o = req.headers.get('Origin') || '';
  return {
    'Access-Control-Allow-Origin': ALLOWED.includes(o) ? o : ALLOWED[0],
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Vary': 'Origin',
  };
}
const OPEN_LEAD = ['new', 'offered', 'unassigned', 'assigned', 'contacted'];
const OPEN_TRIP = ['awaiting_confirmation', 'confirmed', 'in_progress'];

Deno.serve(async (req) => {
  const h = cors(req);
  const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...h, 'Content-Type': 'application/json' } });
  if (req.method === 'OPTIONS') return new Response('ok', { headers: h });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);

  const admin = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const { data: who } = await admin.auth.getUser(token);
  if (!who?.user) return json({ error: 'Please sign in again.' }, 401);
  const uid = who.user.id;

  let body: { confirm?: boolean };
  try { body = await req.json(); } catch { body = {}; }
  if (body.confirm !== true) return json({ error: 'Please confirm the deletion.' }, 400);

  const { data: isAdmin } = await admin.from('admins').select('user_id').eq('user_id', uid).maybeSingle();
  if (isAdmin) return json({ ok: false, code: 'admin', error: 'Admin logins cannot be deleted from the app.' }, 409);

  // Partners: record the request; the team closes the account after the final settlement.
  const { data: partner } = await admin.from('partners').select('id, status').eq('user_id', uid).maybeSingle();
  if (partner) {
    await admin.from('lead_events').insert({
      partner_id: partner.id, actor: 'partner', kind: 'deletion_request',
      message: 'Partner asked to delete their account from the app', data: { source: 'app' },
    });
    return json({
      ok: false, code: 'partner_request',
      message: 'We have received your request. Partner accounts are closed by our team after the final settlement of platform charges. We will call you within 7 days.',
    });
  }

  const { data: cust } = await admin.from('customers').select('id, phone').eq('user_id', uid).maybeSingle();
  if (cust) {
    const { data: leads } = await admin.from('leads').select('id, status')
      .or(`customer_id.eq.${cust.id},and(customer_id.is.null,phone.eq.${cust.phone})`);
    const ids = (leads || []).map((l) => l.id);
    const openLead = (leads || []).some((l) => OPEN_LEAD.includes(l.status));
    let openTrip = false;
    if (ids.length) {
      const { data: trips } = await admin.from('trips').select('status').in('lead_id', ids);
      openTrip = (trips || []).some((t) => OPEN_TRIP.includes(t.status));
    }
    if (openLead || openTrip) {
      return json({
        ok: false, code: 'active_trips',
        error: 'You have a trip request or trip in progress. Please cancel it or wait until it is completed, then delete your account.',
      }, 409);
    }
    const { error: e1 } = await admin.from('saved_places').delete().eq('customer_id', cust.id);
    const { error: e2 } = await admin.from('customers').update({ name: '', email: '' }).eq('id', cust.id);
    if (e1 || e2) return json({ error: 'Could not delete your account right now. Please try again.' }, 500);
    await admin.from('lead_events').insert({
      actor: 'customer', kind: 'account_deleted', message: 'Customer deleted their app account', data: { customer_id: cust.id, source: 'app' },
    });
  }

  const { error } = await admin.auth.admin.deleteUser(uid);
  if (error) {
    console.log('delete user failed', error.message);
    return json({ error: 'Could not delete your account right now. Please try again.' }, 500);
  }
  return json({ ok: true });
});
