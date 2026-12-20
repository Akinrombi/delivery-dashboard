BEGIN;

SELECT plan(4);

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
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'orders'
      AND t.tgname = 'trg_guard_cod_delivery_cash_confirmation'
      AND NOT t.tgisinternal
  ),
  'COD delivery requires the rider cash-collection confirmation path'
);

SELECT ok(
  has_function_privilege('authenticated','public.rider_complete_delivery_with_payment(uuid,text,boolean)','EXECUTE'),
  'authenticated riders can call the delivery confirmation RPC'
);

SELECT ok(
  NOT has_function_privilege('anon','public.rider_complete_delivery_with_payment(uuid,text,boolean)','EXECUTE'),
  'anonymous users cannot call the delivery confirmation RPC'
);

SELECT * FROM finish();

ROLLBACK;
