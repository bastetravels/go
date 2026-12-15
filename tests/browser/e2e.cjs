// Browser checks for the new login pages, with the Supabase backend mocked (no real data touched).
const { chromium } = require('playwright');
const path = require('path'), fs = require('fs'), http = require('http');
const ROOT = path.resolve(__dirname, '../..'), UMD = fs.readFileSync(require.resolve('@supabase/supabase-js/dist/umd/supabase.js'));
const types = { '.html': 'text/html', '.js': 'application/javascript', '.css': 'text/css', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon', '.woff2': 'font/woff2' };
const srv = http.createServer((q, r) => {
  let p = decodeURIComponent(q.url.split('?')[0]); if (p.endsWith('/')) p += 'index.html';
  const f = path.join(ROOT, p);
  if (!f.startsWith(ROOT) || !fs.existsSync(f)) { r.writeHead(404); return r.end('nf'); }
  r.writeHead(200, { 'Content-Type': types[path.extname(f)] || 'application/octet-stream' }); r.end(fs.readFileSync(f));
}).listen(8080);
let fails = 0; const ok = (c, m) => { console.log((c ? 'PASS ' : 'FAIL ') + m); if (!c) fails++; };
const tok = Buffer.from(JSON.stringify({ alg: 'HS256' })).toString('base64url') + '.' + Buffer.from(JSON.stringify({ sub: 'u1', exp: 9999999999, role: 'authenticated' })).toString('base64url') + '.x';
const session = { access_token: tok, token_type: 'bearer', expires_in: 3600, expires_at: 9999999999, refresh_token: 'r', user: { id: 'u1', aud: 'authenticated', role: 'authenticated', email: '9876543210@m.bastetravels.com', app_metadata: {}, user_metadata: {}, created_at: '2026-12-15T00:00:00Z' } };

async function page(browser, otpMode, calls) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const pg = await ctx.newPage();
  const errors = []; pg.on('pageerror', (e) => errors.push(e.message));
  await pg.route('https://cdn.jsdelivr.net/**', (r) => r.fulfill({ body: UMD, contentType: 'application/javascript' }));
  await pg.route('https://www.googletagmanager.com/**', (r) => r.fulfill({ body: '' }));
  await pg.route('https://dkzydorfhberrecvpzqs.supabase.co/**', async (r) => {
    const u = new URL(r.request().url()); const b = r.request().postDataJSON ? (() => { try { return r.request().postDataJSON(); } catch { return null; } })() : null;
    calls.push(u.pathname + ' ' + JSON.stringify(b));
    const J = (o, s = 200) => r.fulfill({ status: s, contentType: 'application/json', body: JSON.stringify(o) });
    if (u.pathname === '/functions/v1/auth-otp') {
      if (otpMode === 'off') return J({ error: 'otp_unavailable' }, 503);
      if (b.action === 'send') return J({ ok: true, expires_in: 300, resend_in: 60 });
      if (b.code === '111111') return J({ error: 'Wrong code. 4 tries left.' }, 401);
      return J({ ok: true, token_hash: 'th' });
    }
    if (u.pathname === '/auth/v1/verify') return J(session);
    if (u.pathname === '/auth/v1/logout') return r.fulfill({ status: 204 });
    if (u.pathname === '/rest/v1/rpc/my_account') return J({ phone: '9876543210', customer: { id: 'c1', name: 'Asha Kulkarni', email: '' }, partner_status: null, is_admin: false });
    if (u.pathname === '/rest/v1/rpc/customer_trips') return J([
      { lead_id: 'l1', code: 'BTAB12CD', pickup: 'Pune', dropoff: 'Konkan', travel_date: '2026-12-20', trip_type: 'Multi-day', vehicle: '7', passengers: 5, stage: 'confirmed', partner_name: 'Sai Travels', partner_phone: '9000000001', answered: null, rating: null },
      { lead_id: 'l2', code: 'BTZZ99XY', pickup: 'Pune', dropoff: 'Shirdi', travel_date: null, stage: 'finding', partner_name: null, partner_phone: null, answered: null }]);
    if (u.pathname === '/rest/v1/rpc/customer_confirm_trip') return J({ ok: true });
    if (u.pathname === '/rest/v1/rpc/trip_lookup') return J({ blocked: true });
    return J({});
  });
  return { ctx, pg, errors };
}

