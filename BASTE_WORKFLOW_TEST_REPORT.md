# Workflow test report

15 Dec 2026. "SQL" = run against the live database inside `BEGIN … ROLLBACK` (nothing kept). "Browser" = headless Chromium against this repo with the backend mocked. "Live" = real production call.

## The 17 lifecycle tests from the brief

| # | Test | Result | Evidence |
|---|---|---|---|
| 1 | New customer submits an enquiry | **PASS** | Browser: form → `submit_lead` payload; SQL: `submit_lead` as `anon` returns ok |
| 2 | Enquiry saved in Supabase | **PASS** | SQL: lead row + timeline + admin follow-up created |
| 3 | Admin sees it | **PASS** | Admin reads `leads` / follow-ups (RLS admin); browser: follow-up card renders |
| 4 | System finds eligible partners | **PASS** | SQL: approved + right car + enough balance offered; ₹100 wallet and pending partner not offered |
| 5 | Two partners accept simultaneously | **PASS** | Live: two sessions at the same moment; B waited on A's lock |
| 6 | Only one buys the lead | **PASS** | Live: lead assigned to A, B's offer "withdrawn" |
| 7 | Correct wallet deduction | **PASS** | Live: A 1000 → 700 (300 km × ₹1), one `lead_fee` row; SQL: 200 km → ₹200, true-up +60 km → ₹60, ledger sum = balance |
| 8 | Partner submits a quotation | **NOT IMPLEMENTED** | no quotation table or screen |
| 9 | Customer confirms the quotation | **NOT IMPLEMENTED** | — |
| 10 | Booking generated | **NOT IMPLEMENTED** | the lead itself is the booking today |
| 11 | Fleet owner assigns a vehicle | **NOT IMPLEMENTED** | — |
| 12 | Driver receives assignment | **NOT IMPLEMENTED** | — |
| 13 | Driver updates progress | **NOT IMPLEMENTED** | partner can mark contacted / completed only |
| 14 | Trip completed | **PASS (partner-reported)** | SQL: completed with actual km, cannot complete twice |
| 15 | Payment status updated | **NOT IMPLEMENTED** | customer pays outside the system (razorpay.me) |
| 16 | Customer submits a review | **PASS** | SQL + browser: OTP-verified rating; link rating unverified; Google review link after 4–5★ |
| 17 | Admin sees the complete journey | **PARTIAL** | timeline of enquiry → offers → accept → contacted → completed → feedback; no quotation/booking/driver stages yet |

## Failure scenarios

| Scenario | Result |
|---|---|
| Insufficient wallet balance | **PASS** — refused "Wallet ₹100 is less than the lead fee ₹200", nothing deducted, lead still open |
| Unapproved partner | **PASS** — not offered; cannot be assigned by admin; OTP login refused for non-partners |
| Invalid OTP / expired OTP / reused OTP | **PASS** (SQL + live reuse refused) |
| Duplicate lead acceptance | **PASS** (sequential, simultaneous, and database unique index) |
| Failed payment | **PASS for top-ups** — failed Razorpay order leaves no credit (2 real failed orders on 10 Dec, wallet stayed ₹0) |
| Duplicate webhook | **PASS** — second delivery returns "already", no second credit |
| Invalid booking status | **PASS for leads** — partner-stage without partner refused; complete twice refused; customer/partner cannot change others |
| Unauthorised customer access | **PASS** |
| Unauthorised driver access | **NOT TESTED** — no driver role exists |
| Notification provider failure | **PASS for SMS** — failed SMS marks the code unusable and tells the user; no WhatsApp/email system exists |
| Missing vehicle / driver | **NOT IMPLEMENTED** |

## Other suites run
- `supabase/tests/phase1_test.sql` + `phase2_test.sql`: PASS against live functions.
- Browser `e2e.cjs` 19/19, `admincheck.cjs` 4/4, verified-cab form 1/1, `sweep.cjs` 189 page views clean.
- Live OTP on the owner's number: SMS delivered, code accepted, session issued, existing partner login reused (no duplicate), 1 enquiry linked, reused code refused.

## Not tested
- Website OTP login typed on a real phone (server side proven; owner to try `/account/` and `/partner/`).
- A real Razorpay payment (needs working keys; no real money moved during the audit).
- Partner approval Edge Function today (last used successfully 10 Dec).
