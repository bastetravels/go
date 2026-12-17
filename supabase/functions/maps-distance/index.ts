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
const GUEST_LIMIT = 10; // per guest IP per minute
const GUEST_TOTAL = 300; // all guests together, per worker per minute
let guestWindow: number[] = [];
function allowed(user: string, guest = false): boolean {
  const now = Date.now();
  if (guest) {
    guestWindow = guestWindow.filter((t) => now - t < 60_000);
    if (guestWindow.length >= GUEST_TOTAL) return false;
  }
  const list = (hits.get(user) || []).filter((t) => now - t < 60_000);
  if (list.length >= (guest ? GUEST_LIMIT : LIMIT)) { hits.set(user, list); return false; }
  list.push(now);
  if (guest) guestWindow.push(now);
  hits.set(user, list);
  if (hits.size > 5000) hits.clear();
  return true;
}
const cache = new Map<string, { at: number; data: { km: number; minutes: number } }>();
const CACHE_MS = 60 * 60_000;

type Pt = { text?: string; placeId?: string } | string;
// 'new' = Routes API; 'legacy' = the older Directions API. Many existing keys only have the older one enabled.
let mode: 'new' | 'legacy' = 'new';
// deno-lint-ignore no-explicit-any
function legacyPoint(w: any): string { return w.placeId ? `place_id:${w.placeId}` : String(w.address || ''); }
async function legacyRoute(from: { w: unknown }, end: { w: unknown }, mids: { w: unknown }[], key: string) {
  const u = new URL('https://maps.googleapis.com/maps/api/directions/json');
  u.searchParams.set('origin', legacyPoint(from.w));
  u.searchParams.set('destination', legacyPoint(end.w));
  if (mids.length) u.searchParams.set('waypoints', mids.map((m) => legacyPoint(m.w)).join('|'));
  u.searchParams.set('region', 'in');
  u.searchParams.set('units', 'metric');
  u.searchParams.set('key', key);
  // deno-lint-ignore no-explicit-any
  let g: any;
  try { g = await (await fetch(u)).json(); } catch { return { err: 'unreachable' as const }; }
  if (g.status === 'OK') {
    // deno-lint-ignore no-explicit-any
    const legs = (g.routes?.[0]?.legs || []) as any[];
    const m = legs.reduce((a, l) => a + (l.distance?.value || 0), 0);
    const sec = legs.reduce((a, l) => a + (l.duration?.value || 0), 0);
    return m ? { km: Math.max(1, Math.ceil(m / 1000)), minutes: Math.round(sec / 60) } : { err: 'none' as const };
  }
  if (g.status === 'ZERO_RESULTS' || g.status === 'NOT_FOUND') return { err: 'none' as const };
  console.log('routes legacy error', g.status, String(g.error_message || '').slice(0, 200)); // never log the key
  return { err: 'denied' as const };
}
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

  // Signed-in users, and guests looking around before sign-in (Apple 5.1.1): guests get a lower limit per IP address
  // and a shared cap per worker, so a runaway or abusive client cannot use up the Google quota.
  const token = (req.headers.get('Authorization') || '').replace(/^Bearer /, '');
  const sb = createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, { auth: { persistSession: false } });
  const { data: who } = token ? await sb.auth.getUser(token) : { data: null };
  const ip = (req.headers.get('x-forwarded-for') || '').split(',')[0].trim() || 'unknown';
  const caller = who?.user ? who.user.id : `guest:${ip}`;
  const isGuest = !who?.user;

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
  if (!allowed(caller, isGuest)) return json({ error: 'Too many look-ups. Please wait a minute.' }, 429);

  let data: { km: number; minutes: number } | null = null;
  const useLegacy = async () => {
    const r = await legacyRoute(from, end, intermediates, key);
    if (r.km !== undefined) { mode = 'legacy'; return { km: r.km, minutes: r.minutes ?? 0 }; }
    if (r.err === 'none') return 'none' as const;
    mode = 'new';
    return null;
  };
  if (mode === 'new') {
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
    if (res.ok) {
      const r = g.routes?.[0];
      if (!r?.distanceMeters) return json({ error: 'No driving route found between these places.' }, 404);
      data = { km: Math.max(1, Math.ceil(r.distanceMeters / 1000)), minutes: Math.round(parseInt(String(r.duration || '0'), 10) / 60) };
    } else {
      console.log('routes error', res.status, g?.error?.status, (g?.error?.details || []).map((d: { reason?: string }) => d?.reason).filter(Boolean).join(','), String(g?.error?.message || '').slice(0, 160));
      if (res.status === 403) {
        const r = await useLegacy();
        if (r === 'none') return json({ error: 'No driving route found between these places.' }, 404);
        if (r) { data = r; console.log('routes: using the older Directions API for this key'); }
      }
    }
  } else {
    const r = await useLegacy();
    if (r === 'none') return json({ error: 'No driving route found between these places.' }, 404);
    data = r;
  }
  if (!data) return json({ error: 'Could not work out the distance. Please enter it yourself.' }, 502);
  cache.set(ck, { at: Date.now(), data });
  if (cache.size > 500) cache.delete(cache.keys().next().value as string);
  return json({ configured: true, ...data });
});
