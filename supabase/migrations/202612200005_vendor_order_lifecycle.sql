BEGIN;

-- Preserve the full vendor lifecycle: new -> vendor_accepted -> preparing
-- -> ready_for_pickup. Each decision locks the order and checks ownership.
CREATE OR REPLACE FUNCTION public.vendor_decide_order(
  p_order_id uuid,
  p_decision text
)
RETURNS public.orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_vendor_id uuid;
  v_order public.orders%rowtype;
  v_decision text := lower(btrim(coalesce(p_decision,'')));
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;

  SELECT id INTO v_vendor_id
  FROM public.vendors
  WHERE owner_id = auth.uid()
  ORDER BY created_at
  LIMIT 1;

  IF v_vendor_id IS NULL THEN
    RAISE EXCEPTION 'No vendor store is linked to this account.';
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
    AND vendor_id = v_vendor_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found for this vendor.';
  END IF;

  IF v_decision = 'accept' AND v_order.status = 'new' THEN
    UPDATE public.orders
    SET status = 'vendor_accepted',
        accepted_at = coalesce(accepted_at,now()),
        updated_at = now()
    WHERE id = p_order_id
    RETURNING * INTO v_order;

  ELSIF v_decision = 'prepare' AND v_order.status = 'vendor_accepted' THEN
    UPDATE public.orders
    SET status = 'preparing',
        preparing_at = coalesce(preparing_at,now()),
        updated_at = now()
    WHERE id = p_order_id
    RETURNING * INTO v_order;

  ELSIF v_decision = 'reject' AND v_order.status = 'new' THEN
    UPDATE public.orders
    SET status = 'cancelled',
        cancelled_at = coalesce(cancelled_at,now()),
        cancel_reason = 'Vendor rejected',
        updated_at = now()
    WHERE id = p_order_id
    RETURNING * INTO v_order;

  ELSIF v_decision = 'ready' AND v_order.status = 'preparing' THEN
    UPDATE public.orders
    SET status = 'ready_for_pickup',
        ready_at = coalesce(ready_at,now()),
        updated_at = now()
    WHERE id = p_order_id
    RETURNING * INTO v_order;

  ELSE
    RAISE EXCEPTION 'Action "%" is not allowed while order status is "%".',
      v_decision, v_order.status;
  END IF;

  RETURN v_order;
END;
$function$;

