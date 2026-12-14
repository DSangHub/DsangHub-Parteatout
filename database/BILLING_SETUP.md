# Parteatout advertising billing
BAP Consulting is the advertising merchant (live account acct_1CUeLLAHVk4mmSUG). Restaurant pickup food orders still use payment at the restaurant; these routes do not process food orders.

## Configuration
Set sensitive environment variables on the Vercel project. Do not put keys in code or logs.
- SUPABASE_URL=https://xceamvdvjnutaovqpsbr.supabase.co
- SUPABASE_SECRET_KEY (server-only secret/service role), or the existing SUPABASE_SERVICE_ROLE_KEY alias
- STRIPE_SECRET_KEY (restricted key, separate live and sandbox credentials)
- PARTEATOUT_STRIPE_MODE=test for the isolated sandbox preview; live only after an end-to-end sandbox test and go-live approval.
- PARTEATOUT_PAYMENTS_ENABLED=true only in the environment being tested or approved. Leaving it unset or false closes new Checkout creation. Existing webhooks continue reconciliation when mode and secrets are configured.
- STRIPE_WEBHOOK_SECRET and optionally STRIPE_THIN_WEBHOOK_SECRET / STRIPE_SNAPSHOT_WEBHOOK_SECRET for separate Stripe destinations.
- Optional STRIPE_PRICE_SINGLE, STRIPE_PRICE_MONTHLY_FIVE, STRIPE_PRICE_MONTHLY_UNLIMITED for existing matching USD catalog prices. Otherwise the server builds fixed, distinct plan price data. Recommended permanent catalog uses three distinct products and fixed price IDs.
- Stripe account read (live account validation), Checkout Sessions read/write, PaymentIntents, Charges, Subscriptions, Invoices, Invoice Payments, Disputes, Early Fraud Warnings, Prices read and Customer Portal Sessions write. Restrict keys to necessary operations.

Check `/api/billing-status` for non-secret configuration booleans (`activation`, `modeMatchesKey`, `database`, `webhook`) and key mode. Checkout requires all four checks. These checks do not prove credentials are valid or webhook deliveries have succeeded.

## Webhooks
Configure https://www.parteatout.com/api/stripe-webhook in live Workbench only for live mode. Use an isolated preview URL and sandbox signing secret for test mode. Snapshot v1 event names, or their v1-prefixed thin event equivalents if supported by Workbench, are:
checkout.session.completed
checkout.session.async_payment_succeeded
checkout.session.async_payment_failed
checkout.session.expired
invoice.paid
invoice.payment_failed
customer.subscription.created
customer.subscription.updated
customer.subscription.deleted
customer.subscription.paused
customer.subscription.resumed
charge.refunded
charge.dispute.created
radar.early_fraud_warning.created

Both formats re-fetch the Stripe object. Signature verification uses the raw body and matching endpoint secret. Event IDs and payment references are deduplicated transactionally. HTTP 503 means delivery should be retried; investigate the Stripe delivery logs for repeated failures. A test-mode payment records reconciliation but never creates a public entitlement. No ads are published on the return URL.

## Posting policy
$4.95 for one special lasting up to 7 days; $14.95 per paid monthly billing period for five distinct specials; $29.95 per paid monthly period for unlimited specials. First successful live payment automatically publishes the selected unexpired draft. Each paid renewal creates fresh credits tied to Stripe's invoiced period; restaurant staff can publish eligible drafts via Publish using paid credits. Existing publications end at the earlier of their advertised expiration and the paid period. A failed renewal doesn't extend credits; already-paid service remains through the end of its term unless Stripe marks the subscription unpaid, canceled, or paused. Refunds/disputes/early fraud warnings conservatively revoke the affected entitlement. Manual review is needed to restore access after a resolved dispute. 
Founding restaurants keep the separate 30-day free promotion. A pending checkout may be resumed; if a restaurant abandons the pending session, it may need to wait until Stripe sends checkout.session.expired (normally 24 hours). Subscription management uses Stripe's customer portal; configure cancellation and payment-method updates, and do not enable plan changes until plan-change reconciliation is implemented.

## Verification
Database migrations are recorded in Supabase and SQL files under database/. Rollback SQL tests verify registration, account numbers, menu link, founding offer, three plans, five-post limit, idempotency, payment failure, cancellation, risk revocation and test/live isolation. Run `node --test` or `node tests/billing-webhook.test.js` for mocked signature and checkout handling. Before launch, complete a real sandbox Checkout, inspect signed delivery status and sandbox ledger, confirm an actual restaurant email signup and login, then test a renewal. Confirm tax obligations/configure Stripe Tax before enabling automatic tax or accepting live fees.
