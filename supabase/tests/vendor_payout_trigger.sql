BEGIN;

DO $test$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid=t.tgrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='orders'
      AND t.tgname='trg_credit_vendor_order_payout' AND NOT t.tgisinternal
  ) THEN
    RAISE EXCEPTION 'Vendor payout trigger is missing.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid=t.tgrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='orders'
      AND t.tgname='trg_guard_cod_delivery_cash_confirmation' AND NOT t.tgisinternal
  ) THEN
    RAISE EXCEPTION 'COD cash collection guard is missing.';
  END IF;
  IF NOT has_function_privilege('authenticated','public.rider_complete_delivery_with_payment(uuid,text,boolean)','EXECUTE')
     OR has_function_privilege('anon','public.rider_complete_delivery_with_payment(uuid,text,boolean)','EXECUTE') THEN
    RAISE EXCEPTION 'Rider COD completion RPC grants are incorrect.';
  END IF;
  IF NOT has_function_privilege('authenticated','public.rider_confirm_vendor_handover(uuid,text)','EXECUTE')
     OR has_function_privilege('anon','public.rider_confirm_vendor_handover(uuid,text)','EXECUTE')
     OR has_function_privilege('authenticated','public.rider_verify_vendor_pickup_code(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Six-digit rider handover RPC grants are incorrect.';
  END IF;
  IF NOT has_function_privilege('authenticated','public.vendor_get_order_pickup_code(uuid)','EXECUTE')
     OR has_function_privilege('anon','public.vendor_get_order_pickup_code(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Vendor handover code RPC grants are incorrect.';
  END IF;
  IF has_function_privilege('authenticated','public.vendor_verify_rider_pickup_code(uuid,text)','EXECUTE')
     OR has_function_privilege('authenticated','public.rider_verify_vendor_pickup_code(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'Legacy pickup-code bypass RPCs are still callable.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid=t.tgrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='orders'
      AND t.tgname='trg_guard_vendor_handover_code' AND NOT t.tgisinternal
  ) THEN
    RAISE EXCEPTION 'Legacy pickup PIN bypass guard is missing.';
  END IF;
END;
$test$;

ROLLBACK;
