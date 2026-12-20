# Zenzora production hardening deployment order

Apply these migrations to the production Supabase project in the exact order shown below. Do not distribute the updated Rider APK or deploy the matching vendor UI until the database migrations are complete.

1. `202612200001_vendor_production_hardening.sql`
   - Removes direct browser order creation/deletion/truncate privileges.
   - Hardens vendor RPC search paths and adds the vendor order-listing index.
2. `202612200002_whatsapp_webhook_reliability.sql`
   - Adds retryable WhatsApp webhook message claims and service-role-only RPC access.
3. `202612200003_atomic_whatsapp_order_creation.sql`
   - Adds atomic WhatsApp checkout validation for store status, menu ownership, stock, expected price and delivery fee.
4. `202612200004_vendor_cod_payout_integrity.sql`
   - Preserves commission snapshots, credits vendor earnings once, and requires explicit rider cash collection for unpaid COD deliveries.
5. `202612200005_vendor_order_lifecycle.sql`
   - Enforces accept → prepare → ready transitions and the six-digit vendor/rider pickup handover.

## Pre-deployment checks

- Customer order creation must continue through the trusted `create-customer-order` Edge Function; clients must not insert rows directly into `public.orders`.
- The WhatsApp bot must use the Supabase service-role key for its two service-role-only RPCs.
- Set `META_APP_SECRET` in the WhatsApp Render service before deploying the fail-closed webhook code. Never put this secret in GitHub or chat.
- Keep the WhatsApp Render service at one instance until distributed per-phone session locking is implemented.
- The rider app's COD and six-digit pickup flows depend on migrations 004 and 005.
- Vendor menu options are stored by the vendor dashboard but are not yet consumed by the customer app or the current Meta Flow definition; do not promise option/modifier checkout until that integration is completed.

## Verification after migration

1. Test a customer Paystack order with no discount.
2. Test a customer Paystack order with a promo/Prime discount.
3. Test a wallet-paid order through delivery.
4. Test a COD order: the rider must not complete it without checking cash collection; after confirmation, exactly one vendor sale transaction and one rider payout should be recorded.
5. Test pickup handover: vendor reveals the six-digit code; assigned rider enters it; wrong codes are rejected and lockout is enforced.
6. Test Vendor A cannot read, update, delete or create orders for Vendor B.
7. Test an offline vendor action is replayed once and only by its original vendor account.
8. Test WhatsApp menu price/stock changes between cart review and checkout; checkout must reject stale price or unavailable items.

The migration files and read-only SQL regression assertions were validated in a transaction and rolled back. A real order/payout smoke test still needs to be run after applying the migrations in a staging database or during a controlled test order.
