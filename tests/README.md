# Baste Travels tests

## Database (`supabase/tests/*.sql`)
Run in the Supabase SQL editor wrapped in `begin; … rollback;` — nothing is kept.
- `phase1_test.sql`, `phase2_test.sql`: wallet floor, admin assign rules, trip-link guess limit, OTP rules, customer accounts.
- `security_test.sql`: every role tries to read or change what it must not (IDOR, wallet, admin, other customers), plus the money paths (lead fee, true-up, duplicate webhook, expiry). Expected answers are in the comments.

## Browser (`tests/browser`)
`cd tests/browser && npm install && npx playwright install chromium && npm test`
- `e2e.cjs`: customer OTP login → My trips → feedback; partner OTP fallback; booking pay link; enquiry saved + Google Ads conversion fires once.
- `admincheck.cjs`: admin lead fee text follows settings; wallet switch saves; no public sign-up button.
- `sweep.cjs`: every page at 360 / 768 / 1280 px — no horizontal scroll, no JavaScript errors.

## Simultaneous acceptance (manual, against the live database)
Two test partners get offers for one test lead; two SQL sessions call `accept_offer` at the same time.
Result on 15 Dec 2026: one winner, one ₹300 charge, the other refused and not charged. Test rows (marked ZZ) were deleted afterwards.
