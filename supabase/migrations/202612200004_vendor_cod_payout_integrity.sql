BEGIN;

-- Preserve the commission snapshot captured when a Paystack payment is verified.
-- Do not recalculate a paid order at delivery using a possibly changed vendor rate.
CREATE OR REPLACE FUNCTION public.orders_commission_calc()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
DECLARE
  v_rate numeric(7,4);
BEGIN
  IF NEW.status = 'delivered' AND OLD.status IS DISTINCT FROM 'delivered' THEN
    IF NEW.vendor_net IS NULL THEN
      SELECT COALESCE(
        NEW.commission_rate,
        (SELECT commission_rate FROM public.vendors WHERE id = NEW.vendor_id),
        (SELECT value::numeric FROM public.platform_settings WHERE key = 'commission_rate'),
        10
      ) INTO v_rate;

      IF v_rate < 0 OR v_rate > 100 THEN
        RAISE EXCEPTION 'Vendor commission rate is outside the allowed range.';
      END IF;

      NEW.commission_rate := v_rate;
      NEW.commission_amount := ROUND(NEW.total * v_rate / 100, 2);
      NEW.vendor_net := NEW.total - NEW.commission_amount;
    ELSE
      -- Recover incomplete legacy snapshots without overwriting a valid payout.
      IF NEW.commission_amount IS NULL
         OR (NEW.commission_amount = 0 AND NEW.vendor_net < NEW.total) THEN
        NEW.commission_amount := GREATEST(0, NEW.total - NEW.vendor_net);
      END IF;
      IF NEW.commission_rate IS NULL AND NEW.total > 0 THEN
        NEW.commission_rate := ROUND(NEW.commission_amount / NEW.total * 100, 4);
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

-- Pay-on-delivery and wallet-paid orders were not being credited to vendor
-- wallets on completion. Paystack orders already have a sale ledger entry and
-- are skipped here, so this trigger is idempotent across all payment methods.
CREATE OR REPLACE FUNCTION public.credit_vendor_order_payout()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_transaction_id uuid;
  v_payment_reference text;
BEGIN
  IF NEW.status::text <> 'delivered'
     OR NEW.payment_status::text <> 'paid'
     OR NEW.vendor_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.vendor_net IS NULL OR NEW.commission_amount IS NULL THEN
    RAISE EXCEPTION 'Vendor earnings were not calculated for this completed order.';
  END IF;

  -- The partial unique index guarantees one sale transaction per order.
  INSERT INTO public.vendor_transactions (
    vendor_id, order_id, type, gross, commission, amount, note
  )
  VALUES (
    NEW.vendor_id, NEW.id, 'sale', NEW.total, NEW.commission_amount,
    NEW.vendor_net, 'Completed Zenzora order ' || NEW.order_number
  )
  ON CONFLICT DO NOTHING
  RETURNING id INTO v_transaction_id;

  IF v_transaction_id IS NULL THEN
    RETURN NEW;
  END IF;

  INSERT INTO public.vendor_wallets (
    vendor_id, available_balance, total_earned, total_commission, updated_at
  )
  VALUES (NEW.vendor_id, 0, 0, 0, now())
  ON CONFLICT (vendor_id) DO NOTHING;

  -- The financial guard only permits trusted server-side ledger writes.
  PERFORM set_config('quickeats.internal_financial_write', 'order_change', true);

  UPDATE public.vendor_wallets
  SET available_balance = available_balance + NEW.vendor_net,
      total_earned = total_earned + NEW.vendor_net,
      total_commission = total_commission + NEW.commission_amount,
      updated_at = now()
  WHERE vendor_id = NEW.vendor_id;

  PERFORM set_config('quickeats.internal_financial_write', '', true);

  v_payment_reference := coalesce(
    nullif(NEW.payment_reference, ''),
    'COD:' || NEW.id::text
  );

  INSERT INTO public.platform_earnings (
    order_id, gross_food, commission, delivery_fee, payment_reference
  )
  VALUES (
    NEW.id, NEW.total, NEW.commission_amount, NEW.delivery_fee, v_payment_reference
  )
  ON CONFLICT (order_id) DO NOTHING;

  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('quickeats.internal_financial_write', '', true);
  RAISE;
END;
$function$;

DROP TRIGGER IF EXISTS trg_credit_vendor_order_payout ON public.orders;
CREATE TRIGGER trg_credit_vendor_order_payout
AFTER UPDATE OF status, payment_status ON public.orders
FOR EACH ROW
EXECUTE FUNCTION public.credit_vendor_order_payout();

-- Remove the unsafe default search path from the service-role payment processor.
ALTER FUNCTION public.process_quickeats_paid_order(text, bigint) SET search_path = '';

COMMIT;
