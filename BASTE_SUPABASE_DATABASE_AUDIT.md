# Supabase database audit

Project `dkzydorfhberrecvpzqs` (Mumbai, Postgres 17), checked live on 15 Dec 2026. The older fleet project was not opened.
The website uses only this project (`assets/js/config.js`: URL + publishable key; no service-role key anywhere in the repo — `grep -r service_role` finds only server-side Edge Functions).

## Tables (15) — all with row-level security

| Table | Purpose | Signed-out | Signed-in direct access | Writes go through |
|---|---|---|---|---|
| `app_settings` | fee per km, timers, switches | none | admin read/write | admin panel |
| `admins` | who is admin | none | own row / admin | developer only |
| `partners` | partner accounts + wallet balance | none | own row; admin all | functions; money columns column-revoked |
| `partner_vehicles` | partner cars | none | own rows; admin all | partner portal (RLS) |
| `leads` | every enquiry (= booking today) | none | admin only | `submit_lead`, partner/admin functions |
| `lead_offers` | who was offered which lead | none | admin read | functions only |
| `wallet_ledger` | append-only money ledger | none | own rows / admin read | `wallet_post` only |
| `topup_orders` | Razorpay top-up orders | none | own / admin read | Edge functions |
| `followups` | work queue | none | admin | functions + admin |
| `lead_events` | timeline / audit trail | none | admin read | `log_event` only |
| `customers` | customer accounts | none | own row / admin read | `identity_login`, `customer_update_profile` |
| `phone_identities` | one login per mobile | none | none | `auth-otp` (service role) |
| `otp_challenges` | hashed OTPs | none | none | `auth-otp` |
| `auth_events` | login log (masked numbers) | none | admin read | `auth-otp` |
| `rate_limits` | counters | none | none | functions |

Evidence: privilege + policy dump (15 Dec), `supabase/tests/security_test.sql` results in `BASTE_WORKFLOW_TEST_REPORT.md`.

## Keys, constraints, triggers, jobs
- 16 foreign keys; every child table references its parent (leads→partners/customers, offers→leads/partners, ledger→partners/leads, …).
- Checks: mobile format on every phone column, lead code format, status enums, `distance_km` 1–5000, rating 1–5, partner-stage leads must have a partner (added 15 Dec).
- **Added 15 Dec (`20261215113857_audit_hardening.sql`)**: unique "one accepted offer per lead", unique "one lead-fee charge per lead", unique Razorpay payment id, and 3 missing foreign-key indexes. Tested: a second charge or second winner is rejected by the database itself; a refund on the same lead is still allowed.
- Triggers: `updated_at` on leads/partners/customers; `leads_close_intake` closes follow-ups and withdraws offers when a lead is assigned/lost/spam/cancelled.
- pg_cron: `baste-run-timers` (every 5 min: expire offers → unassigned + admin follow-up; 0 failures in 2 days), `baste-prune` (rate counters), `baste-prune-auth` (OTP rows 30 days, auth log 90 days).
- Realtime: not used (partner and admin pages poll every 30–60 s). Fine at current volume.
- Storage: not used yet (vehicle documents arrive with the fleet phase).

## Functions (42)
Callable without login: `submit_lead`, `submit_partner_application`, `trip_lookup`, `customer_feedback` (each validates and rate-limits).
Callable when signed in: 20 role-checked functions (each re-checks admin / partner / customer inside).
Not callable by any client: 18 internal functions (`wallet_post`, `credit_topup`, `otp_*`, `identity_*`, `run_timers`, …).

## Performance
- Advisor "re-evaluated auth per row" on 3 policies — **fixed** (`20261215114129_rls_initplan.sql`), access re-tested unchanged.
- Advisor "multiple permissive policies" (admin + own-row on the same table): kept; negligible at this size, simpler to read.
- "Unused index" notices: expected with 3 leads.
- Lists are paged server-side (admin leads 50 per page; partner trips 200; customer trips 100).

## Drift between repo and live
- Live has two old migrations not in the repo (`enable_pg_net`, `drop_pg_net_probe`, 8 Dec): a one-off probe, net effect nothing. Everything else matches the repo files one-for-one.

## Missing for the full brief (NI)
`pricing_rules`, `pricing_history`, `quotations`, `bookings`, `booking_status_history`, `trips`, `fleet_owners`, `vehicles` (beyond partner cars), `vehicle_documents`, `drivers`, `driver_vehicle_assignments`, `vehicle_availability`, `payments`/`refunds` for customer money, `partner_commissions`, `notifications`, `customer_reviews` (ratings live on `leads` today), `support_tickets`.
