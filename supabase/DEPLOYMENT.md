# Zenzora production hardening deployment

The canonical Supabase migration history is maintained in **Akinrombi/Akinrombi-zenzora-customer-app** under `supabase/migrations/`. Do not apply duplicate migration files from this Vendor repository.

The following migrations have been applied to the connected Supabase project and are recorded in the canonical repository's production-hardening PR:

- `20261220095808_vendor_production_hardening.sql`
- `20261220095821_whatsapp_webhook_reliability.sql`
- `20261220095829_atomic_whatsapp_order_creation.sql`
- `20261220095855_vendor_cod_payout_integrity.sql`
- `20261220095904_vendor_order_lifecycle.sql`
- `20261220095950_preserve_order_time_commission_at_delivery.sql`

The production SQL regression assertions for order protection, vendor lifecycle, and payout/handover triggers passed in rollback-only transactions. Function grants and critical triggers were verified separately.

## Deployment requirements

- Customer and WhatsApp order creation must use their trusted server-side RPC/Edge Function paths. Do not restore direct client INSERT/DELETE access to `public.orders`.
- WhatsApp service RPCs require the Supabase service-role key.
- Add `META_APP_SECRET` directly to the WhatsApp Render service from Meta App Dashboard before deploying the fail-closed webhook branch. Never place the secret in GitHub or chat.
- The Rider web/native and Vendor native handover UI changes must be deployed with the six-digit pickup and COD RPC migrations already applied.
- Vendor menu options are stored by the Vendor dashboard but are not yet consumed by the customer app or the current Meta Flow definition; do not promise option/modifier checkout until that integration is completed.

## Controlled verification still required

1. Complete a test Paystack order and verify exactly one vendor sale ledger entry.
2. Complete a wallet-paid order and verify one vendor sale ledger entry.
3. Complete a COD order: rider must confirm cash collection; verify one vendor sale and one rider payout.
4. Test vendor six-digit pickup handover, including wrong-code rejection.
5. Test Vendor A cannot access Vendor B orders or payout data.
6. Test WhatsApp duplicate delivery, retry after failure, store pause, stale menu price and stock pause.

Do not declare production readiness until these controlled end-to-end tests pass.
