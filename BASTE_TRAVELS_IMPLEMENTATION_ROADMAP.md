# Baste Travels: implementation roadmap

Companion to `BASTE_TRAVELS_SYSTEM_AUDIT.md`. Production project: `dkzydorfhberrecvpzqs` only — the fleet project
`ivxsfubfzeviydglsywk` is never touched. Every phase: migration tested inside `BEGIN … ROLLBACK` against the live schema,
then applied; Edge Functions type-checked with Deno; pages checked in a headless browser with the backend mocked.

## Done (15 Dec 2026)

### Phase 1: stabilise (live)
- Migration `20261215105038_phase1_stabilise.sql`, tests `supabase/tests/phase1_test.sql`.
  - Wallets cannot go below ₹0. Owner switch `app_settings.allow_negative_wallet` (default off); trip true-ups exempt.
  - Admin can assign a lead only to an **approved** partner.
  - `/trip.html`: 6 wrong "last 4 digits" tries per booking code per hour, then blocked (generic `rate_limits` table, pruned daily).
  - Database rule: a lead at a partner stage must have a partner.
- `booking.html`: the broken "Pay online" button (called a server that is not hosted) now opens `razorpay.me/@bastetravels`.
- `trip.html`: shows the new "not found / too many tries" answers instead of a false "thank you".

### Phase 2: OTP login + customer accounts (live, waiting for the SMS key)
- Migrations `20261215105433_phase2_otp_customers.sql` + `20261215110218_phase2_tighten_grants.sql`, tests `supabase/tests/phase2_test.sql`.
  Signed-out visitors can still call only the same 4 entry points as before (lead form, partner application, trip lookup, trip feedback).
  - `otp_challenges` (HMAC hashes only, 5-minute expiry, 5 wrong tries kill a code, single use),
    `phone_identities` (one login per mobile number), `customers`, `auth_events` (masked numbers only).
  - Limits: 60 s between codes, 5 codes per number per hour, 30 code requests per IP per hour.
  - Past enquiries are linked to the customer by the verified mobile number on first login. No duplicate accounts.
  - Customer functions: `my_account`, `customer_trips` (partner name + number only after a partner has taken the trip),
    `customer_confirm_trip` (feedback marked **OTP-verified** — fixes audit S4), `customer_update_profile`.
- Edge Function `auth-otp` (send / verify). SMS provider is a plug-in (`auth-otp/sms.ts`): 2Factor.in today, another provider = one new class.
  Partner OTP works only for approved/suspended partners; roles are read from the database, never the browser.
  Sessions are issued server-side (no password, no public sign-up needed).
- `partner-account` v5: approving a partner reuses the login of an earlier customer OTP sign-in on the same number.
- Pages: `/account/` (new customer "My trips"), `/partner/` login is now mobile + OTP with "Use password instead"
  (automatic fallback while OTP is off), shared widget `assets/js/otp-login.js`.

**To switch OTP on (owner, 2 minutes):** Supabase → Edge Functions → Secrets → add `TWOFACTOR_API_KEY` = your 2Factor key.
Optional: `TWOFACTOR_TEMPLATE` = your approved DLT OTP template name (needed if 2Factor's default template is not approved
for your sender ID), `OTP_PEPPER` = any long random text. Then test once on your own number at bastetravels.com/account/.

## Owner actions found by the audit

1. **Razorpay keys** (blocks all wallet top-ups → no lead can be auto-offered): both top-ups on 10 Dec failed at Razorpay.
   Check Razorpay → Settings → API Keys: use one matching pair (both Live or both Test) and re-save `RAZORPAY_KEY_ID`
   and `RAZORPAY_KEY_SECRET` in Supabase. Add the webhook if not done (see `claude/baste-travels-lead-marketplace.md`).
2. **Turn off public sign-ups** (Authentication → Sign In / Providers). Admin login and OTP keep working.
3. **Turn on leaked-password protection** (Authentication → Passwords).
4. Decide the **new-lead alert channel** (Phase 7): leads currently wait until someone opens /admin/.

## Next phases (priority order)

| Phase | What | Depends on | New tables / functions |
|---|---|---|---|
| 3 | Customer experience: richer enquiry form (WhatsApp number, return date, days, luggage, contact preference), multi-day estimate, "My trips" link in the site header/footer, enquiry statuses for admin (contact pending, qualified, quotation …) | Phase 2 live | `enquiry_timeline` view over `lead_events`; new lead columns |
| 4 | **Pricing engine + quotations.** `pricing_rules` (lead fee per km by vehicle / city / partner / season, min fee; customer fare rules) with every charge storing rule id + rate + km; partner quotation (km, rate, driver allowance, tolls, parking, extras, terms); customer accepts by OTP → booking id. Fares move out of page HTML into the rules. | Phase 2 | `pricing_rules`, `pricing_history`, `quotations` |
| 5 | **Fleet owners and drivers.** Fleet registration + admin approval, vehicles with documents (Supabase Storage, private bucket), drivers, availability; driver mobile page (today's trips, start, reached, complete, report issue). Customer number shown to a driver only when the trip is assigned and within 24 h of pickup. | Phase 2 (purposes `fleet`, `driver` already reserved) | `fleet_owners`, `vehicles`, `vehicle_documents`, `drivers`, `driver_vehicle_assignments`, `vehicle_availability` |
| 6 | **Bookings and trips.** `bookings` created from an accepted quotation; vehicle + driver assignment; status history (confirmed → vehicle/driver assigned → on the way → reached → started → completed); payments recorded (advance, balance, partner payout, commission, refunds) and receipts | 4, 5 | `bookings`, `booking_status_history`, `payments`, `refunds`, `partner_commissions` |
| 7 | **Notifications and reports.** Event outbox → WhatsApp (approved templates) / SMS / email workers; never reports "sent" without provider confirmation; trip reminders; review request after a verified completed trip; reports (source, city, conversion, acceptance, partner performance, lead revenue) | Owner picks the WhatsApp number/provider for Baste Travels | `notifications`, `customer_reviews`, `support_tickets` |
| 8 | Production audit: every role, RLS probes as each role, wallet race test, payment webhook replay, mobile layouts | all | — |

Rules that hold in every phase: no rebuild, no table deletes without approval, fees and prices only from settings/rules,
no money logic in the browser, first acceptance wins, Google Ads tags untouched, every change documented here.
