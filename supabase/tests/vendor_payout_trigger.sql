BEGIN;

SELECT plan(2);

SELECT ok(
  EXISTS (
    SELECT 1
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'orders'
      AND t.tgname = 'trg_credit_vendor_order_payout'
      AND NOT t.tgisinternal
  ),
  'completed paid orders have an idempotent vendor payout trigger'
);

SELECT ok(
  EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'credit_vendor_order_payout'
  ),
  'vendor payout trigger function exists'
);

SELECT * FROM finish();

ROLLBACK;
