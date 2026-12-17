// "Use my location" for the Baste Travels phone app: turns the phone's GPS coordinates into a readable address
// (Google Geocoding API, reverse). The Google key lives ONLY in the edge secret GOOGLE_MAPS_API_KEY.
// Signed-in app users only. No secret -> { configured: false } and the app keeps manual entry. No tables are touched.
// The coordinates are not stored or logged.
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

const LIMIT = 20; // requests per user per minute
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

// deno-lint-ignore no-explicit-any
type G = any;
const pick = (comps: G[], type: string) => comps.find((c: G) => (c.types || []).includes(type))?.long_name || '';

Deno.serve(async (req) => {
  const h = cors(req);
  const json = (b: unknown, s = 200) => new Response(JSON.stringify(b), { status: s, headers: { ...h, 'Content-Type': 'application/json' } });
  if (req.method === 'OPTIONS') return new Response('ok', { headers: h });
  if (req.method !== 'POST') return json({ error: 'POST only' }, 405);

  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data: who } = await sb.auth.getUser(token);
  if (!who?.user) return json({ error: 'Please sign in again.' }, 401);

  const key = Deno.env.get('GOOGLE_MAPS_API_KEY');
  if (!key) return json({ configured: false });

  let body: { lat?: number; lng?: number };
  try { body = await req.json(); } catch { return json({ error: 'Bad request' }, 400); }
  const lat = Number(body.lat), lng = Number(body.lng);
  // India only (with a margin); anything else is a bad reading
  if (!Number.isFinite(lat) || !Number.isFinite(lng) || lat < 5 || lat > 38 || lng < 66 || lng > 99) {
    return json({ configured: true, error: 'Your location could not be read. Please type the place.' }, 400);
  }
  if (!allowed(who.user.id)) return json({ error: 'Too many requests. Please wait a minute.' }, 429);

  const u = new URL('https://maps.googleapis.com/maps/api/geocode/json');
  u.searchParams.set('latlng', `${lat.toFixed(6)},${lng.toFixed(6)}`);
  u.searchParams.set('language', 'en');
  u.searchParams.set('region', 'in');
  u.searchParams.set('key', key);
  let g: G;
  try { g = await (await fetch(u, { signal: AbortSignal.timeout(8000) })).json(); } catch {
    return json({ error: 'Location lookup is not reachable right now.' }, 502);
  }
  if (g.status !== 'OK' || !Array.isArray(g.results) || !g.results.length) {
    console.log('geocode error', g.status, String(g.error_message || '').slice(0, 200)); // never log the key or the coordinates
    return json({ configured: true, error: 'We could not find an address here. Please type the place.' }, 502);
  }
  // prefer a street-level result, skip plus codes
  const r = g.results.find((x: G) => !(x.types || []).includes('plus_code')) || g.results[0];
  const comps = r.address_components || [];
  const area = pick(comps, 'sublocality_level_1') || pick(comps, 'sublocality') || pick(comps, 'neighborhood');
  const city = pick(comps, 'locality') || pick(comps, 'administrative_area_level_2');
  const address = String(r.formatted_address || '').replace(/^[A-Z0-9]{4}\+[A-Z0-9]{2,3},?\s*/, '').slice(0, 200);
  return json({ configured: true, address, placeId: r.place_id || '', short: [area, city].filter(Boolean).join(', ') });
});