CREATE OR REPLACE FUNCTION public.vendor_apply_offline_action(
  p_action_id uuid,
  p_action_type text,
  p_payload jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  actor uuid := auth.uid();
  existing public.vendor_action_receipts%rowtype;
  vendor_row public.vendors%rowtype;
  order_row public.orders%rowtype;
  item_row public.menu_items%rowtype;
  output jsonb;
  requested_status text;
  decision text;
  prep_minutes integer;
  stock_value boolean;
  order_id_value uuid;
BEGIN
  IF actor IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.';
  END IF;

  IF p_action_id IS NULL
     OR p_action_type NOT IN ('order_status','prep_time','stock_toggle')
     OR p_payload IS NULL THEN
    RAISE EXCEPTION 'Invalid offline action.';
  END IF;

  SELECT * INTO existing
  FROM public.vendor_action_receipts
  WHERE user_id = actor AND action_id = p_action_id;

  IF FOUND THEN
    IF existing.action_type <> p_action_type OR existing.payload <> p_payload THEN
      RAISE EXCEPTION 'This action ID was already used for a different action.';
    END IF;
    RETURN coalesce(existing.result,jsonb_build_object('duplicate',true));
  END IF;

  SELECT * INTO vendor_row
  FROM public.vendors
  WHERE owner_id = actor
  ORDER BY created_at
  LIMIT 1;

  IF vendor_row.id IS NULL THEN
    RAISE EXCEPTION 'Vendor profile not found.';
  END IF;

  IF p_action_type = 'order_status' THEN
    requested_status := nullif(lower(btrim(coalesce(p_payload->>'status',''))),'');
    order_id_value := (p_payload->>'order_id')::uuid;

    IF requested_status IS NULL OR order_id_value IS NULL THEN
      RAISE EXCEPTION 'Order ID or status is missing.';
    END IF;

    SELECT * INTO order_row
    FROM public.orders
    WHERE id = order_id_value AND vendor_id = vendor_row.id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Order not found for this vendor.';
    END IF;

    decision := CASE
      WHEN requested_status IN ('vendor_accepted','accepted') THEN 'accept'
      -- Backward compatibility: old clients used "preparing" as the Accept action.
      WHEN requested_status = 'preparing' AND order_row.status = 'new' THEN 'accept'
      WHEN requested_status = 'preparing' AND order_row.status = 'vendor_accepted' THEN 'prepare'
      WHEN requested_status = 'cancelled' THEN 'reject'
      WHEN requested_status IN ('ready_for_pickup','ready_for_rider','ready') THEN 'ready'
      ELSE NULL
    END;

    IF decision IS NULL THEN
      RAISE EXCEPTION 'Unsupported or stale vendor order action for status "%".',order_row.status;
    END IF;

    order_row := public.vendor_decide_order(order_id_value,decision);
    output := to_jsonb(order_row);

  ELSIF p_action_type = 'prep_time' THEN
    prep_minutes := (p_payload->>'minutes')::integer;

    IF prep_minutes IS NULL OR prep_minutes < 5 OR prep_minutes > 120 THEN
      RAISE EXCEPTION 'Preparation time must be between 5 and 120 minutes.';
    END IF;

    UPDATE public.orders
    SET est_prep_mins = prep_minutes, updated_at = now()
    WHERE id = (p_payload->>'order_id')::uuid
      AND vendor_id = vendor_row.id
      AND status IN ('new','vendor_accepted','preparing')
    RETURNING * INTO order_row;

    IF order_row.id IS NULL THEN
      RAISE EXCEPTION 'Order is no longer available for this action.';
    END IF;

    output := to_jsonb(order_row);

  ELSE
    stock_value := (p_payload->>'in_stock')::boolean;

    IF stock_value IS NULL THEN
      RAISE EXCEPTION 'Stock value is missing.';
    END IF;

    UPDATE public.menu_items
    SET in_stock = stock_value, stock_pause_until = NULL
    WHERE id = (p_payload->>'item_id')::uuid
      AND vendor_id = vendor_row.id
    RETURNING * INTO item_row;

    IF item_row.id IS NULL THEN
      RAISE EXCEPTION 'Menu item not found.';
    END IF;

    output := to_jsonb(item_row);
  END IF;

  INSERT INTO public.vendor_action_receipts(user_id,action_id,action_type,payload,result)
  VALUES(actor,p_action_id,p_action_type,p_payload,output);

  RETURN output;
END;
$function$;


-- Do not allow the legacy four-digit pickup PIN to bypass the dedicated
-- six-digit rider/vendor handover code.
CREATE OR REPLACE FUNCTION public.guard_vendor_handover_code()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status::text = 'picked_up'
     AND OLD.status::text IS DISTINCT FROM 'picked_up'
     AND current_setting('zenzora.vendor_handover_verified', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Rider pickup must be verified with the six-digit vendor handover code.';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_vendor_handover_code ON public.orders;
CREATE TRIGGER trg_guard_vendor_handover_code
BEFORE UPDATE OF status ON public.orders
FOR EACH ROW
EXECUTE FUNCTION public.guard_vendor_handover_code();

CREATE OR REPLACE FUNCTION public.rider_confirm_vendor_handover(
  p_order_id uuid,
  p_code text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_result jsonb;
BEGIN
  PERFORM set_config('zenzora.vendor_handover_verified','on',true);
  v_result := public.rider_verify_vendor_pickup_code(p_order_id,p_code);
  PERFORM set_config('zenzora.vendor_handover_verified','',true);
  RETURN v_result;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('zenzora.vendor_handover_verified','',true);
  RAISE;
END;
$function$;

REVOKE ALL ON FUNCTION public.rider_verify_vendor_pickup_code(uuid,text)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.rider_confirm_vendor_handover(uuid,text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rider_confirm_vendor_handover(uuid,text)
  TO authenticated;

REVOKE ALL ON FUNCTION public.vendor_get_order_pickup_code(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vendor_get_order_pickup_code(uuid)
  TO authenticated;

-- Retire the old vendor-entered 4-digit path; the vendor now shows the
-- six-digit code and the assigned rider verifies it in the rider app.
REVOKE ALL ON FUNCTION public.vendor_verify_rider_pickup_code(uuid,text)
  FROM PUBLIC, anon, authenticated;

-- Use the dedicated six-digit vendor handover-code flow on both apps.
ALTER FUNCTION public.vendor_get_order_pickup_code(uuid) SET search_path = '';
ALTER FUNCTION public.rider_verify_vendor_pickup_code(uuid, text) SET search_path = '';
ALTER FUNCTION public.create_vendor_order_pickup_code() SET search_path = '';

COMMIT;
