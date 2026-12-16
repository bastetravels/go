// Place suggestions for the Baste Travels phone app (pickup, drop and stop fields).
// Google Places API (New) Autocomplete, biased to India, billed per session (the app sends one session token
// per field while the customer types). The Google key lives ONLY in the edge secret GOOGLE_MAPS_API_KEY.
// No secret -> { configured: false } and the app falls back to plain typing. No tables are touched.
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

// per-user rate limit and a small answer cache (per edge worker; good enough to stop runaway typing loops)
const LIMIT = 60; // requests per user per minute
const hits = new Map<string, number[]>();
function allowed(user: string): boolean {
  const now = Date.now();
  const list = (hits.get(user) || []).filter((t) => now - t < 60_000);
  if (list.length >= LIMIT) { hits.set(user, list); return false; }
  list.push(now);
  hits.set(user, list);
  if (hits.size > 5000) hits.clear();
  return true;
}
const cache = new Map<string, { at: number; data: unknown }>();
const CACHE_MS = 10 * 60_000;

Deno.serve(async (req) => {
  const h = cors(req);
  const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...h, 'Content-Type': 'application/json' } });
  if (req.method === 'OPTIONS') return new Response('ok', { headers: h });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);

  // signed-in app users only (the gateway checks the JWT; this rejects the bare public key)
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data: who } = await sb.auth.getUser(token);
  if (!who?.user) return json({ error: 'Please sign in again.' }, 401);

  const key = Deno.env.get('GOOGLE_MAPS_API_KEY');
  if (!key) return json({ configured: false, suggestions: [] });

  let body: { input?: string; sessionToken?: string };
  try { body = await req.json(); } catch { return json({ error: 'Bad request' }, 400); }
  const input = String(body.input || '').trim().slice(0, 120);
  const session = String(body.sessionToken || '').replace(/[^A-Za-z0-9_-]/g, '').slice(0, 64);
  if (input.length < 2) return json({ configured: true, suggestions: [] });
  if (!allowed(who.user.id)) return json({ error: 'Too many searches. Please wait a minute.' }, 429);

  const ck = input.toLowerCase();
  const hit = cache.get(ck);
  if (hit && Date.now() - hit.at < CACHE_MS) return json({ configured: true, suggestions: hit.data, cached: true });

  let res: Response;
  try {
    res = await fetch('https://places.googleapis.com/v1/places:autocomplete', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Goog-Api-Key': key },
      body: JSON.stringify({
        input,
        ...(session ? { sessionToken: session } : {}),
        includedRegionCodes: ['in'],
        regionCode: 'in',
        languageCode: 'en',
        // soft bias towards Maharashtra (Pune), still returns all of India
        locationBias: { circle: { center: { latitude: 18.5204, longitude: 73.8567 }, radius: 50000 } },
      }),
    });
  } catch {
    return json({ error: 'Place search is not reachable right now.' }, 502);
  }
  const g = await res.json().catch(() => ({}));
  if (!res.ok) {
    console.log('places error', res.status, g?.error?.status, (g?.error?.details || []).map((d: { reason?: string }) => d?.reason).filter(Boolean).join(','), String(g?.error?.message || '').slice(0, 160)); // never log the key
    return json({ error: 'Place search is not available right now.' }, 502);
  }
  // deno-lint-ignore no-explicit-any
  const suggestions = (g.suggestions || []).filter((s: any) => s.placePrediction).slice(0, 6).map((s: any) => {
    const p = s.placePrediction;
    return {
      placeId: p.placeId,
      text: p.text?.text || '',
      main: p.structuredFormat?.mainText?.text || p.text?.text || '',
      secondary: p.structuredFormat?.secondaryText?.text || '',
    };
  });
  cache.set(ck, { at: Date.now(), data: suggestions });
  if (cache.size > 500) cache.delete(cache.keys().next().value as string);
  return json({ configured: true, suggestions });
});
