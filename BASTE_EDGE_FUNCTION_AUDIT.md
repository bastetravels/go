# Edge Function audit

Live on `dkzydorfhberrecvpzqs`, 15 Dec 2026. Secrets are only in Supabase → Edge Functions → Secrets; none are in the repo or the website. Values were never read or printed during the audit.

| Function | Version | JWT check | Who may call | Validation | Secrets needed | Status |
|---|---|---|---|---|---|---|
| `auth-otp` | v1 | off (own checks) | anyone | 10-digit mobile, purpose customer/partner, 6-digit code; 60 s cooldown, 5 codes/hour/number, 30/hour/IP, 5 tries/code, 5-min expiry, single use; codes stored as HMAC only | `TWOFACTOR_API_KEY`, `TWOFACTOR_TEMPLATE` (set), optional `OTP_PEPPER` | **VW live** (real SMS + login on the owner's number) |
| `partner-account` | v5 | on | admin only (checked against `admins`) | action + partner id | none | VW (code; used live on 10 Dec to approve the partner) |
| `wallet-topup` | v7 (15 Dec) | on | approved partner only | ₹500–₹1,00,000, integer | `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET` (present) | **EXT**: Razorpay refuses the order (both 10 Dec attempts). v7 now logs Razorpay's reason and the key mode (live/test) to the function logs, adds a 15 s timeout, and tells the partner to pay by UPI |
| `razorpay-webhook` | v4 | off (HMAC) | Razorpay | HMAC-SHA256 of the raw body with `RAZORPAY_WEBHOOK_SECRET`, constant-time compare; only `payment.captured` / `order.paid`; credits through idempotent `credit_topup` (amount must match the order) | `RAZORPAY_WEBHOOK_SECRET` | Credit path VW in SQL (wrong amount, unknown order and duplicate delivery all refused). Live webhook NT — no successful payment yet; whether the secret is set could not be read |

Common to all: JSON errors with safe wording, no stack traces to the browser, `console.error` for failures (Supabase → Functions → Logs).
CORS: `auth-otp` allows only bastetravels.com (+ localhost for testing); the others answer any origin but require a signed-in token (wallet-topup, partner-account) or a Razorpay signature (webhook).
Retries: none automatic — every write is idempotent where retried by Razorpay; OTP sending is never retried (avoids double SMS).

## Not built (NI)
Quotation, booking, fleet, driver, notification (WhatsApp/SMS/email) and report functions from the brief. Most list/read operations are deliberately database functions (RPC) rather than Edge Functions — one network hop, same security.

## How to see why a top-up fails
Supabase → Edge Functions → `wallet-topup` → Logs → look for `Razorpay refused the order: 401 BAD_REQUEST_ERROR Authentication failed key mode: test|live`. 401 = the key id and secret are not a matching pair.
