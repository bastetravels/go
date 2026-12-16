// Driving distance for the Baste Travels phone app trip form: Google Routes API (computeRoutes).
// Body: { origin, destination, stops?: [], roundTrip?: bool } where each point is { text, placeId? } or a string.
// Returns { configured: true, km, minutes } — km rounded up, used only to pre-fill the editable "Approx. km" field.
// The Google key lives ONLY in the edge secret GOOGLE_MAPS_API_KEY. No secret -> { configured: false }.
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

const LIMIT = 20; // route look-ups per user per minute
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
const cache = new Map<string, { at: number; data: { km: number; minutes: number } }>();
const CACHE_MS = 60 * 60_000;

type Pt = { text?: string; placeId?: string } | string;
function waypoint(p: Pt) {
  const o = typeof p === 'string' ? { text: p } : p || {};
  const placeId = String(o.placeId || '').replace(/[^A-Za-z0-9_-]/g, '').slice(0, 300);
  const text = String(o.text || '').trim().slice(0, 200);
  if (placeId) return { w: { placeId }, k: 'id:' + placeId };
  if (text.length >= 2) return { w: { address: text }, k: 'tx:' + text.toLowerCase() };
  return null;
}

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

  let body: { origin?: Pt; destination?: Pt; stops?: Pt[]; roundTrip?: boolean };
  try { body = await req.json(); } catch { return json({ error: 'Bad request' }, 400); }
  const from = waypoint(body.origin as Pt);
  const to = waypoint(body.destination as Pt);
  if (!from || !to) return json({ error: 'Enter both pickup and drop.' }, 400);
  const stops = (Array.isArray(body.stops) ? body.stops : []).slice(0, 10).map(waypoint).filter(Boolean) as { w: unknown; k: string }[];
  const round = Boolean(body.roundTrip);

  // round trip = pickup -> stops -> destination -> back to pickup
  const intermediates = round ? [...stops, to] : stops;
  const end = round ? from : to;
  const ck = [from.k, ...intermediates.map((s) => s.k), end.k].join('|');
  const hit = cache.get(ck);
  if (hit && Date.now() - hit.at < CACHE_MS) return json({ configured: true, ...hit.data, cached: true });
  if (!allowed(who.user.id)) return json({ error: 'Too many look-ups. Please wait a minute.' }, 429);

  let res: Response;
  try {
    res = await fetch('https://routes.googleapis.com/directions/v2:computeRoutes', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Goog-Api-Key': key, 'X-Goog-FieldMask': 'routes.distanceMeters,routes.duration' },
      body: JSON.stringify({
        origin: from.w,
        destination: end.w,
        intermediates: intermediates.map((s) => s.w),
        travelMode: 'DRIVE',
        routingPreference: 'TRAFFIC_UNAWARE',
        units: 'METRIC',
        regionCode: 'in',
        languageCode: 'en',
      }),
    });
  } catch {
    return json({ error: 'Distance service is not reachable right now.' }, 502);
  }
  const g = await res.json().catch(() => ({}));
  if (!res.ok) {
    console.log('routes error', res.status, g?.error?.status, (g?.error?.details || []).map((d: { reason?: string }) => d?.reason).filter(Boolean).join(','), String(g?.error?.message || '').slice(0, 160));
    return json({ error: 'Could not work out the distance. Please enter it yourself.' }, 502);
  }
  const r = g.routes?.[0];
  if (!r?.distanceMeters) return json({ error: 'No driving route found between these places.' }, 404);
  const data = { km: Math.max(1, Math.ceil(r.distanceMeters / 1000)), minutes: Math.round(parseInt(String(r.duration || '0'), 10) / 60) };
  cache.set(ck, { at: Date.now(), data });
  if (cache.size > 500) cache.delete(cache.keys().next().value as string);
  return json({ configured: true, ...data });
});
