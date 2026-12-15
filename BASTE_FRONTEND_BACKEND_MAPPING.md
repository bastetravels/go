# Frontend → backend mapping

Audited 15 Dec 2026 on `main` + branch `system-audit-2026-12-15`. Status: **VW** verified working · **PW** partially working · **NI** not implemented · **BR** broken · **NT** not tested · **EXT** blocked by external configuration.
"Verified" means a test exercised it (see `BASTE_WORKFLOW_TEST_REPORT.md`), not that the code looks right.

## Public website (63 pages, `assets/js/main.js`)

| Component | Backend call | Auth | Logic / DB | Frontend update | Status |
|---|---|---|---|---|---|
| Quick-book form (`#quickBookForm`, booking + 27 route pages) | RPC `submit_lead` | anon | validates mobile, honeypot, 5/hour/phone, 30-min duplicate merge → `leads`, `lead_events`, `followups`; auto-offer if km known | opens WhatsApp with the same code; GA4 `lead_saved` | VW (browser + SQL) |
| Contact form (`#contactForm`) | RPC `submit_lead` (`source_form=contact`) | anon | same | WhatsApp hand-off | VW (code path shared; SQL) |
| `form[data-wa-form]` (corporate transport, monthly rental, verified cab) | RPC `submit_lead` (needs a field labelled "Phone") | anon | same | WhatsApp hand-off | VW — **fixed**: the verified-cab form had no phone field, so its enquiries went to WhatsApp only and never reached the database |
| Fare estimate | static `/pricing.json` | — | ₹13/km 5-seater, ₹18/km 7-seater, 300 km minimum | live estimate | VW; customer fares are a file, not admin-editable (see roadmap Phase 4) |
| WhatsApp / call buttons | none (deep links) | — | — | Google Ads conversion + GA4 event | VW |
| Pay online (`/pay.html`, `/booking.html`) | link to `razorpay.me/@bastetravels` | — | Razorpay-hosted page; **not linked to any booking record** | GA4 `pay_click` | VW as a link; booking payments NI |
| Partner application (`/partners.html`) | RPC `submit_partner_application` | anon | → `partners` (pending) + admin follow-up | thank-you message | VW (SQL) |
| Trip confirmation (`/trip.html`) | RPC `trip_lookup`, `customer_feedback` | anon + code + last 4 digits | 6 wrong tries/hour/code; mismatch flags | blocked / not found / thank you | VW |

## Customer (`/account/`)

| Component | Backend | Auth | Status |
|---|---|---|---|
| Send OTP / verify OTP | Edge `auth-otp` → `otp_create`, `otp_check`, `identity_login`, magic-link session | none → session | VW live (owner's phone, 15 Dec) |
| My trips list | RPC `customer_trips` | customer session | VW (SQL + browser) |
| Partner name / number | inside `customer_trips`, only after a partner accepted | customer | VW |
| Did the trip happen + rating | RPC `customer_confirm_trip` (marked OTP-verified) | customer | VW |
| Edit profile | RPC `customer_update_profile` | customer | VW |
| Quotations, bookings, driver/vehicle, payments, receipts, cancellation request | — | — | NI |

## Partner (`/partner/`)

| Component | Backend | Auth | Status |
|---|---|---|---|
| OTP login (password fallback) | Edge `auth-otp` (purpose partner: approved/suspended only) | — | VW server side; website flow NT on a real phone |
| Header: name, wallet, open offers | RPC `partner_me` | partner | VW |
| New trips (masked) | RPC `partner_offers` | partner | VW |
| Accept / Not for me | RPC `accept_offer` / `decline_offer` | partner | VW incl. simultaneous accept |
| My trips: contacted / completed km / customer cancelled | RPC `partner_trips`, `partner_update_trip` | partner | VW |
| Wallet history | table `wallet_ledger` (RLS: own rows) | partner | VW |
| Top up online | Edge `wallet-topup` → Razorpay order → Edge `razorpay-webhook` → `credit_topup` | partner | **EXT**: Razorpay refuses the order (key pair). Credit path VW in SQL |
| My cars add / delete | table `partner_vehicles` (RLS: own rows) | partner | VW (RLS) |
| Quotation, booking, driver assignment | — | — | NI |

## Admin (`/admin/`)

| Component | Backend | Status |
|---|---|---|
| Email + password sign-in, `is_admin` gate | Supabase Auth + RPC `is_admin` | VW |
| Badge counts, dashboard KPIs, leads per day, sources | RPC `admin_stats` | VW |
| Leads list: filter, search, paging (50) | table `leads` (RLS admin) with server-side range | VW |
| Add phone lead | RPC `submit_lead` | VW |
| Lead drawer: edit km/date/car/notes, mark lost/spam | table `leads` update (column-limited) | VW |
| Offer to selected / all, assign directly (charge or not) | RPC `admin_offer_lead`, `admin_assign` | VW |
| Resolve cancellation (refund or not) | RPC `admin_resolve_cancel` | VW (SQL) |
| Partners: approve + login, reset password, suspend, reject | Edge `partner-account` | VW (code + earlier live use) |
| Wallet top-up / refund / adjustment | RPC `admin_wallet_adjust` | VW |
| Follow-ups queue, close, record customer answer | table `followups`, RPC `admin_close_followup`, `customer_feedback` | VW |
| Settings (fee per km, min fee, timers, auto-offer, true-up, **wallet floor switch** new) | table `app_settings` (RLS admin) | VW |
| Customer list, OTP/auth log view, reports beyond the dashboard | — | NI |

## Fixed in this audit
- `/account/` scrolled sideways on every screen (hidden rating inputs) — fixed.
- Admin offer box and partner welcome message said "₹1" regardless of the setting — now read from `app_settings`.
- Admin page had a public "Create login" button — removed.
- Driver-conduct page table 25 px too wide on phones — now scrolls inside its box.
- `/verified-cab-service-pune.html` booking form now asks for the phone number, so those enquiries are saved.

## No dummy data or mock responses
`grep` of the site for mock/placeholder data found none; every dashboard number comes from `admin_stats`, `partner_me` or the tables above. The only fixed values in pages are the advertised fares (₹13/₹18 per km) and the advertised partner fee "₹1/km" on `/partners.html`, which is marketing copy and must be edited by hand if the setting changes.
