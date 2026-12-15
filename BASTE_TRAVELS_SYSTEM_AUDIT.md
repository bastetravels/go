# Baste Travels: system audit

Audited 15 Dec 2026, against `main` at `f0f7506` and the live Supabase project `dkzydorfhberrecvpzqs` (Mumbai).
The older fleet project `ivxsfubfzeviydglsywk` was **not** read or touched.

## 1. What runs where

| Part | Where it runs | Notes |
|---|---|---|
| Website (73 static pages) | GitHub Pages, `main` branch, domain in `CNAME` | Every merge to `main` goes live. No build step. |
| Lead form, partner application, trip feedback | Browser → Supabase RPC with the public key | Functions are `SECURITY DEFINER`; tables are locked. |
| Admin panel `/admin/` | Browser, Supabase Auth email + password | 1 admin account. |
| Partner portal `/partner/` | Browser, Supabase Auth with a synthetic email `<mobile>@partner.bastetravels.com` + password | 1 approved partner. |
| Edge Functions | Supabase: `partner-account` v4, `wallet-topup` v4, `razorpay-webhook` v4 | Source in `supabase/functions/`. |
| Timers | `pg_cron` job `baste-run-timers` every 5 min | No failures in the last 2 days. |
| `server.js` (Express + Razorpay) | Was meant for a separate Render server (`bastetravels.onrender.com`). | **Removed** on the owner's instruction (15 Dec): all online payment now goes through Razorpay only (`razorpay.me/@bastetravels` for customers, the `wallet-topup` Edge Function for partner wallets). |

Live data on audit day: 3 leads (1 new, 2 unassigned), 1 partner (approved, wallet ₹0), 1 admin, 0 wallet ledger rows,
2 top-up orders (both `failed`), 4 open follow-ups. Settings: ₹1/km lead fee, no minimum fee, 30-minute offers, auto-offer on.

## 2. Database (10 tables, all with row-level security)

`app_settings`, `admins`, `partners`, `partner_vehicles`, `leads`, `lead_offers`, `wallet_ledger`, `followups`,
`lead_events`, `topup_orders`. The repo migrations match the live list exactly (11 migrations incl. `enable_pg_net`).

Money moves only inside `wallet_post()`, which locks the partner row and writes an append-only ledger row.
Clients cannot insert/update/delete the ledger, offers, events or top-ups; money columns are column-revoked;
`TRUNCATE` is revoked. This core is sound and is **kept as is**.

## 3. What works

- Website enquiry → `submit_lead` → lead with `BTxxxxxx` code, UTM/gclid capture, honeypot, 5-per-hour-per-phone limit,
  30-minute duplicate merge, timeline event, admin follow-up.
- Auto-offer to approved partners with the right car type and enough balance; customer name/number hidden until accepted.
- **First acceptance wins**: `accept_offer` locks the lead row, so two partners can never buy the same lead.
  Wallet is checked and debited in the same transaction.
- Partner trip flow: contacted → completed (actual km, fee trued up) or cancel request → admin refund decision.
- Customer feedback link `/trip.html` with mismatch flagging (partner vs customer).
- Admin: follow-up queue, leads, partners, wallet posting, approvals (creates the partner login), settings, dashboard.
- Razorpay top-up design: server-side order, HMAC-verified webhook, idempotent credit, amount check.
- Google Ads conversion (form, WhatsApp tap, call tap) in `assets/js/main.js`. **Not touched by this work.**

## 4. Broken

| # | Problem | Effect | Fix |
|---|---|---|---|
| B1 | `/booking.html` "Pay online" box depended on a separate Render server (`bastetravels.onrender.com/api`) for Razorpay orders. | Extra server to keep alive; a sleeping or missing server means the button errors. | **Fixed, Phase 1:** Render code, `server.js` and its `package.json` removed; the box opens `razorpay.me/@bastetravels` (same as `/pay.html`). |
| B2 | Both partner top-ups (10 Dec) are `failed` without a Razorpay order id. | The Razorpay keys are set but Razorpay refused the order (wrong key pair, test/live mix, or account not activated for orders). Partner wallet stays ₹0, so **no lead can be auto-offered** — that is why 2 of 3 leads are "unassigned". | Owner checks the key pair in Razorpay → Settings → API keys, then re-saves both secrets. Until then: UPI + admin "Top-up received". |
| B3 | No one is told when a lead arrives. | Leads wait until someone opens `/admin/`. 1 lead from 13 Dec is still "new". | Needs a notification channel (owner decision, see roadmap Phase 7). |