(async () => {
  const browser = await chromium.launch();
  // 1. customer: send → wrong code → right code → trips → feedback
  let calls = []; let { ctx, pg, errors } = await page(browser, 'on', calls);
  await pg.goto('http://localhost:8080/account/');
  await pg.fill('#otp-m', '98765 43210'); await pg.click('[data-go]');
  await pg.waitForSelector('#otp-c');
  ok(await pg.textContent('.login') .then((t) => t.includes('+91 9876543210')), 'code step shows the number');
  ok(/Resend in \d+s/.test(await pg.textContent('[data-resend]')), 'resend countdown');
  await pg.fill('#otp-c', '111111');
  await pg.waitForSelector('.msg'); ok((await pg.textContent('.msg')).includes('Wrong code'), 'wrong code message');
  await pg.fill('#otp-c', '424242');
  await pg.waitForSelector('.trip');
  ok((await pg.textContent('.hero')).includes('Hello, Asha'), 'greets customer');
  ok((await pg.locator('.trip').count()) === 2, 'two trips listed');
  ok((await pg.textContent('.trip >> nth=0')).includes('Sai Travels'), 'partner shown when confirmed');
  ok((await pg.textContent('.trip >> nth=1')).includes('matching your trip'), 'finding text');
  await pg.screenshot({ path: path.join(__dirname, 'out-account.png'), fullPage: true });
  await pg.click('form[data-fb] label:has-text("Yes")'); await pg.click('form[data-fb] .stars label >> nth=4'); await pg.click('form[data-fb] button');
  await pg.waitForTimeout(400);
  ok(calls.some((c) => c.includes('customer_confirm_trip') && c.includes('"p_rating":5') && c.includes('"p_trip_done":"yes"')), 'feedback sent');
  ok(calls.some((c) => c.includes('auth-otp') && c.includes('"phone":"9876543210"') && c.includes('"purpose":"customer"')), 'phone normalised');
  ok(errors.length === 0, 'no page errors (account) ' + errors.join('; '));
  await ctx.close();

  // 2. partner: OTP off → password form
  calls = []; ({ ctx, pg, errors } = await page(browser, 'off', calls));
  await pg.goto('http://localhost:8080/partner/');
  await pg.fill('#otp-m', '9876543210'); await pg.click('[data-go]');
  await pg.waitForSelector('#lp');
  ok(true, 'partner falls back to password while OTP is off');
  await ctx.close();
  // 2b. partner: password link works
  calls = []; ({ ctx, pg, errors } = await page(browser, 'on', calls));
  await pg.goto('http://localhost:8080/partner/');
  await pg.click('#pwlogin'); await pg.waitForSelector('#lp'); ok(true, 'password link');
  ok(errors.length === 0, 'no page errors (partner) ' + errors.join('; '));
  await ctx.close();

  // 3. booking page: pay box is a working link, no errors
  ({ ctx, pg, errors } = await page(browser, 'on', []));
  await pg.goto('http://localhost:8080/booking.html');
  ok(await pg.locator('a[href="https://razorpay.me/@bastetravels"]').count() >= 1, 'booking pay link');
  ok(await pg.locator('#razorpayPayBtn').count() === 0, 'broken pay button gone');
  ok(errors.length === 0, 'no page errors (booking) ' + errors.join('; '));
  // existing enquiry form: saves the lead and fires the Google Ads conversion, then hands off to WhatsApp
  const bcalls = [];
  pg.on('request', (q) => { if (q.url().includes('googletagmanager') || q.url().includes('/rpc/submit_lead')) bcalls.push(q.url()); });
  await pg.evaluate(() => { window.__ads = []; const g = window.gtag; window.gtag = function () { window.__ads.push(Array.from(arguments)); return g && g.apply(this, arguments); }; window.open = () => null; });
  await pg.selectOption('#qb-type', { index: 1 });
  await pg.fill('#qb-from', 'Pune (Kharadi)'); await pg.fill('#qb-to', 'Shirdi');
  await pg.fill('#qb-date', '2026-12-28'); await pg.fill('#qb-phone', '9876543210'); await pg.fill('#qb-name', 'Test');
  await pg.click('#quickBookForm button[type=submit]'); await pg.waitForTimeout(800);
  ok(bcalls.some((u) => u.includes('/rpc/submit_lead')), 'enquiry saved via submit_lead');
  const ads = await pg.evaluate(() => (window.dataLayer || []).map((a) => Array.from(a)).filter((a) => a[0] === 'event' && a[1] === 'conversion').map((a) => a[2].send_to));
  ok(ads.length >= 1 && /^AW-18615210156\//.test(ads[0]), 'Google Ads conversion fired: ' + ads.join(','));
  await ctx.close();

  // 4. trip page: blocked message
  ({ ctx, pg, errors } = await page(browser, 'on', []));
  await pg.goto('http://localhost:8080/trip.html?c=BTAB12CD');
  await pg.fill('#tf-last4', '1234'); await pg.waitForTimeout(500);
  ok((await pg.textContent('#tf-trip')).includes('Too many tries'), 'trip page shows block');
  await ctx.close();

  await browser.close(); srv.close();
  console.log(fails ? `${fails} FAILED` : 'ALL PASSED'); process.exit(fails ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
