#!/usr/bin/env python3
"""Build /partners.html (partner recruitment + application) and /trip.html (customer trip confirmation).

Both reuse the site chrome. The forms call Supabase functions defined in supabase/migrations:
submit_partner_application, trip_lookup, customer_feedback.

    python3 scripts/build_partner_pages.py
"""
import sys
import pathlib

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import build_landing_pages as L  # noqa: E402
import build_seo_pages as S  # noqa: E402

SITE, ROOT = L.SITE, L.ROOT
R5, R7 = L.RATE_5, L.RATE_7
ic = S.ic

FEE = 1  # ₹ per km lead fee, as in app_settings.partner_fee_per_km
RULES_VERSION = '2026-12-15'  # stored with every application; bump when the rules change

# Strict partner rules shown (and accepted) before applying.
RULES = [
    ('Zero alcohol and drugs', 'No driver may drive a Baste Travels trip after consuming alcohol, drugs or any intoxicating substance. '
     'One confirmed case means immediate and permanent removal of the partner.'),
    ('Live GPS tracking is compulsory', 'Every car on a Baste Travels trip must have a working GPS tracker. The car\'s live location is tracked '
     'by Baste Travels for the whole trip and may be shared with the customer and their family.'),
    ('Only legal commercial cars', 'Yellow-plate commercial vehicles with a valid contract-carriage permit, insurance, fitness certificate and PUC. '
     'Copies must be shared before activation and kept valid.'),
    ('Only verified drivers', 'Commercial (badge) driving licence, police verification and ID proof for every driver. No smoking, tobacco or '
     'mobile phone use while driving; speed limits and seat belts always.'),
    ('Fair and honest pricing', 'Charge the customer only the Baste Travels rate the customer was quoted. No extra cash demands, '
     'no route changes without the customer\'s consent.'),
    ('Customer safety and privacy', 'Customer details are for that trip only: never contact a Baste Travels customer for other business, '
     'never share their details. Zero tolerance for misbehaviour, especially with women and children.'),
    ('Honest reporting', 'Call the customer within 30 minutes of accepting and report every trip with the real kilometres. '
     'Every customer is asked to confirm the trip; false reports or repeated poor ratings lead to suspension.'),
    ('Checks and decisions', 'Baste Travels may inspect documents, cars and trips at any time and may suspend or remove a partner for any '
     'violation of these rules. Lead fees are refunded only as described in the refund policy.'),
]
RULES_LINKS = ('<a href="/terms-and-conditions.html" target="_blank">Terms &amp; Conditions</a>, '
               '<a href="/driver-code-of-conduct.html" target="_blank">Driver Code of Conduct</a> and '
               '<a href="/safety-rules.html" target="_blank">Safety Rules</a>')


def rules_box():
    items = ''.join(f'<li><strong>{t}.</strong> {d}</li>' for t, d in RULES)
    return (f'<div class="pf-rules" id="rules" tabindex="0" aria-label="Baste Travels partner rules">'
            f'<p class="pf-rules-h">{ic("shield")} Read before you apply: strict partner rules</p>'
            f'<ol>{items}</ol><p class="pf-rules-f">These rules are in addition to our {RULES_LINKS}.</p></div>')


