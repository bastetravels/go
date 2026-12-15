# Remaining issues (15 Dec 2026)

## Blocked by external configuration (owner)
| # | Issue | Impact | What to do |
|---|---|---|---|
| E1 | Razorpay refuses partner top-up orders | Partners cannot load wallets online → no partner has balance → **auto-offers find nobody** (2 of 3 real leads are "unassigned") | Razorpay → Settings → API Keys: one matching pair (both Live). Re-save `RAZORPAY_KEY_ID` + `RAZORPAY_KEY_SECRET` in Supabase. The `wallet-topup` log now shows Razorpay's exact reason. Meanwhile: UPI + admin "Top-up received". |
| E2 | Razorpay webhook secret / URL not confirmed | Successful online top-ups would not credit | Razorpay → Webhooks → `https://dkzydorfhberrecvpzqs.supabase.co/functions/v1/razorpay-webhook`, events `payment.captured`, `order.paid`; same secret saved as `RAZORPAY_WEBHOOK_SECRET`. |
| E3 | Public sign-ups on; leaked-password protection off | Low (tested: such accounts see nothing) | Two switches in Supabase → Authentication. |
| E4 | No alert channel for new leads | Leads wait until someone opens /admin/ | Choose: WhatsApp Business API number for Baste Travels, or SMS via 2Factor (already connected), or email. |

## Not implemented (from the brief) — next build, in dependency order
| Priority | Module | Needs |
|---|---|---|
| P1 | **Pricing rules** (per vehicle / city / partner / season, ₹1 vs ₹1.50, customer fares out of HTML), with rule id + rate stored on each charge | owner's rate table |
| P1 | **Quotations** (partner quotes km, rate, allowances, tolls, terms) → customer accepts with OTP → **booking** with its own id and status history | pricing rules |
| P2 | **Fleet owners** (register, approval, vehicles, documents in private storage, availability) | owner decides: are fleet owners separate from partners, or a partner type? |
| P2 | **Drivers** (OTP login, today's trips, start / reached / started / completed, report issue; customer number only when assigned and near pickup) | fleet owners |
| P2 | **Notifications** outbox (pending → sent → delivered / failed, retries; WhatsApp templates, SMS, email) | E4 decision; WhatsApp needs approved templates |
| P2 | Customer payments + receipts tied to bookings (Razorpay orders per booking, refunds) | bookings; E1 |
| P3 | Admin customer list, auth log view, reports (conversion, acceptance rate, partner performance, revenue by source) | — |
| P3 | Support / cancellation requests from the customer page | bookings |

## Known small issues (accepted for now)
- Customer fares (₹13 / ₹18 per km) live in `/pricing.json` and page text; the partner fee "₹1/km" is also advertising text on `/partners.html` — edit by hand if the setting changes (until pricing rules exist).
- The WhatsApp message carries the browser-made code; if the same trip is sent twice within 30 minutes the database keeps the first code (customer may quote the second).
- Partner and admin pages refresh by polling (30–60 s), not realtime.
- A rejected partner's login is banned; if the same number is also a customer, that login is blocked too.
- Two live-only probe migrations (`enable_pg_net`, `drop_pg_net_probe`) are not in the repo (no effect).