## 5. Insecure or fragile

| # | Finding | Severity | Status |
|---|---|---|---|
| S1 | `admin_assign` with "charge" and negative admin adjustments can push a wallet below ₹0; nothing stops it. | Medium (money) | **Fixed, Phase 1:** new setting `allow_negative_wallet` (default off). Trip true-ups are exempt (they record what the partner owes for kilometres actually driven). |
| S2 | `admin_assign` accepts a suspended/rejected/pending partner. | Medium | **Fixed, Phase 1.** |
| S3 | `/trip.html` lookup and feedback accept unlimited guesses of the last 4 digits. | Medium (privacy + fake feedback) | **Fixed, Phase 1:** 6 wrong tries per code per hour, then blocked. |
| S4 | A partner knows the customer's code and full number, so a partner can "confirm" their own trip and rate themselves 5★ through `/trip.html`. | Medium (fraud) | **Phase 2/3:** customers confirm from their OTP-verified account; feedback given that way is marked verified. Link-based feedback stays but is marked unverified. |
| S5 | Admin can set a lead status to `assigned/contacted/completed` by hand without a partner (skips fees). | Low | **Fixed, Phase 1:** database check — those statuses need an assigned partner. |
| S6 | Public sign-ups are still on (the admin page has a "Create login" button). Anyone can make an account. It gives them nothing (all data is locked), but it should be off. | Low | **Owner:** Supabase → Authentication → Sign In / Providers → turn off "Allow new users to sign up". OTP login (Phase 2) creates users server-side, so it keeps working. |
| S7 | Leaked-password protection is off (Supabase advisor). | Low | **Owner:** Authentication → Passwords → turn on. |
| S8 | Partner login is a password the admin reads out once. | Low | **Phase 2:** mobile + 6-digit OTP; password kept as a fallback until OTP is proven. |
| S9 | Lead form rate limit is per phone only (a bot can rotate numbers). | Low | Roadmap: Cloudflare Turnstile on the form (needs a site key). |
| — | Supabase advisor "SECURITY DEFINER callable" warnings (22) | By design | These are the intended entry points; each checks the caller inside. |

## 6. Partially built

- **Customer side:** customers have no account. They can only use the `/trip.html` link. → Phase 2/3 (OTP login + "My trips").
- **Quotations:** none. Partners call the customer and agree the fare off-platform. → Phase 4.
- **Bookings / trips / status history:** the lead row is the booking; history lives in `lead_events`. → Phase 6 (separate `bookings` table only when quotations exist).
- **Vehicles:** `partner_vehicles` exists (category, model, reg no, permit/insurance dates); no documents, no availability. → Phase 5.
- **Pricing:** one setting (`partner_fee_per_km` + `min_lead_fee`). Fees are stored per offer and per ledger row, so old charges never change. No per-partner, per-vehicle or per-city rates. → Phase 4 (`pricing_rules`). Customer fares (₹13 / ₹18 per km) are hard-coded in pages and `pricing.json`. → Phase 4.
- **Reports:** dashboard has 14-day leads, sources, fees, top-ups. → Phase 7.

## 7. Missing

Fleet-owner accounts, driver accounts and dashboards, quotations, customer confirmation of quotes, bookings with vehicle/driver
assignment, trip progress from the driver, customer payments/receipts, reviews table, support tickets, notifications
(WhatsApp/SMS/email), OTP login, pricing rules engine, audit log beyond `lead_events`.

## 8. What should stay unchanged

The ledger design, first-acceptance logic, masking before acceptance, the cancel-refund-only-after-customer-confirms rule,
the ₹1/km fee and its true-up, the Google Ads tags, the lead form and its WhatsApp hand-off, and all 70 SEO pages.

## 9. Changes made in this round (branch `phase1-2-audit-otp`)

See `BASTE_TRAVELS_IMPLEMENTATION_ROADMAP.md` → "Done" for the exact list, migrations and functions.
