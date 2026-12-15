// Mobile number + 6-digit OTP login for customers and partners.
//   POST {action:"send",   phone, purpose}        → texts a code (same answer whether or not the number has an account)
//   POST {action:"verify", phone, purpose, code}  → {token_hash}; the browser then calls supabase.auth.verifyOtp({type:'magiclink', token_hash})
// Roles are decided here from the database (partners/customers), never from the browser.
// Deployed with verify_jwt = false: callers are not signed in yet. Codes are stored only as HMAC hashes.
import { createClient } from 'npm:@supabase/supabase-js@2.45.4';
import { pickProvider } from './sms.ts';

// website + the Baste Travels app (Capacitor serves it from https://localhost on Android, capacitor://localhost on iOS)
const ALLOWED = ['https://bastetravels.com', 'https://www.bastetravels.com', 'https://localhost', 'capacitor://localhost',
  'http://localhost:8080', 'http://127.0.0.1:8080', 'http://localhost:5173'];
const PURPOSES = ['customer', 'partner'];  // 'fleet' and 'driver' arrive with Phase 5
const TTL_SECONDS = 300;

function cors(req: Request) {
  const o = req.headers.get('Origin') || '';
  return {
    'Access-Control-Allow-Origin': ALLOWED.includes(o) ? o : ALLOWED[0],
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Vary': 'Origin',
  };
}

async function hmac(secret: string, msg: string): Promise<string> {
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const sig = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(msg));
  return Array.from(new Uint8Array(sig), (b) => b.toString(16).padStart(2, '0')).join('');
}

function sixDigits(): string {
  // rejection sampling: uniform 000000–999999
  const buf = new Uint32Array(1);
  for (;;) { crypto.getRandomValues(buf); if (buf[0] < 4_294_000_000) return String(buf[0] % 1_000_000).padStart(6, '0'); }
}

const phone10 = (v: unknown) => String(v ?? '').replace(/\D/g, '').slice(-10);

Deno.serve(async (req) => {
  const h = cors(req);
  const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...h, 'Content-Type': 'application/json' } });
  if (req.method === 'OPTIONS') return new Response('ok', { headers: h });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);

  let body: { action?: string; phone?: string; purpose?: string; code?: string };
  try { body = await req.json(); } catch { return json({ error: 'Bad request' }, 400); }
  const phone = phone10(body.phone);
  const purpose = String(body.purpose || 'customer');
  if (!/^[6-9]\d{9}$/.test(phone)) return json({ error: 'Please enter a valid 10-digit mobile number.' }, 400);
  if (!PURPOSES.includes(purpose)) return json({ error: 'Bad request' }, 400);

  const env = (k: string) => Deno.env.get(k);
  const db = createClient(env('SUPABASE_URL')!, env('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const pepper = env('OTP_PEPPER') || env('SUPABASE_SERVICE_ROLE_KEY')!;
  const rpc = async (fn: string, args: Record<string, unknown>) => {
    const { data, error } = await db.rpc(fn, args);
    if (error) throw new Error(`${fn}: ${error.message}`);
    return data;
  };

  try {
    if (body.action === 'send') {
      const sms = pickProvider(env);
      if (!sms) return json({ error: 'otp_unavailable', message: 'OTP login is not switched on yet.' }, 503);
      const ip = (req.headers.get('x-forwarded-for') || '').split(',')[0].trim() || 'unknown';
      const ipOk = await rpc('rate_hit', { p_key: 'otpip:' + ip, p_max: 30, p_window: '1 hour' });
      if (!ipOk) return json({ error: 'Too many requests. Please try again later.' }, 429);
      const code = sixDigits();
      const made = await rpc('otp_create', { p_phone: phone, p_purpose: purpose, p_code_hash: await hmac(pepper, `${phone}:${purpose}:${code}`), p_ttl_seconds: TTL_SECONDS });
      if (!made?.ok) {
        if (made?.error === 'cooldown') return json({ error: `Please wait ${made.retry_in} seconds before asking for a new code.`, retry_in: made.retry_in }, 429);
        if (made?.error === 'too_many') return json({ error: 'Too many codes for this number. Please try again in an hour.' }, 429);
        return json({ error: 'Please enter a valid 10-digit mobile number.' }, 400);
      }
      const sent = await sms.sendOtp(phone, code);
      await rpc('otp_mark_sent', { p_id: made.id, p_provider: sent.provider, p_ref: sent.ok ? sent.ref : `error: ${sent.error}`, p_ok: sent.ok });
      if (!sent.ok) return json({ error: 'We could not send the SMS right now. Please try again or WhatsApp us.' }, 502);
      return json({ ok: true, expires_in: TTL_SECONDS, resend_in: 60 });
    }

    if (body.action === 'verify') {
      const code = String(body.code || '').replace(/\D/g, '');
      if (code.length !== 6) return json({ error: 'Enter the 6-digit code.' }, 400);
      const chk = await rpc('otp_check', { p_phone: phone, p_purpose: purpose, p_code_hash: await hmac(pepper, `${phone}:${purpose}:${code}`) });
      if (!chk?.ok) {
        const msg = chk?.error === 'wrong' ? `Wrong code. ${chk.tries_left} ${chk.tries_left === 1 ? 'try' : 'tries'} left.`
          : chk?.error === 'locked' ? 'Too many wrong tries. Please ask for a new code.'
          : 'This code has expired. Please ask for a new code.';
        return json({ error: msg }, 401);
      }

      const who = await rpc('identity_for_phone', { p_phone: phone });
      if (purpose === 'partner' && !['approved', 'suspended'].includes(who?.partner_status)) {
        await rpc('auth_log', { p_phone: phone, p_purpose: purpose, p_event: 'refused', p_detail: 'not an active partner' });
        return json({ error: 'This number is not an approved Baste Travels partner. Apply at bastetravels.com/partners.html' }, 403);
      }

      let userId: string | null = who?.user_id ?? null;
      let email = '';
      if (userId) {
        const { data, error } = await db.auth.admin.getUserById(userId);
        if (error || !data?.user?.email) throw new Error('user lookup failed');
        const bannedUntil = (data.user as { banned_until?: string }).banned_until;
        if (bannedUntil && new Date(bannedUntil) > new Date()) return json({ error: 'This account is blocked. Please call Baste Travels.' }, 403);
        email = data.user.email;
      } else {
        email = `${phone}@m.bastetravels.com`;
        const { data, error } = await db.auth.admin.createUser({ email, email_confirm: true, user_metadata: { phone } });
        if (error) {
          userId = await rpc('auth_user_by_email', { p_email: email });   // created by an earlier, interrupted login
          if (!userId) throw new Error('create user failed');
        } else userId = data.user.id;
      }

      await rpc('identity_login', { p_phone: phone, p_user: userId, p_purpose: purpose });
      const { data: link, error: le } = await db.auth.admin.generateLink({ type: 'magiclink', email });
      if (le || !link?.properties?.hashed_token) throw new Error('session link failed');
      return json({ ok: true, token_hash: link.properties.hashed_token });
    }

    return json({ error: 'Bad request' }, 400);
  } catch (e) {
    console.error('auth-otp', body.action, e instanceof Error ? e.message : e);
    return json({ error: 'Something went wrong. Please try again.' }, 500);
  }
});
