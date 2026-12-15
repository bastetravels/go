# Baste Travels: final system audit — business and technical health

15 Dec 2026 · repo `bastetravels/go` · Supabase `dkzydorfhberrecvpzqs` (fleet project untouched).
Detail: `BASTE_FRONTEND_BACKEND_MAPPING.md`, `BASTE_SUPABASE_DATABASE_AUDIT.md`, `BASTE_EDGE_FUNCTION_AUDIT.md`, `BASTE_SECURITY_AUDIT.md`,
`BASTE_WORKFLOW_TEST_REPORT.md`, `BASTE_MOBILE_RESPONSIVENESS_REPORT.md`, `BASTE_PRODUCTION_READINESS_REPORT.md`, `BASTE_REMAINING_ISSUES.md`.

## A. Overall completion: about 50% of the full brief
Scored over 18 capability groups (equal weight): what exists works and is proven; quotations, bookings, fleet owners, drivers,
notifications, the pricing-rules engine and customer payments are not built. Not a "100%".

| Group | % | Group | % |
|---|---|---|---|
| Website + enquiry capture | 100 | Google Ads tracking | 100 |
| Lead marketplace | 90 | Security / isolation | 95 |
| Partner wallet | 85 | Mobile layouts | 95 |
| Customer OTP + My trips | 60 | Admin control | 70 |
| Reviews | 60 | Razorpay | 50 (code done; keys block it; no booking payments) |
| Trip status | 30 (partner: contacted / completed) | Reports | 30 |
| Pricing engine | 20 (one fee setting + min fee) | Bookings | 10 (lead = booking) |
| Fleet | 10 (partner cars list) | Notifications | 5 (WhatsApp click-links) |
| Quotations | 0 | Drivers | 0 |

## B–Q by category

| | Category | Status | Tests | Issues found → fixed |
|---|---|---|---|---|
| B | Frontend ↔ backend | VERIFIED WORKING for everything that exists | every button/form mapped; browser 19+4+1 checks | verified-cab form saved nothing → **fixed**; admin "₹1" text → **fixed**; public sign-up button → **removed** |
| C | Supabase integration | VERIFIED WORKING | one project, publishable key only, 15 tables RLS, 16 FKs | missing "sold once" DB guarantee + 3 indexes → **added** |
| D | Edge Functions | 3 VERIFIED, 1 BLOCKED EXTERNAL (wallet-topup) | live calls, SQL credit tests | wallet-topup hid Razorpay's error → **now logs reason, timeout added** |
| E | Database integrity | VERIFIED WORKING | ledger sum = balance; constraints; cron 0 failures | per-row auth checks in 3 policies → **fixed** |
| F | Auth + OTP | VERIFIED WORKING (server); website-on-phone NOT TESTED | real SMS, wrong/expired/reused/locked, limits | — |
| G | Customer workflow | PARTIALLY WORKING | enquiry → link by phone → My trips → partner contact → verified rating | quotations/bookings/driver/payment NI |
| H | Partner marketplace | VERIFIED WORKING | eligibility, masking, simultaneous accept, insufficient balance, true-up, IDOR | — |
| I | Wallet + Razorpay | Wallet VERIFIED; online top-up BLOCKED BY EXTERNAL CONFIGURATION | duplicate webhook, wrong amount, unknown order, negative floor | — |
| J | Fleet management | NOT IMPLEMENTED | — | — |
| K | Driver management | NOT IMPLEMENTED | — | — |
| L | Booking pipeline | PARTIALLY WORKING | lead stages enforced (no partner-stage without partner, no double completion) | 17-stage pipeline NI |
| M | WhatsApp / notifications | NOT IMPLEMENTED (only click-to-WhatsApp from admin/partner screens) | — | — |
| N | Google Ads | VERIFIED WORKING | conversion `AW-18615210156/jUD6CI_hyccdEKyhtqxF` fires once per page view on form/WhatsApp/call; live script checked after deploy | — |
| O | Security / leakage | VERIFIED WORKING | 25+ negative tests as real roles | 2 Auth switches pending (owner) |
| P | Mobile | VERIFIED WORKING (headless) | 189 page views | 2 overflow bugs → **fixed** |
| Q | Performance / scale | ADEQUATE | server paging, indexes, locked money transactions | realtime + notification queue come with next phases |

## R. Production blockers
1. Razorpay key pair (partners cannot top up → leads go unassigned).
2. Webhook secret/URL confirmation.
3. Not built: quotations → bookings → fleet/drivers → notifications → pricing rules → customer payments.

## S. Fixes completed in this audit
Migrations `20261215113857_audit_hardening`, `20261215114129_rls_initplan` (applied, tested); `wallet-topup` v7; admin panel (settings-driven fee text, wallet-floor switch, sign-up button removed); `/account/` overflow; legal-page tables on phones; verified-cab form phone field; service-worker cache bump; reusable tests in `supabase/tests/security_test.sql` and `tests/browser/`.

## T. Needs your approval / action
1. Merge this audit PR (website changes: admin panel, account page, verified-cab form, table CSS).
2. Razorpay keys + webhook (E1, E2); Auth switches (E3); new-lead alert channel (E4).
3. Go-ahead for the next build in this order: pricing rules → quotations + bookings → fleet owners → drivers → notifications. Two decisions first: your rate table (₹1 vs ₹1.50: by what — vehicle, city, partner, distance?) and whether fleet owners are separate accounts or a type of partner.