def partners_page():
    url = f'{SITE}/partners.html'
    title = 'Attach Your Cab with Baste Travels | Outstation Leads for Taxi Owners in Pune'
    desc = (f'Taxi owners and cab operators in Pune and Maharashtra: get verified outstation, airport and corporate trip '
            f'requests from Baste Travels. No monthly fee. Pay only ₹{FEE}/km for trips you accept.')
    form = f'''  <div class="quick-book" id="apply">
    <div class="quick-book-head"><h2>Apply to become a partner</h2><p>We call you within one working day</p></div>
    <form id="partnerForm" novalidate>
      <div class="qb-field"><label for="pf-name">Your name</label><input id="pf-name" required autocomplete="name" placeholder="Full name"></div>
      <div class="qb-field"><label for="pf-business">Business / travels name (optional)</label><input id="pf-business" placeholder="e.g. Shree Travels"></div>
      <div class="qb-field-row">
        <div class="qb-field"><label for="pf-phone">Mobile (WhatsApp)</label><input id="pf-phone" type="tel" inputmode="numeric" required autocomplete="tel" placeholder="10-digit mobile"></div>
        <div class="qb-field"><label for="pf-fleet">Cars you run</label><input id="pf-fleet" type="number" min="1" max="500" value="1"></div>
      </div>
      <div class="qb-field-row">
        <div class="qb-field"><label for="pf-city">City</label><input id="pf-city" value="Pune"></div>
        <div class="qb-field"><label for="pf-area">Base area</label><input id="pf-area" placeholder="e.g. Hadapsar"></div>
      </div>
      <fieldset class="qb-field pf-types"><legend>Vehicle types</legend>
        <label><input type="checkbox" value="5" checked> 5-seater (sedan)</label>
        <label><input type="checkbox" value="7"> 7-seater (SUV / MUV)</label>
        <label><input type="checkbox" value="tempo"> Tempo Traveller</label>
      </fieldset>
      <input id="pf-website" tabindex="-1" autocomplete="off" aria-hidden="true" class="hp">
      {rules_box()}
      <label class="pf-agree"><input type="checkbox" id="pf-agree" required> I have read and accept the Baste Travels partner rules above, the Terms &amp; Conditions, Driver Code of Conduct and Safety Rules. I understand that breaking them means suspension or removal.</label>
      <button type="submit" class="btn btn-primary qb-submit">{ic("handshake")} Apply now</button>
      <p class="qb-note" id="pf-status" aria-live="polite">Commercial (yellow-plate) vehicles only. We verify documents before activation.</p>
    </form>
  </div>'''
    body = L.hero(
        f'{ic("handshake")} Partner programme · Pune &amp; Maharashtra',
        f'Get outstation trips for your cab. <span class="hl">Pay only ₹{FEE}/km.</span>',
        f'Baste Travels brings verified trip requests from Pune and across Maharashtra. You choose the trips you want; '
        f'we take ₹{FEE} per km only for trips you accept. No monthly fee, no commission on your fare.',
        [(f'₹{FEE}/km', 'Lead fee, only on trips you accept'), ('₹0', 'Monthly fee'), (f'₹{R5} / ₹{R7}', 'Customer rate per km'), ('24×7', 'New requests')],
        'WhatsApp the partner team', 'Hi Baste Travels, I want to attach my cab as a partner',
        form,
    ) + L.section('How it works', 'From request to <span class="hl">paid trip</span>', L.steps([
        ('Apply and get verified', 'Share your vehicle and driver documents. Once approved you get your partner login.'),
        ('Add wallet balance', f'Top up your partner wallet online or by UPI. The lead fee is ₹{FEE} per km of the trip.'),
        ('Accept a trip', 'New requests appear in your portal with route, date, car type and distance. Accept to see the customer details.'),
        ('Drive and get paid', f'Call the customer, do the trip and collect the fare directly: ₹{R5}/km (5-seater) or ₹{R7}/km (7-seater) plus tolls and parking.'),
    ])) + L.article(f'''
<h2>Why partner with Baste Travels</h2>
<ul>
<li><strong>Real customers, not leads lists.</strong> Every request comes from a traveller who asked for a cab on bastetravels.com.</li>
<li><strong>You only pay for trips you take.</strong> ₹{FEE}/km, taken from your wallet when you accept. A 185 km Pune to Shirdi trip costs ₹185.</li>
<li><strong>Fair adjustment.</strong> Report the actual kilometres after the trip; the fee is corrected up or down automatically.</li>
<li><strong>Cancellations are refunded</strong> once the customer confirms the trip did not happen.</li>
<li><strong>Your fare, your cash.</strong> The customer pays you directly. Baste Travels never holds your fare.</li>
</ul>
<h2>Partner rules</h2>
<ul>
<li>Commercial permit, insurance, PUC and fitness valid for every car you send.</li>
<li>Drivers with a commercial licence, police verification and no alcohol or smoking on duty.</li>
<li>Charge the customer the Baste Travels rate shown on the website: ₹{R5}/km (5-seater) or ₹{R7}/km (7-seater), 300 km minimum, tolls and parking extra.</li>
<li>Call the customer within 30 minutes of accepting, and report the trip as completed with the kilometres driven.</li>
<li>Every customer is asked to confirm the trip and rate it. Trips not reported, or poor ratings, can lead to suspension.</li>
</ul>
<div class="highlight-box"><p>Read the <a href="/driver-code-of-conduct.html">driver code of conduct</a> and <a href="/safety-rules.html">safety rules</a> that apply to every Baste Travels trip.</p></div>
''') + L.faq([
        ('Is there a joining fee or monthly fee?', 'No. Joining is free and there is no monthly fee. You pay only the lead fee of ₹1 per km for trips you accept.'),
        ('How is the lead fee calculated?', 'Trip kilometres × ₹1. The trip distance is shown before you accept. After the trip, the fee is adjusted to the actual kilometres you report.'),
        ('Who sets the fare?', f'Baste Travels customers are quoted ₹{R5}/km (5-seater) or ₹{R7}/km (7-seater), 300 km minimum, tolls and parking extra. You collect this fare directly from the customer.'),
        ('What if the customer cancels?', 'Mark the trip as cancelled in your portal. We confirm with the customer and refund the lead fee to your wallet.'),
        ('Which documents do I need?', 'RC, commercial permit, insurance, PUC and fitness certificate for each car, and licence with badge plus police verification for each driver.'),
    ]) + L.cta('Ready to get more trips?', 'Apply in two minutes or WhatsApp the partner team.', 'Hi Baste Travels, I want to attach my cab as a partner')
    ld = [{"@context": "https://schema.org", "@type": "Service", "name": "Baste Travels partner programme", "serviceType": "Cab partner programme",
           "url": url, "description": desc, "provider": {"@id": L.BIZ}, "areaServed": [{"@type": "State", "name": "Maharashtra"}]},
          S.faq_ld([('Is there a joining fee or monthly fee?', 'No. Joining is free; you pay only ₹1 per km for trips you accept.')])]
    S.render(url, title, desc, [('Home', f'{SITE}/'), ('Partner with us', url)], body + PARTNER_JS.replace('__RULES_VERSION__', RULES_VERSION), ld, ROOT / 'partners.html')


