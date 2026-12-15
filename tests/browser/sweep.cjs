const { chromium } = require('playwright');
const path = require('path'), fs = require('fs'), http = require('http');
const ROOT = path.resolve(__dirname, '../..'), UMD = fs.readFileSync(require.resolve('@supabase/supabase-js/dist/umd/supabase.js'));
const types = { '.html': 'text/html', '.js': 'application/javascript', '.css': 'text/css', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.ico': 'image/x-icon', '.woff2': 'font/woff2' };
const srv = http.createServer((q, r) => { let p = decodeURIComponent(q.url.split('?')[0]); if (p.endsWith('/')) p += 'index.html'; const f = path.join(ROOT, p);
  if (!f.startsWith(ROOT) || !fs.existsSync(f)) { r.writeHead(404); return r.end('nf'); } r.writeHead(200, { 'Content-Type': types[path.extname(f)] || 'application/octet-stream' }); r.end(fs.readFileSync(f)); }).listen(8081);
const pages = fs.readdirSync(ROOT).filter((f) => f.endsWith('.html')).map((f) => '/' + f)
  .concat(fs.readdirSync(ROOT).filter((d) => fs.existsSync(path.join(ROOT, d, 'index.html'))).map((d) => '/' + d + '/'));
const tok = Buffer.from('{"alg":"HS256"}').toString('base64url') + '.' + Buffer.from(JSON.stringify({ sub: 'u1', exp: 9999999999, role: 'authenticated' })).toString('base64url') + '.x';
const session = { access_token: tok, token_type: 'bearer', expires_in: 3600, expires_at: 9999999999, refresh_token: 'r', user: { id: 'u1', aud: 'authenticated', role: 'authenticated', email: 'owner@gmail.com', app_metadata: {}, user_metadata: {} } };
const DATA = {
  is_admin: true, admin_stats: { leads_today: 1, leads_7d: 3, leads_30d: 3, assigned_30d: 1, completed_30d: 0, open_unassigned: 2, flagged: 0, fees_today: 0, fees_30d: 450, topups_30d: 1000, partners_approved: 1, partners_pending: 2, wallets_total: 550, followups_due: 4, by_source: [{ src: '/pune-to-shirdi-cab.html', n: 2 }], by_day: [{ d: '2026-12-13', n: 1 }, { d: '2026-12-15', n: 2 }] },
  partner_me: { id: 'p1', code: 'BTPA1B2C', business_name: 'Sai Tours and Travels Pune', owner_name: 'Ravi', phone: '9000000001', status: 'approved', wallet_balance: 1250, trips_completed: 4, rating: 4.6, fee_per_km: 1, open_offers: 1 },
  partner_offers: [{ offer_id: 'o1', lead_code: 'BTAB12CD', trip_type: 'Multi-day tour', pickup: 'Kharadi, Pune', dropoff: 'Ganpatipule, Ratnagiri', travel_date: '2026-12-20', travel_time: '06:00', vehicle: '7', passengers: 5, distance_km: 450, est_fare: 8100, fee_amount: 450, expires_at: new Date(Date.now() + 1500000).toISOString() }],
  my_account: { phone: '9876543210', customer: { id: 'c1', name: 'Asha Kulkarni', email: '' }, is_admin: false },
  customer_trips: [{ lead_id: 'l1', code: 'BTAB12CD', pickup: 'Kharadi, Pune', dropoff: 'Ganpatipule, Ratnagiri', travel_date: '2026-12-20', trip_type: 'Multi-day tour', vehicle: '7', passengers: 5, stage: 'confirmed', partner_name: 'Sai Tours and Travels Pune', partner_phone: '9000000001' }],
};
const leadRow = { id: 'l1', code: 'BTAB12CD', name: 'Asha Kulkarni', phone: '9876543210', pickup: 'Kharadi, Pune', dropoff: 'Ganpatipule, Ratnagiri', travel_date: '2026-12-20', vehicle: '7', distance_km: 450, status: 'unassigned', flagged: false, created_at: '2026-12-15T10:00:00Z', source_page: '/pune-to-ratnagiri-cab.html', partners: null, utm: {} };
async function mock(pg, signedIn) {
  await pg.route('https://cdn.jsdelivr.net/**', (r) => r.fulfill({ body: UMD, contentType: 'application/javascript' }));
  await pg.route(/googletagmanager|google-analytics|checkout\.razorpay|fonts\.googleapis|fonts\.gstatic/, (r) => r.fulfill({ body: '' }));
  await pg.route('https://dkzydorfhberrecvpzqs.supabase.co/**', (r) => {
    const u = new URL(r.request().url()), J = (o) => r.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(o) });
    const fn = u.pathname.split('/').pop();
    if (u.pathname.startsWith('/rest/v1/rpc/')) return J(DATA[fn] ?? []);
    if (u.pathname === '/rest/v1/leads') return J([leadRow]);
    if (u.pathname === '/rest/v1/partners') return J([{ id: 'p1', code: 'BTPA1B2C', owner_name: 'Ravi', business_name: 'Sai Tours and Travels Pune', phone: '9000000001', city: 'Pune', base_area: 'Hadapsar', vehicle_types: ['5', '7'], wallet_balance: 1250, status: 'approved', trips_completed: 4, rating_sum: 18, rating_count: 4 }]);
    if (u.pathname === '/rest/v1/followups') return J([{ id: 'f1', kind: 'new_lead', due_at: '2026-12-15T10:00:00Z', note: '', leads: leadRow, partners: null }]);
    return J([]);
  });
  if (signedIn) await pg.addInitScript((s) => localStorage.setItem('sb-dkzydorfhberrecvpzqs-auth-token', JSON.stringify(s)), session);
}
(async () => {
  const b = await chromium.launch(); const bad = []; let n = 0;
  for (const w of [360, 768, 1280]) {
    const ctx = await b.newContext({ viewport: { width: w, height: 800 }, serviceWorkers: 'block' });
    for (const p of pages) {
      const pg = await ctx.newPage(); const errs = []; pg.on('pageerror', (e) => errs.push(e.message));
      await mock(pg, /\/(admin|partner|account)\//.test(p));
      await pg.goto('http://localhost:8081' + p, { waitUntil: 'load' }); await pg.waitForTimeout(p.match(/\/(admin|partner|account)\//) ? 900 : 150);
      const o = await pg.evaluate(() => { const W = document.documentElement.clientWidth; const wide = [...document.querySelectorAll('body *')].filter((e) => { const r = e.getBoundingClientRect(); return r.width > 0 && r.right > W + 2 && getComputedStyle(e).position !== 'fixed'; }).slice(0, 3).map((e) => e.tagName + '.' + (e.className || '').toString().slice(0, 30)); return { sw: document.documentElement.scrollWidth, W, wide }; });
      n++;
      if (o.sw > o.W + 1 || errs.length) bad.push(`${w}px ${p}: scrollWidth ${o.sw}>${o.W} ${o.wide.join(' ')} ${errs.join(';').slice(0, 120)}`);
      if (w === 360 && /\/(admin|partner|account)\/$/.test(p)) await pg.screenshot({ path: path.join(__dirname, 'out-m' + p.replace(/\//g, '_') + '.png') });
      await pg.close();
    }
    await ctx.close();
  }
  await b.close(); srv.close();
  console.log(`checked ${n} page views (${pages.length} pages × 3 widths)`); console.log(bad.length ? bad.join('\n') : 'NO OVERFLOW, NO JS ERRORS');
})().catch((e) => { console.error(e); process.exit(1); });
