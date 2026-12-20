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


-- Prevent a rider from completing a cash-on-delivery order without explicitly
-- confirming collection. The rider RPC below sets a transaction-local flag
-- only after checking the assigned approved rider and the delivery PIN.
CREATE OR REPLACE FUNCTION public.guard_cod_delivery_cash_confirmation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status::text = 'delivered'
     AND OLD.status::text IS DISTINCT FROM 'delivered'
     AND NEW.customer_payment_method = 'pay_on_delivery'
     AND NEW.payment_status::text IS DISTINCT FROM 'paid'
     AND current_setting('zenzora.cash_collection_verified', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Cash collection must be confirmed in the rider app before completing this COD order.';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_cod_delivery_cash_confirmation ON public.orders;
CREATE TRIGGER trg_guard_cod_delivery_cash_confirmation
BEFORE UPDATE OF status ON public.orders
FOR EACH ROW
EXECUTE FUNCTION public.guard_cod_delivery_cash_confirmation();

CREATE OR REPLACE FUNCTION public.rider_complete_delivery_with_payment(
  p_order_id uuid,
  p_verification_code text,
  p_cash_collected boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_result jsonb;
  v_is_cod boolean;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN jsonb_build_object('success',false,'message','Authentication required.');
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND
     OR NOT EXISTS (
       SELECT 1 FROM public.riders r
       WHERE r.id = v_order.rider_id
         AND r.user_id = auth.uid()
         AND r.approval_status = 'approved'
     ) THEN
    RETURN jsonb_build_object('success',false,'message','This order is not assigned to your approved rider account.');
  END IF;

  IF v_order.status::text <> 'arrived_at_customer' THEN
    RETURN jsonb_build_object('success',false,'message','Arrive at the customer location before completing delivery.');
  END IF;

  IF trim(coalesce(p_verification_code,'')) IS DISTINCT FROM v_order.delivery_code THEN
    RETURN jsonb_build_object('success',false,'message','Incorrect delivery PIN.');
  END IF;

  v_is_cod := coalesce(v_order.customer_payment_method = 'pay_on_delivery',false)
    AND v_order.payment_status::text IS DISTINCT FROM 'paid';

  IF v_is_cod AND p_cash_collected IS DISTINCT FROM true THEN
    RETURN jsonb_build_object('success',false,'message','Confirm that you collected the cash from the customer before completing this order.');
  END IF;

  IF NOT v_is_cod AND v_order.payment_status::text IS DISTINCT FROM 'paid' THEN
    RETURN jsonb_build_object('success',false,'message','Payment has not been confirmed. Contact Zenzora support before completing delivery.');
  END IF;

  IF v_is_cod THEN
    PERFORM set_config('zenzora.cash_collection_verified','on',true);
  END IF;

  v_result := public.update_order_status(
    p_order_id,
    'delivered'::public.order_status_enum,
    p_verification_code
  );

  PERFORM set_config('zenzora.cash_collection_verified','',true);

  IF coalesce((v_result->>'success')::boolean,false) IS NOT TRUE THEN
    RETURN v_result;
  END IF;

  IF v_is_cod THEN
    PERFORM set_config('quickeats.internal_financial_write','order_change',true);
    UPDATE public.orders
    SET payment_status = 'paid',
        payment_paid_at = coalesce(payment_paid_at,now()),
        updated_at = now()
    WHERE id = p_order_id;
    PERFORM set_config('quickeats.internal_financial_write','',true);
  END IF;

  RETURN jsonb_build_object(
    'success',true,
    'message',CASE WHEN v_is_cod
      THEN 'Delivery confirmed and cash collection recorded.'
      ELSE 'Delivery confirmed.'
    END
  );
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('zenzora.cash_collection_verified','',true);
  RAISE;
END;
$function$;

REVOKE ALL ON FUNCTION public.rider_complete_delivery_with_payment(uuid,text,boolean)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rider_complete_delivery_with_payment(uuid,text,boolean)
  TO authenticated;

-- Pin the legacy rider status RPC to a safe search path as well.
ALTER FUNCTION public.update_order_status(uuid, public.order_status_enum, text)
  SET search_path = '';

-- Use the same commission-rate fallback for Paystack, wallet and COD orders.
CREATE OR REPLACE FUNCTION public.process_quickeats_paid_order(
  p_reference text,
  p_amount_kobo bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  o public.orders%rowtype;
  v public.vendors%rowtype;
  v_rate numeric(7,4);
  v_commission numeric(12,2);
  v_net numeric(12,2);
BEGIN
  IF coalesce(auth.role(), '') <> 'service_role' THEN
    RAISE EXCEPTION 'service role required';
  END IF;

  IF p_reference IS NULL OR length(trim(p_reference)) < 6
     OR p_amount_kobo IS NULL OR p_amount_kobo < 1 THEN
    RAISE EXCEPTION 'invalid payment verification arguments';
  END IF;

  SELECT * INTO o
  FROM public.orders
  WHERE payment_reference = p_reference
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'order reference not found';
  END IF;

  IF p_amount_kobo <> round((coalesce(o.total,0) - coalesce(o.discount_amount,0) - coalesce(o.wallet_amount,0) + coalesce(o.delivery_fee,0)) * 100)::bigint THEN
    RAISE EXCEPTION 'verified amount does not match order total';
  END IF;

  IF o.payment_status = 'paid' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.vendor_transactions
      WHERE order_id=o.id AND type='sale'
    ) AND NOT EXISTS (
      SELECT 1 FROM public.platform_earnings WHERE order_id=o.id
    ) THEN
      RAISE EXCEPTION 'order marked paid but earnings ledger is incomplete; admin reconciliation required';
    END IF;
    RETURN jsonb_build_object(
      'ok',true,'already_processed',true,'order_id',o.id,'order_number',o.order_number
    );
  END IF;

  SELECT * INTO v FROM public.vendors WHERE id=o.vendor_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'vendor not found';
  END IF;

  v_rate := coalesce(
    v.commission_rate,
    (SELECT value::numeric FROM public.platform_settings WHERE key='commission_rate'),
    10
  );
  IF v_rate < 0 OR v_rate > 100 THEN
    RAISE EXCEPTION 'vendor commission rate out of range';
  END IF;

  v_commission := round(coalesce(o.total,0) * v_rate / 100, 2);
  v_net := round(coalesce(o.total,0) - v_commission, 2);

  INSERT INTO public.vendor_wallets(
    vendor_id,available_balance,total_earned,total_commission,updated_at
  )
  VALUES(v.id,0,0,0,now())
  ON CONFLICT(vendor_id) DO NOTHING;

  UPDATE public.vendor_wallets
  SET available_balance=available_balance+v_net,
      total_earned=total_earned+v_net,
      total_commission=total_commission+v_commission,
      updated_at=now()
  WHERE vendor_id=v.id;

  INSERT INTO public.vendor_transactions(
    vendor_id,order_id,type,gross,commission,amount,note
  )
  VALUES(
    v.id,o.id,'sale',coalesce(o.total,0),v_commission,v_net,
    'Paid Zenzora order '||o.order_number
  );

  INSERT INTO public.platform_earnings(
    order_id,gross_food,commission,delivery_fee,payment_reference
  )
  VALUES(o.id,coalesce(o.total,0),v_commission,coalesce(o.delivery_fee,0),p_reference);

  UPDATE public.orders
  SET payment_status='paid',
      payment_paid_at=coalesce(payment_paid_at,now()),
      status=case when status='awaiting_payment'
        then 'new'::public.order_status_enum else status end,
      wa_pending=false,
      commission_rate=v_rate,
      commission_amount=v_commission,
      vendor_net=v_net,
      updated_at=now()
  WHERE id=o.id;

  RETURN jsonb_build_object(
    'ok',true,'already_processed',false,'order_id',o.id,'order_number',o.order_number,
    'food_subtotal',coalesce(o.total,0),'delivery_fee',coalesce(o.delivery_fee,0),
    'commission',v_commission,'vendor_net',v_net
  );
END;
$function$;

COMMIT;
