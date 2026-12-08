/* ═══════════════════════════════════════════════════════════
   BASTE TRAVELS — main.js
═══════════════════════════════════════════════════════════ */

(function() {
  'use strict';

  // ─── Analytics (GA4) + Google Ads conversion tracking ───
  // GA4_ID: set the property's Measurement ID (G-XXXXXXXXXX) to also send analytics.
  // ADS_ID / ADS_LEAD: Google Ads account 547-411-8701, conversion "Website lead (form or WhatsApp)".
  // A lead = quote form sent, WhatsApp tapped or call tapped. Google counts one per ad click.
  const GA4_ID = '';
  const ADS_ID = 'AW-18615210156';
  const ADS_LEAD = 'AW-18615210156/jUD6CI_hyccdEKyhtqxF';
  window.dataLayer = window.dataLayer || [];
  function gtag() { window.dataLayer.push(arguments); }
  window.gtag = window.gtag || gtag;
  const s = document.createElement('script');
  s.async = true;
  s.src = `https://www.googletagmanager.com/gtag/js?id=${GA4_ID || ADS_ID}`;
  document.head.appendChild(s);
  gtag('js', new Date());
  gtag('config', ADS_ID);
  if (GA4_ID) gtag('config', GA4_ID);
  const track = (name, params = {}) => {
    gtag('event', name, Object.assign({ page_title: document.title, page_path: location.pathname }, params));
  };
  let leadSent = false;
  const adsLead = (how) => {
    if (leadSent || /^\/(partners|trip)\.html/.test(location.pathname)) return; // one per page view; partner sign-ups and trip feedback are not customer leads
    leadSent = true;
    gtag('event', 'conversion', { send_to: ADS_LEAD, value: 300, currency: 'INR', transport_type: 'beacon', lead_channel: how });
  };
  const ctaLocation = (el) => {
    const zone = el.closest('header, .mobile-drawer, .hero, .page-hero, .route-hero, .assure, .sticky-bar, .float-cta, .cta-section, footer, form');
    if (!zone) return 'body';
    return zone.id || zone.className.split(' ')[0] || zone.tagName.toLowerCase();
  };
  document.addEventListener('click', (e) => {
    const a = e.target.closest('a[href]');
    if (!a) return;
    const href = a.getAttribute('href');
    if (/wa\.me|api\.whatsapp\.com/.test(href)) { track('whatsapp_click', { cta_location: ctaLocation(a) }); adsLead('whatsapp'); }
    else if (href.startsWith('tel:')) { track('call_click', { cta_location: ctaLocation(a) }); adsLead('call'); }
    else if (/(^|\/)pay\.html|razorpay\.me/.test(href)) track('pay_click', { cta_location: ctaLocation(a) });
  });
  document.addEventListener('submit', (e) => {
    const form = e.target;
    const val = (id) => (form.querySelector(`#${id}`) || {}).value || '';
    adsLead('form');
    if (form.id === 'quickBookForm') track('quote_form_submit', { trip_type: val('qb-type'), from: val('qb-from'), to: val('qb-to') });
    else track('quote_form_submit', { form_name: form.id || form.dataset.waForm || 'form' });
  }, true);


  // ─── Lead capture (Supabase) ───
  // Every form saves the request with a reference code BEFORE WhatsApp opens, so no lead is ever lost,
  // even if the customer never presses Send. Saving runs in the background (keepalive) so WhatsApp
  // opens instantly and pop-up blockers never interfere.
  const CFG = window.BT_CONFIG || {
    supabaseUrl: 'https://dkzydorfhberrecvpzqs.supabase.co',
    supabaseKey: 'sb_publishable_A2OKl5zlpXkIW5RBNwcQXw_eZl39Nns',
  };
  const newLeadCode = () => {
    const a = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    const b = new Uint8Array(6);
    (window.crypto || window.msCrypto).getRandomValues(b);
    return 'BT' + Array.from(b, (x) => a[x % a.length]).join('');
  };
  const utm = (() => {
    const keys = ['utm_source', 'utm_medium', 'utm_campaign', 'utm_term', 'utm_content', 'gclid', 'fbclid'];
    let stored = {};
    try { stored = JSON.parse(sessionStorage.getItem('bt_utm') || '{}'); } catch (_e) { stored = {}; }
    const q = new URLSearchParams(location.search);
    const fresh = {};
    keys.forEach((k) => { if (q.get(k)) fresh[k] = q.get(k).slice(0, 100); });
    if (Object.keys(fresh).length) {
      fresh.landing = location.pathname;
      try { sessionStorage.setItem('bt_utm', JSON.stringify(fresh)); } catch (_e) { /* private mode */ }
      return fresh;
    }
    if (document.referrer && !document.referrer.includes(location.host)) stored.referrer = stored.referrer || document.referrer.slice(0, 200);
    return stored;
  })();
  const saveLead = (data) => {
    const body = JSON.stringify({ p: Object.assign({ source_page: location.pathname, utm }, data) });
    try {
      fetch(`${CFG.supabaseUrl}/rest/v1/rpc/submit_lead`, {
        method: 'POST',
        keepalive: true,
        headers: { 'Content-Type': 'application/json', apikey: CFG.supabaseKey, Authorization: `Bearer ${CFG.supabaseKey}` },
        body,
      }).then((r) => { if (r.ok) track('lead_saved', { form: data.source_form || 'form' }); }).catch(() => {});
    } catch (_e) { /* never block the WhatsApp hand-off */ }
  };
  const digits10 = (v) => String(v || '').replace(/\D/g, '').slice(-10);

  // ─── Sticky header shadow ───
  const header = document.querySelector('header');
  if (header) {
    window.addEventListener('scroll', () => {
      if (window.scrollY > 10) header.classList.add('scrolled');
      else header.classList.remove('scrolled');
    }, { passive: true });
  }

  // ─── Mobile drawer ───
  const hamburger = document.querySelector('.hamburger');
  const drawer = document.querySelector('.mobile-drawer');
  const drawerClose = document.querySelector('.mobile-drawer-close');
  if (hamburger && drawer) {
    hamburger.addEventListener('click', () => drawer.classList.add('open'));
  }
  if (drawerClose && drawer) {
    drawerClose.addEventListener('click', () => drawer.classList.remove('open'));
  }
  if (drawer) {
    drawer.addEventListener('click', (e) => {
      if (e.target === drawer) drawer.classList.remove('open');
    });
  }

  // ─── Outstation pricing ───
  const fmt = (n) => '₹' + n.toLocaleString('en-IN');

  // ─── Quick booking form → WhatsApp ───
  const qbForm = document.querySelector('#quickBookForm');
  if (qbForm) {
    const vehicleInput = qbForm.querySelector('#qb-vehicle');
    const distanceInput = qbForm.querySelector('#qb-distance');
    const fareOut = qbForm.querySelector('#qb-fare');
    const tripTypeInput = qbForm.querySelector('#qb-type');
    const fromInput = qbForm.querySelector('#qb-from');
    const toInput = qbForm.querySelector('#qb-to');
    let outstationPricing = null;
    let pricingLoadFailed = false;

    const isOutstation = () => /outstation|round\s*trip|multi-day|mumbai airport/i.test(
      `${tripTypeInput?.value || ''} ${fromInput?.value || ''} ${toInput?.value || ''}`,
    );
    const getEstimate = () => {
      if (!vehicleInput || !distanceInput || !outstationPricing || !isOutstation()) return null;
      const distance = Number(distanceInput.value);
      const rate = outstationPricing.ratesPerKm[vehicleInput.value];
      if (!Number.isFinite(distance) || distance <= 0 || !rate) return null;
      const billableKm = Math.max(distance, outstationPricing.minimumBillableKm);
      return { distance, rate, billableKm, amount: billableKm * rate };
    };
    const updateFare = () => {
      if (!fareOut) return;
      // Guidance text renders small; only a real fare renders large (see .fare-box .val.msg).
      fareOut.classList.toggle('msg', !getEstimate());
      if (!isOutstation()) {
        fareOut.textContent = 'Local and airport fares are quoted separately.';
        return;
      }

      if (!outstationPricing) {
        fareOut.textContent = pricingLoadFailed
          ? 'Fare estimate unavailable. Please ask us to confirm your quote.'
          : 'Loading fare estimate…';
        return;
      }

      const estimate = getEstimate();
      if (!estimate) {
        fareOut.textContent = 'Enter total trip distance for an estimate.';
        return;
      }

      fareOut.textContent = `${fmt(estimate.amount)} · ${estimate.billableKm} billable km at ₹${estimate.rate}/km`;
    };

    [vehicleInput, distanceInput, tripTypeInput, fromInput, toInput].forEach((input) => {
      input?.addEventListener('input', updateFare);
      input?.addEventListener('change', updateFare);
    });
    updateFare();

    fetch('/pricing.json', { cache: 'no-cache' })
      .then((response) => {
        if (!response.ok) throw new Error(`Pricing configuration request failed (${response.status}).`);
        return response.json();
      })
      .then((config) => {
        const pricing = config?.outstation;
        const rates = pricing?.ratesPerKm;
        if (
          !Number.isSafeInteger(pricing?.minimumBillableKm) ||
          pricing.minimumBillableKm <= 0 ||
          !Number.isSafeInteger(rates?.['5']) ||
          rates['5'] <= 0 ||
          !Number.isSafeInteger(rates?.['7']) ||
          rates['7'] <= 0
        ) {
          throw new Error('Pricing configuration has invalid rates or minimum distance.');
        }
        outstationPricing = {
          minimumBillableKm: pricing.minimumBillableKm,
          ratesPerKm: { '5': rates['5'], '7': rates['7'] },
        };
        updateFare();
      })
      .catch((error) => {
        pricingLoadFailed = true;
        console.error('Unable to load outstation pricing configuration:', error);
        updateFare();
      });

    qbForm.addEventListener('submit', (e) => {
      e.preventDefault();
      const value = (selector) => qbForm.querySelector(selector)?.value || '';
      const code = newLeadCode();
      const lines = [
        "Hi Baste Travels, I'd like to book a cab.",
        `Ref: ${code}`,
        '',
        `Name: ${value('#qb-name')}`,
        `Phone: ${value('#qb-phone')}`,
        `Trip: ${value('#qb-type')}`,
        `From: ${value('#qb-from')}`,
        `To: ${value('#qb-to')}`,
        `Date: ${value('#qb-date')}`,
      ];
      const vehicle = vehicleInput?.selectedOptions[0]?.textContent.trim();
      if (vehicle) lines.push(`Vehicle: ${vehicle}`);
      const estimate = getEstimate();
      if (estimate) {
        lines.push(
          `Distance: ${estimate.distance} km`,
          `Estimated outstation fare: ${fmt(estimate.amount)} (${estimate.billableKm} billable km at ₹${estimate.rate}/km)`,
        );
      }
      if (isOutstation()) {
        if (!estimate) lines.push('Fare estimate unavailable; please confirm the fare with the booking team.');
        lines.push('Tolls and parking are excluded and charged separately as actuals.');
      }

      saveLead({
        code,
        source_form: 'quick_book',
        name: value('#qb-name'),
        phone: digits10(value('#qb-phone')),
        trip_type: value('#qb-type'),
        pickup: value('#qb-from'),
        dropoff: value('#qb-to'),
        travel_date: value('#qb-date'),
        vehicle: vehicleInput ? vehicleInput.value : '',
        distance_km: distanceInput ? distanceInput.value : '',
        est_fare: estimate ? String(estimate.amount) : '',
      });
      window.open(`https://wa.me/917507958364?text=${encodeURIComponent(lines.join('\n'))}`, '_blank');
    });
  }

  // ─── Contact form → WhatsApp ───
  const contactForm = document.getElementById('contactForm');
  if (contactForm) {
    contactForm.addEventListener('submit', (e) => {
      e.preventDefault();
      const name = (document.getElementById('cf-name') || {}).value || '';
      const phone = (document.getElementById('cf-phone') || {}).value || '';
      const email = (document.getElementById('cf-email') || {}).value || '';
      const msg = (document.getElementById('cf-msg') || {}).value || '';

      const code = newLeadCode();
      saveLead({ code, source_form: 'contact', name, phone: digits10(phone), email, message: msg });
      const text = `Hi Baste Travels,%0ARef: ${code}%0A%0A` +
                   `Name: ${encodeURIComponent(name)}%0A` +
                   `Phone: ${encodeURIComponent(phone)}%0A` +
                   `Email: ${encodeURIComponent(email)}%0A%0A` +
                   `Message: ${encodeURIComponent(msg)}`;
      window.open(`https://wa.me/917507958364?text=${text}`, '_blank');
    });
  }

  // ─── Page-aware WhatsApp links: tag generic inquiries with the page they came from ───
  const GENERIC_WA_TEXT = 'Hi%20Baste%20Travels%2C%20I%20want%20to%20book%20a%20cab';
  const pageH1 = document.querySelector('h1');
  const pageTopic = pageH1 ? pageH1.textContent.replace(/\s+/g, ' ').trim() : '';
  if (pageTopic && !document.body.dataset.waGeneric) {
    document.querySelectorAll(`a[href$="text=${GENERIC_WA_TEXT}"]`).forEach((a) => {
      a.href += encodeURIComponent(` (${pageTopic})`);
    });
  }

  // ─── Generic form → WhatsApp (form[data-wa-form], fields with data-wa-label) ───
  document.querySelectorAll('form[data-wa-form]').forEach((form) => {
    form.addEventListener('submit', (e) => {
      e.preventDefault();
      const code = newLeadCode();
      const lines = [`Hi Baste Travels, ${form.dataset.waForm}`, `Ref: ${code}`, ''];
      const lead = { code, source_form: (form.id || 'wa_form').slice(0, 60), trip_type: form.dataset.waForm.slice(0, 60) };
      const extra = [];
      form.querySelectorAll('[data-wa-label]').forEach((field) => {
        if (!field.value) return;
        lines.push(`${field.dataset.waLabel}: ${field.value}`);
        const label = field.dataset.waLabel.toLowerCase();
        if (label === 'phone') lead.phone = digits10(field.value);
        else if (label === 'name' || label === 'your name') lead.name = field.value;
        else if (label === 'pickup' || label === 'office location') lead.pickup = field.value;
        else if (label === 'drop') lead.dropoff = field.value;
        else if (label === 'date' || label === 'start date') lead.travel_date = field.value;
        else if (label === 'passengers') lead.passengers = field.value;
        else extra.push(`${field.dataset.waLabel}: ${field.value}`);
      });
      if (extra.length) lead.message = extra.join('\n');
      if (lead.phone) saveLead(lead);
      window.open(`https://wa.me/917507958364?text=${encodeURIComponent(lines.join('\n'))}`, '_blank');
    });
  });

  // ─── Reveal on scroll ───
  const io = new IntersectionObserver((entries) => {
    entries.forEach((el) => {
      if (el.isIntersecting) {
        el.target.classList.add('visible');
        io.unobserve(el.target);
      }
    });
  }, { threshold: 0.08, rootMargin: '0px 0px -50px 0px' });

  document.querySelectorAll('.reveal').forEach((el) => io.observe(el));

  // ─── Set min date to today for date inputs ───
  const today = new Date().toISOString().split('T')[0];
  document.querySelectorAll('input[type="date"]').forEach((i) => i.setAttribute('min', today));

  // ─── Service Worker registration ───
  if ('serviceWorker' in navigator) {
    window.addEventListener('load', () => {
      navigator.serviceWorker.register('/service-worker.js').catch(() => {});
    });
  }

  // ─── Pay page: auto-open Razorpay payment link ───
  // Link + delay live on #payBox (data-pay-url, data-auto-open seconds); ?auto=0 disables.
  const payBox = document.getElementById('payBox');
  if (payBox && payBox.dataset.payUrl) {
    const payUrl = payBox.dataset.payUrl;
    const delay = parseInt(payBox.dataset.autoOpen, 10);
    const autoOff = new URLSearchParams(location.search).get('auto') === '0';
    const countdown = document.getElementById('payCountdown');
    const secEl = document.getElementById('payCountdownSec');
    const cancelBtn = document.getElementById('payCancelBtn');
    const payNowBtn = document.getElementById('payNowBtn');
    if (payNowBtn) payNowBtn.href = payUrl;

    if (!autoOff && delay > 0 && countdown) {
      let left = delay;
      if (secEl) secEl.textContent = left;
      countdown.hidden = false;
      const timer = setInterval(() => {
        left -= 1;
        if (secEl) secEl.textContent = left;
        if (left <= 0) {
          clearInterval(timer);
          window.location.assign(payUrl);
        }
      }, 1000);
      if (cancelBtn) {
        cancelBtn.addEventListener('click', () => {
          clearInterval(timer);
          countdown.hidden = true;
        });
      }
    }
  }

  // ─── Razorpay checkout integration for booking page ───
  const paymentApiBase = window.PAYMENT_API_BASE || '/api';
  const razorpayPayBtn = document.getElementById('razorpayPayBtn');
  const paymentAmountInput = document.getElementById('paymentAmount');
  const paymentStatus = document.getElementById('paymentStatus');

  const setPaymentStatus = (message, type = 'info') => {
    if (!paymentStatus) return;
    paymentStatus.style.display = 'block';
    paymentStatus.style.color = type === 'error' ? '#b00020' : type === 'success' ? '#047857' : '#1b4f8f';
    paymentStatus.textContent = message;
  };

  const updatePayButtonLabel = () => {
    if (!razorpayPayBtn || !paymentAmountInput) return;
    const amount = parseFloat(paymentAmountInput.value) || 3900;
    razorpayPayBtn.textContent = `Pay ₹${amount.toLocaleString('en-IN')}`;
  };

  const parseJsonOrText = async (resp) => {
    const text = await resp.text();
    if (!text) return null;
    try {
      return JSON.parse(text);
    } catch (_err) {
      return { error: text.trim() || 'Unexpected server response.' };
    }
  };

  const fetchRazorpayKey = async () => {
    const resp = await fetch(`${paymentApiBase}/config`);
    if (!resp.ok) {
      const errorData = await parseJsonOrText(resp);
      throw new Error(errorData?.error || 'Unable to load payment configuration.');
    }
    const data = await parseJsonOrText(resp);
    if (!data || !data.razorpay_key_id) {
      throw new Error('Razorpay public key is unavailable.');
    }
    return data.razorpay_key_id;
  };

  const createOrder = async (amountPaise) => {
    const resp = await fetch(`${paymentApiBase}/create-order`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ amount: amountPaise, currency: 'INR' }),
    });

    if (!resp.ok) {
      const errorData = await parseJsonOrText(resp);
      throw new Error(errorData?.error || `Unable to create payment order. (${resp.status})`);
    }

    const data = await parseJsonOrText(resp);
    if (!data || !data.order_id) {
      throw new Error('Invalid response from payment server.');
    }
    return data;
  };

  const verifyPayment = async (payload) => {
    const resp = await fetch(`${paymentApiBase}/verify-payment`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    });

    if (!resp.ok) {
      const errorData = await parseJsonOrText(resp);
      throw new Error(errorData?.error || `Payment verification failed. (${resp.status})`);
    }

    return await parseJsonOrText(resp);
  };

  const openRazorpayCheckout = async (order) => {
    const keyId = await fetchRazorpayKey();
    if (typeof window.Razorpay !== 'function') {
      throw new Error('Razorpay checkout script failed to load.');
    }

    const options = {
      key: keyId,
      amount: order.amount,
      currency: order.currency,
      name: 'Baste Travels',
      description: 'Cab booking payment',
      order_id: order.order_id,
      handler: async function (response) {
        try {
          setPaymentStatus('Verifying payment…');
          const result = await verifyPayment(response);
          if (result.success) {
            setPaymentStatus('Payment successful. Thank you!', 'success');
            track('payment_success', { value: order.amount / 100, currency: order.currency });
          } else {
            setPaymentStatus(result.error || 'Payment verification failed.', 'error');
          }
        } catch (error) {
          setPaymentStatus(error.message || 'Verification failed.', 'error');
        }
      },
      modal: {
        ondismiss: () => {
          setPaymentStatus('Payment modal closed. No payment was completed.', 'error');
        },
      },
      prefill: {
        name: document.getElementById('qb-name')?.value || '',
        contact: document.getElementById('qb-phone')?.value || '',
      },
    };

    const rzp = new Razorpay(options);
    rzp.on('payment.failed', function (response) {
      setPaymentStatus(response.error?.description || 'Payment failed. Please try again.', 'error');
    });
    rzp.open();
  };

  if (paymentAmountInput) {
    paymentAmountInput.addEventListener('input', updatePayButtonLabel);
    updatePayButtonLabel();
  }

  if (razorpayPayBtn) {
    razorpayPayBtn.addEventListener('click', async (event) => {
      event.preventDefault();
      if (!paymentAmountInput) return;

      const amountRupees = parseFloat(paymentAmountInput.value);
      if (Number.isNaN(amountRupees) || amountRupees <= 0) {
        setPaymentStatus('Enter a valid payment amount.', 'error');
        return;
      }

      const amountPaise = Math.round(amountRupees * 100);
      if (amountPaise < 100) {
        setPaymentStatus('Amount must be at least ₹1.00.', 'error');
        return;
      }

      try {
        setPaymentStatus('Creating payment order…');
        const order = await createOrder(amountPaise);
        await openRazorpayCheckout(order);
      } catch (error) {
        setPaymentStatus(error.message || 'Unable to start payment.', 'error');
      }
    });
  }
})();
