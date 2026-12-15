// Admin-only: approve a partner and create (or reset) their portal login.
// Partners sign in with mobile number + password; the login email is synthetic
// (<mobile>@partner.bastetravels.com) so no email or SMS service is needed.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...cors, 'Content-Type': 'application/json' } });

function tempPassword(): string {
  const a = 'ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789';
  const b = crypto.getRandomValues(new Uint8Array(10));
  return 'Bt-' + Array.from(b, (x) => a[x % a.length]).join('');
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);
  const url = Deno.env.get('SUPABASE_URL')!;
  const admin = createClient(url, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const { data: who } = await admin.auth.getUser(token);
  if (!who?.user) return json({ error: 'Sign in again' }, 401);
  const { data: isAdmin } = await admin.from('admins').select('user_id').eq('user_id', who.user.id).maybeSingle();
  if (!isAdmin) return json({ error: 'Only admins can do this' }, 403);

  let body: { action?: string; partner_id?: string };
  try { body = await req.json(); } catch { return json({ error: 'Bad request' }, 400); }
  const { data: p } = await admin.from('partners').select('*').eq('id', body.partner_id ?? '').maybeSingle();
  if (!p) return json({ error: 'Partner not found' }, 404);
  const loginEmail = `${p.phone}@partner.bastetravels.com`;
  const password = tempPassword();

  if (body.action === 'approve' || body.action === 'reset_password') {
    // One login per mobile number: reuse the login made by an earlier OTP sign-in (as a customer) if there is one.
    const { data: ident } = await admin.from('phone_identities').select('user_id').eq('phone', p.phone).maybeSingle();
    let userId = (p.user_id as string | null) ?? (ident?.user_id as string | undefined) ?? null;
    if (!userId) {
      const { data, error } = await admin.auth.admin.createUser({ email: loginEmail, password, email_confirm: true, user_metadata: { partner_id: p.id, role: 'partner' } });
      if (error) return json({ error: error.message }, 400);
      userId = data.user.id;
    } else {
      const patch: Record<string, unknown> = { password };
      if (!p.user_id) { patch.email = loginEmail; patch.email_confirm = true; }   // so the password login (<mobile>@partner…) works too
      const { error } = await admin.auth.admin.updateUserById(userId, patch);
      if (error) return json({ error: error.message }, 400);
    }
    const patch: Record<string, unknown> = { user_id: userId };
    if (body.action === 'approve') { patch.status = 'approved'; patch.approved_at = new Date().toISOString(); }
    const { error: e2 } = await admin.from('partners').update(patch).eq('id', p.id);
    if (e2) return json({ error: e2.message }, 400);
    await admin.from('followups').update({ done_at: new Date().toISOString(), outcome: body.action }).eq('partner_id', p.id).eq('kind', 'new_partner').is('done_at', null);
    await admin.from('lead_events').insert({ partner_id: p.id, actor: 'admin', kind: body.action, message: body.action === 'approve' ? 'Partner approved; portal login created' : 'Partner password reset' });
    // The password is returned once so the admin can send it to the partner; it is not stored anywhere.
    return json({ ok: true, login_mobile: p.phone, temp_password: password });
  }
  if (body.action === 'suspend' || body.action === 'reject') {
    const status = body.action === 'suspend' ? 'suspended' : 'rejected';
    await admin.from('partners').update({ status }).eq('id', p.id);
    if (p.user_id && body.action === 'reject') await admin.auth.admin.updateUserById(p.user_id, { ban_duration: '876000h' });
    await admin.from('lead_events').insert({ partner_id: p.id, actor: 'admin', kind: status, message: `Partner ${status}` });
    return json({ ok: true });
  }
  return json({ error: 'Unknown action' }, 400);
});
