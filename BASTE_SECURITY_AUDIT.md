# Security audit (no data leakage)

15 Dec 2026. Negative tests were run as the real database roles (`anon`, `authenticated` with each user's id), not as the owner. Scripts: `supabase/tests/security_test.sql` (rolled back) and the simultaneous-accept run (test rows deleted afterwards).

## Role × data matrix (tested)

| Attempt | Result |
|---|---|
| Signed-out visitor reads customers / leads / OTP table | denied |
| Signed-out visitor calls `customer_trips` | denied |
| Partner B accepts partner A's offer by its id (IDOR) | refused "Offer not found" |
| Partner B completes / cancels a trip it does not own | refused "Trip not found" |
| Partner B sets its own wallet balance | denied (column revoked) |
| Partner B edits its own status / name directly | 0 rows (only admin may update) |
| Partner B inserts a wallet ledger row / makes itself admin | denied |
| Partner B calls `admin_wallet_adjust` / `credit_topup` | refused / denied |
| Partner B adds a car to partner A | refused by row-level security |
| Partner B reads other partners, other ledgers, the leads table | 0 rows each |
| Pending partner sees offers | 0 offers |
| Customer 1 sees customer 2's trip / rates it | not listed / refused |
| Customer calls admin or partner functions | refused |
| Customer sees other customers | only own record |
| Same offer accepted twice by its winner | refused, charged once |
| Two partners accept the same lead at the same moment (two live sessions) | one winner, one ₹300 charge, other refused and not charged |
| Second lead-fee charge or second "accepted" offer for one lead (written directly) | blocked by the database (unique indexes, new) |
| Razorpay credit with unknown order / wrong amount / repeated webhook | no credit / no credit / "already" |
| Wallet below ₹0 by admin action | refused unless the owner switches it on |
| Guessing the last 4 digits on `/trip.html` | blocked after 6 wrong tries per code per hour |
| OTP: wrong, expired, reused, 6th try, other purpose | all refused; 60 s / 5 per hour limits |

## Secrets
- Browser holds only the public Supabase key (by design; all data is protected by row-level security).
- 2Factor and Razorpay keys live only in Edge Function secrets; not in the repo, not in logs. `auth-otp` never returns the provider URL (it contains the key).
- Repo search for `service_role`, `rzp_live`, `rzp_test`, API keys: none outside server code reading `Deno.env`.

## Data shown to whom
- Partners see route, date, car, people, km and fee before accepting — **no name, number, message or address beyond the pickup/drop text**. Number appears only after paying.
- Customers see the partner's name and number only after a partner accepted.
- Google Analytics receives page, route and trip type only — never names or numbers.
- Admin sees everything (intended).

## Sessions
Supabase sessions (1-hour access token, refresh token). Sign-out on every dashboard. Dashboards are plain pages: changing the URL or a role value in the browser gives nothing, because every read and write is checked in the database.

## Open items (owner)
1. **Public sign-ups are still on** in Supabase Auth. Nothing can be read with such an account (tested), but switch it off: Authentication → Sign In / Providers → "Allow new users to sign up" off. OTP and admin keep working.
2. **Leaked-password protection** off (advisor) — Authentication → Passwords → on.
3. Lead form spam protection is per phone number only; add Cloudflare Turnstile if spam appears.
4. A partner rejected by admin is banned completely; if the same number is also a customer, that customer login is blocked too (edge case, acceptable).

## Fixed during the audit
- Database-level "sold once" guarantee (unique indexes).
- Admin page's public "Create login" button removed.
