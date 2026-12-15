/* Baste Travels: mobile number + 6-digit OTP login (customers and partners).
   BTOtp.mount(el, { sb, purpose: 'customer'|'partner', title, intro, onDone, onUnavailable })
   The code is sent and checked by the auth-otp Edge Function; the browser never sees an API key. */
(function () {
  'use strict';
  function esc(s) { return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) { return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]; }); }

  async function call(body) {
    var r = await fetch(BT_CONFIG.supabaseUrl + '/functions/v1/auth-otp', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', apikey: BT_CONFIG.supabaseKey, Authorization: 'Bearer ' + BT_CONFIG.supabaseKey },
      body: JSON.stringify(body),
    });
    var j = {};
    try { j = await r.json(); } catch (_e) { /* empty */ }
    return { status: r.status, body: j };
  }

  function mount(el, o) {
    var phone = '', timer = null;
    function msg(t, ok) { var m = el.querySelector('[data-msg]'); m.innerHTML = t ? '<div class="msg' + (ok ? ' ok' : '') + '">' + esc(t) + '</div>' : ''; }

    function stepPhone() {
      el.innerHTML = '<div class="login card"><h2>' + esc(o.title) + '</h2>' + (o.intro ? '<p class="muted small">' + o.intro + '</p>' : '') +
        '<form data-f><label class="f" for="otp-m">Mobile number</label><input id="otp-m" type="tel" inputmode="numeric" autocomplete="tel-national" maxlength="14" placeholder="10-digit mobile number" required value="' + esc(phone) + '">' +
        '<div data-msg></div><button class="btn p" style="width:100%;justify-content:center;margin-top:12px" data-go>Send OTP</button></form>' +
        (o.footer || '') + '</div>';
      if (o.onRender) o.onRender(el);
      var f = el.querySelector('[data-f]');
      f.onsubmit = async function (e) {
        e.preventDefault();
        phone = el.querySelector('#otp-m').value.replace(/\D/g, '').slice(-10);
        if (!/^[6-9]\d{9}$/.test(phone)) return msg('Please enter a valid 10-digit mobile number.');
        var b = el.querySelector('[data-go]'); b.disabled = true; b.textContent = 'Sending…';
        try {
          var r = await call({ action: 'send', phone: phone, purpose: o.purpose });
          if (r.status === 503 && r.body.error === 'otp_unavailable') { if (o.onUnavailable) return o.onUnavailable(phone); return msg('OTP login is not available right now. Please WhatsApp us.'); }
          if (!r.body.ok) { b.disabled = false; b.textContent = 'Send OTP'; return msg(r.body.error || 'Could not send the code.'); }
          stepCode(r.body.resend_in || 60);
        } catch (_e) { b.disabled = false; b.textContent = 'Send OTP'; msg('No internet connection? Please try again.'); }
      };
    }

    function stepCode(wait) {
      el.innerHTML = '<div class="login card"><h2>Enter the code</h2><p class="muted small">We sent a 6-digit code by SMS to <b>+91 ' + esc(phone) + '</b>. It is valid for 5 minutes.</p>' +
        '<form data-f><label class="f" for="otp-c">6-digit code</label><input id="otp-c" type="text" inputmode="numeric" autocomplete="one-time-code" maxlength="6" pattern="\\d{6}" required style="font-size:22px;letter-spacing:6px;text-align:center">' +
        '<div data-msg></div><button class="btn p" style="width:100%;justify-content:center;margin-top:12px" data-go>Verify and continue</button></form>' +
        '<div class="row" style="justify-content:space-between;margin-top:12px"><button class="btn sm" data-back>Change number</button><button class="btn sm" data-resend disabled></button></div></div>';
      var c = el.querySelector('#otp-c'); c.focus();
      var rs = el.querySelector('[data-resend]'), left = wait;
      clearInterval(timer);
      var tick = function () { if (left > 0) { rs.disabled = true; rs.textContent = 'Resend in ' + left + 's'; left--; } else { rs.disabled = false; rs.textContent = 'Resend code'; clearInterval(timer); } };
      tick(); timer = setInterval(tick, 1000);
      el.querySelector('[data-back]').onclick = function () { clearInterval(timer); stepPhone(); };
      rs.onclick = async function () {
        rs.disabled = true;
        var r = await call({ action: 'send', phone: phone, purpose: o.purpose });
        if (!r.body.ok) { msg(r.body.error || 'Could not send the code.'); left = r.body.retry_in || 30; } else { msg('A new code has been sent.', true); left = r.body.resend_in || 60; }
        clearInterval(timer); tick(); timer = setInterval(tick, 1000);
      };
      c.addEventListener('input', function () { c.value = c.value.replace(/\D/g, '').slice(0, 6); if (c.value.length === 6) el.querySelector('[data-f]').requestSubmit(); });
      el.querySelector('[data-f]').onsubmit = async function (e) {
        e.preventDefault();
        if (c.value.length !== 6) return msg('Enter the 6-digit code.');
        var b = el.querySelector('[data-go]'); b.disabled = true; b.textContent = 'Checking…';
        try {
          var r = await call({ action: 'verify', phone: phone, purpose: o.purpose, code: c.value });
          if (!r.body.ok) { b.disabled = false; b.textContent = 'Verify and continue'; c.value = ''; return msg(r.body.error || 'Wrong code.'); }
          var s = await o.sb.auth.verifyOtp({ token_hash: r.body.token_hash, type: 'magiclink' });
          if (s.error) { b.disabled = false; b.textContent = 'Verify and continue'; return msg('Could not sign you in. Please try again.'); }
          clearInterval(timer);
          o.onDone(s.data.session);
        } catch (_e) { b.disabled = false; b.textContent = 'Verify and continue'; msg('No internet connection? Please try again.'); }
      };
    }
    stepPhone();
  }
  window.BTOtp = { mount: mount };
})();
