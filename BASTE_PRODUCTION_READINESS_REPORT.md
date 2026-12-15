# Production readiness

| Area | Ready for real customers? | Why |
|---|---|---|
| Website, enquiry capture, Google Ads tracking | **Yes** | All forms save to the database (one fixed today), WhatsApp hand-off never blocked, one conversion per page view, 189 page views clean on phone/tablet/desktop |
| Lead marketplace (offer → first accept → fee → contact → complete → customer check) | **Yes, technically** | Proven incl. simultaneous accept and duplicate protection. **Commercially blocked**: no partner can top up online (E1) |
| Partner wallets | **Yes (manual top-up)** | Ledger exact, no double credit/debit, no negative balance; online top-up waits on Razorpay keys |
| OTP login (customer, partner) | **Yes** | Proven live with a real SMS; owner to confirm on a phone via the website |
| Customer My trips | **Yes (enquiries and partner contact)** | Quotations/bookings/driver details not there yet |
| Admin control | **Yes for today's model** | No customer list or reports yet |
| Security / data isolation | **Yes** | Every negative test refused; two Auth switches pending (E3) |
| Quotations, bookings, fleet, drivers, notifications, pricing rules, customer payments | **No — not built** | See `BASTE_REMAINING_ISSUES.md` |
| Scalability | **Fine to thousands of enquiries** | Indexed, server-paged, money in single locked transactions, background timers; add realtime + a notification queue with the next phases |

Deployment: GitHub Pages from `main` (2-minute publish, last deploy `f802dbd` succeeded). Database changes are versioned in `supabase/migrations` and tested before applying.
