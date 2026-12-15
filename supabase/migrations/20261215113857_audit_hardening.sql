-- System audit 15 Dec 2026: database-level guarantees on top of the row locks in accept_offer/admin_assign.
-- A lead can be sold once: at most one accepted offer and at most one lead-fee charge per lead.
create unique index if not exists lead_offers_one_accepted_per_lead on public.lead_offers(lead_id) where status = 'accepted';
create unique index if not exists wallet_ledger_one_lead_fee_per_lead on public.wallet_ledger(lead_id) where kind = 'lead_fee';
-- A Razorpay payment can credit a wallet once (credit_topup already checks the order; this also stops reuse of a payment id).
create unique index if not exists topup_orders_payment_uq on public.topup_orders(razorpay_payment_id) where razorpay_payment_id is not null;
-- Foreign keys without an index (slow deletes / joins as data grows).
create index if not exists wallet_ledger_lead_idx on public.wallet_ledger(lead_id) where lead_id is not null;
create index if not exists topup_orders_partner_idx on public.topup_orders(partner_id, created_at desc);
create index if not exists followups_partner_idx on public.followups(partner_id) where partner_id is not null;