PARTNER_JS = '''
<style>.tf-q label,.pf-types label{text-transform:none;letter-spacing:0;font-weight:500;font-size:15px;color:var(--text);display:flex;gap:10px;align-items:center;justify-content:flex-start;text-align:left;margin:0}.tf-q input[type=radio],.pf-types input[type=checkbox]{width:18px;height:18px;flex:0 0 18px;margin:0;padding:0;box-shadow:none}.tf-stars label{justify-content:center}.hp{position:absolute;left:-9999px;width:1px;height:1px;opacity:0}.pf-types{border:0;padding:0;display:grid;gap:8px}.pf-types legend{font-size:11px;font-weight:700;letter-spacing:1px;text-transform:uppercase;color:var(--primary-dark);margin-bottom:6px}.pf-types label{display:flex;gap:8px;align-items:center;font-size:15px;color:var(--text)}.pf-rules{max-height:260px;overflow-y:auto;border:1.5px solid #f5a524;background:#fffaf0;border-radius:12px;padding:12px 14px;margin:6px 0 10px;font-size:13px;line-height:1.5;color:var(--text);text-align:left}.pf-rules-h{font-weight:800;color:#93370d;margin:0 0 6px;font-size:14px;display:flex;gap:6px;align-items:center}.pf-rules ol{margin:0;padding-left:18px}.pf-rules li{margin:0 0 6px}.pf-rules-f{margin:6px 0 0;color:var(--text-muted)}.pf-agree{display:flex!important;gap:10px;align-items:flex-start;text-transform:none;letter-spacing:0;font-weight:500;font-size:13px;color:var(--text);text-align:left;margin:0 0 10px;line-height:1.45}.pf-agree input{width:18px;height:18px;flex:0 0 18px;margin:2px 0 0;padding:0;box-shadow:none}</style>
<script src="/assets/js/config.js"></script>
<script>
(function () {
  var f = document.getElementById('partnerForm'); if (!f) return;
  var st = document.getElementById('pf-status');
  f.addEventListener('submit', function (e) {
    e.preventDefault();
    var v = function (id) { return (document.getElementById(id) || {}).value || ''; };
    var phone = v('pf-phone').replace(/\\D/g, '').slice(-10);
    if (!v('pf-name').trim()) { st.textContent = 'Please enter your name.'; return; }
    if (!/^[6-9][0-9]{9}$/.test(phone)) { st.textContent = 'Please enter a valid 10-digit mobile number.'; return; }
    if (!document.getElementById('pf-agree').checked) { st.textContent = 'Please read the partner rules and tick the box to accept them.'; document.getElementById('rules').focus(); return; }
    var types = Array.prototype.map.call(f.querySelectorAll('.pf-types input:checked'), function (c) { return c.value; });
    var btn = f.querySelector('button'); btn.disabled = true; st.textContent = 'Sending…';
    fetch(BT_CONFIG.supabaseUrl + '/rest/v1/rpc/submit_partner_application', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: BT_CONFIG.supabaseKey, Authorization: 'Bearer ' + BT_CONFIG.supabaseKey },
      body: JSON.stringify({ p: { owner_name: v('pf-name'), business_name: v('pf-business'), phone: phone, city: v('pf-city'),
        base_area: v('pf-area'), fleet_size: v('pf-fleet'), vehicle_types: types, website: v('pf-website'), rules_version: '__RULES_VERSION__' } })
    }).then(function (r) { return r.json().then(function (j) { return { ok: r.ok, j: j }; }); })
      .then(function (res) {
        if (!res.ok) throw new Error((res.j && res.j.message) || 'Could not send. Please WhatsApp us.');
        f.innerHTML = '<div class="fare-box"><span class="lbl">Application received</span><span class="val">' +
          (res.j.existing ? 'You have already applied. Our partner team will call you.' : 'Thank you! Our partner team will call you within one working day.') +
          '</span></div>';
        if (window.dataLayer) window.dataLayer.push(['event', 'partner_application']);
      })
      .catch(function (err) { btn.disabled = false; st.textContent = err.message; });
  });
})();
</script>'''


def trip_page():
    url = f'{SITE}/trip.html'
    title = 'Confirm Your Trip | Baste Travels'
    desc = 'Tell us how your Baste Travels trip went. Your answer keeps our partners honest and our service safe.'
    body = '''<section class="page-hero"><div class="container"><h1>How was your <span class="hl">trip</span>?</h1>
<p class="meta">Takes 20 seconds. Your answer is shared only with the Baste Travels team.</p></div></section>
<section><div class="container"><div style="max-width:560px;margin:0 auto">
<p style="margin:0 0 12px;font-size:15px">Booked with your mobile number? <a href="/account/">Log in with OTP</a> to see all your trips.</p>
<div class="quick-book"><form id="tripForm" novalidate>
  <div class="qb-field-row">
    <div class="qb-field"><label for="tf-code">Booking code</label><input id="tf-code" placeholder="BTXXXXXX" autocapitalize="characters" required></div>
    <div class="qb-field"><label for="tf-last4">Last 4 digits of your mobile</label><input id="tf-last4" inputmode="numeric" maxlength="4" required></div>
  </div>
  <div id="tf-trip" class="fare-box" hidden></div>
  <fieldset class="qb-field tf-q"><legend>Did the trip happen?</legend>
    <label><input type="radio" name="done" value="yes"> Yes, the trip happened</label>
    <label><input type="radio" name="done" value="no"> No, nobody came / it did not happen</label>
    <label><input type="radio" name="done" value="cancelled"> I cancelled it</label>
  </fieldset>
  <fieldset class="qb-field tf-q" id="tf-rate"><legend>Rate the driver and car</legend>
    <div class="tf-stars">''' + ''.join(f'<label><input type="radio" name="rating" value="{i}"><span>{i}★</span></label>' for i in range(1, 6)) + '''</div>
  </fieldset>
  <div class="qb-field"><label for="tf-comment">Anything we should know? (optional)</label><textarea id="tf-comment" rows="3" maxlength="1000"></textarea></div>
  <button class="btn btn-primary qb-submit" type="submit">Send</button>
  <p class="qb-note" id="tf-status" aria-live="polite"></p>
</form></div></div></div></section>
<style>.tf-q label,.pf-types label{text-transform:none;letter-spacing:0;font-weight:500;font-size:15px;color:var(--text);display:flex;gap:10px;align-items:center;justify-content:flex-start;text-align:left;margin:0}.tf-q input[type=radio],.pf-types input[type=checkbox]{width:18px;height:18px;flex:0 0 18px;margin:0;padding:0;box-shadow:none}.tf-stars label{justify-content:center}.tf-q{border:0;padding:0;display:grid;gap:8px}.tf-q legend{font-size:11px;font-weight:700;letter-spacing:1px;text-transform:uppercase;color:var(--primary-dark);margin-bottom:6px}
.tf-q label{display:flex;gap:8px;align-items:center;font-size:15px}.tf-stars{display:flex;gap:8px;flex-wrap:wrap}.tf-stars label{border:1.5px solid var(--border);border-radius:10px;padding:8px 12px;cursor:pointer}
.tf-stars input{position:absolute;opacity:0}.tf-stars label:has(input:checked){background:var(--primary);color:#fff;border-color:var(--primary)}
textarea{width:100%;font:inherit;border:1px solid var(--border);border-radius:10px;padding:10px}</style>
<script src="/assets/js/config.js"></script>
<script>
(function () {
  var q = new URLSearchParams(location.search), f = document.getElementById('tripForm'), st = document.getElementById('tf-status');
  var code = document.getElementById('tf-code'), last4 = document.getElementById('tf-last4'), box = document.getElementById('tf-trip');
  if (q.get('c')) code.value = q.get('c').toUpperCase();
  var rpc = function (fn, args) {
    return fetch(BT_CONFIG.supabaseUrl + '/rest/v1/rpc/' + fn, { method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: BT_CONFIG.supabaseKey, Authorization: 'Bearer ' + BT_CONFIG.supabaseKey },
      body: JSON.stringify(args) }).then(function (r) { return r.json().then(function (j) { if (!r.ok) throw new Error(j.message || 'Something went wrong'); return j; }); });
  };
  var look = function () {
    if (!/^BT[A-Z0-9]{6}$/.test(code.value.trim().toUpperCase()) || !/^\\d{4}$/.test(last4.value)) return;
    rpc('trip_lookup', { p_code: code.value.trim(), p_phone_last4: last4.value }).then(function (t) {
      if (t && t.blocked) { box.hidden = false; box.textContent = 'Too many tries. Please call Baste Travels on +91 75079 58364.'; return; }
      if (!t) { box.hidden = false; box.textContent = 'Booking not found. Check the code and the last 4 digits.'; return; }
      box.hidden = false; box.textContent = t.pickup + ' → ' + t.dropoff + (t.travel_date ? ' · ' + t.travel_date : '') + (t.answered ? ' · already answered, you can update it' : '');
    }).catch(function () {});
  };
  code.addEventListener('change', look); last4.addEventListener('input', look);
  f.addEventListener('submit', function (e) {
    e.preventDefault();
    var done = (f.querySelector('input[name=done]:checked') || {}).value, rating = (f.querySelector('input[name=rating]:checked') || {}).value;
    if (!done) { st.textContent = 'Please tell us whether the trip happened.'; return; }
    st.textContent = 'Sending…';
    rpc('customer_feedback', { p_code: code.value.trim(), p_phone_last4: last4.value, p_trip_done: done, p_rating: rating ? +rating : null,
      p_comment: document.getElementById('tf-comment').value })
      .then(function (r) { if (r && r.ok === false) { st.textContent = r.error || 'Booking not found.'; return; } f.innerHTML = '<div class="fare-box"><span class="lbl">Thank you</span><span class="val">Your answer has been recorded.</span></div>'; })
      .catch(function (err) { st.textContent = err.message; });
  });
})();
</script>'''
    head_crumbs = [('Home', f'{SITE}/'), ('Confirm your trip', url)]
    S.render(url, title, desc, head_crumbs, body, [], ROOT / 'trip.html')
    p = ROOT / 'trip.html'
    p.write_text(p.read_text(encoding='utf-8').replace('<meta name="robots" content="index, follow, max-snippet:-1, max-image-preview:large">',
                                                       '<meta name="robots" content="noindex, follow">'), encoding='utf-8')


if __name__ == '__main__':
    partners_page()
    trip_page()
    print('built /partners.html and /trip.html')
