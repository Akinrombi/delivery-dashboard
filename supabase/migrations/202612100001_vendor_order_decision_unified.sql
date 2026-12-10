-- Canonical vendor order decisions for Flutter and web dashboards.
-- Accept: new -> preparing. Reject: new -> cancelled. Ready: preparing -> ready_for_rider.
CREATE OR REPLACE FUNCTION public.vendor_decide_order(p_order_id uuid, p_decision text)
RETURNS public.orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth'
AS $function$
DECLARE
  v_vendor_id uuid;
  v_order public.orders;
  v_decision text := lower(btrim(coalesce(p_decision, '')));
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
  SELECT id INTO v_vendor_id FROM public.vendors WHERE owner_id = auth.uid() LIMIT 1;
  IF v_vendor_id IS NULL THEN RAISE EXCEPTION 'No vendor store is linked to this account'; END IF;

  SELECT * INTO v_order FROM public.orders
  WHERE id = p_order_id AND vendor_id = v_vendor_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found for this vendor'; END IF;

  IF v_decision = 'accept' AND v_order.status = 'new' THEN
    UPDATE public.orders SET status = 'preparing',
      accepted_at = coalesce(accepted_at, now()),
      preparing_at = coalesce(preparing_at, now()), updated_at = now()
    WHERE id = p_order_id RETURNING * INTO v_order;
  ELSIF v_decision = 'reject' AND v_order.status = 'new' THEN
    UPDATE public.orders SET status = 'cancelled',
      cancelled_at = coalesce(cancelled_at, now()),
      cancel_reason = 'Vendor rejected', updated_at = now()
    WHERE id = p_order_id RETURNING * INTO v_order;
  ELSIF v_decision = 'ready' AND v_order.status = 'preparing' THEN
    UPDATE public.orders SET status = 'ready_for_pickup',
      ready_at = coalesce(ready_at, now()), updated_at = now()
    WHERE id = p_order_id RETURNING * INTO v_order;
  ELSE
    RAISE EXCEPTION 'Action "%" is not allowed while order status is "%"', v_decision, v_order.status;
  END IF;
  RETURN v_order;
END;
$function$;

REVOKE ALL ON FUNCTION public.vendor_decide_order(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vendor_decide_order(uuid, text) TO authenticated;

-- Idempotent offline queue: never cast a missing or empty status into the enum.
CREATE OR REPLACE FUNCTION public.vendor_apply_offline_action(
  p_action_id uuid, p_action_type text, p_payload jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth'
AS $function$
DECLARE
  actor uuid := auth.uid();
  existing public.vendor_action_receipts;
  vendor_row public.vendors;
  order_row public.orders;
  item_row public.menu_items;
  output jsonb;
  requested_status text;
  decision text;
  prep_minutes integer;
  stock_value boolean;
BEGIN
  IF actor IS NULL THEN RAISE EXCEPTION 'You must be signed in.'; END IF;
  IF p_action_id IS NULL OR p_action_type NOT IN ('order_status','prep_time','stock_toggle') OR p_payload IS NULL THEN
    RAISE EXCEPTION 'Invalid offline action.';
  END IF;

  SELECT * INTO existing FROM public.vendor_action_receipts
  WHERE user_id = actor AND action_id = p_action_id;
  IF FOUND THEN
    IF existing.action_type <> p_action_type OR existing.payload <> p_payload THEN
      RAISE EXCEPTION 'This action ID was already used for a different action.';
    END IF;
    RETURN COALESCE(existing.result, jsonb_build_object('duplicate', true));
  END IF;

  SELECT * INTO vendor_row FROM public.vendors WHERE owner_id = actor LIMIT 1;
  IF vendor_row.id IS NULL THEN RAISE EXCEPTION 'Vendor profile not found.'; END IF;

  IF p_action_type = 'order_status' THEN
    requested_status := nullif(lower(btrim(coalesce(p_payload->>'status', ''))), '');
    IF requested_status IS NULL THEN
      RAISE EXCEPTION 'Order status is missing. Choose Accept, Reject, or Mark ready again.';
    END IF;
    decision := CASE
      WHEN requested_status IN ('vendor_accepted','accepted','preparing') THEN 'accept'
      WHEN requested_status = 'cancelled' THEN 'reject'
      WHEN requested_status IN ('ready_for_pickup','ready_for_rider','ready') THEN 'ready'
      ELSE NULL
    END;
    IF decision IS NULL THEN RAISE EXCEPTION 'Unsupported vendor order status: %', requested_status; END IF;
    order_row := public.vendor_decide_order((p_payload->>'order_id')::uuid, decision);
    output := to_jsonb(order_row);
  ELSIF p_action_type = 'prep_time' THEN
    prep_minutes := (p_payload->>'minutes')::integer;
    IF prep_minutes IS NULL OR prep_minutes < 5 OR prep_minutes > 120 THEN
      RAISE EXCEPTION 'Preparation time must be between 5 and 120 minutes.';
    END IF;
    UPDATE public.orders SET est_prep_mins = prep_minutes, updated_at = now()
    WHERE id = (p_payload->>'order_id')::uuid AND vendor_id = vendor_row.id
      AND status IN ('new','preparing')
    RETURNING * INTO order_row;
    IF order_row.id IS NULL THEN RAISE EXCEPTION 'Order is no longer available for this action.'; END IF;
    output := to_jsonb(order_row);
  ELSE
    stock_value := (p_payload->>'in_stock')::boolean;
    IF stock_value IS NULL THEN RAISE EXCEPTION 'Stock value is missing.'; END IF;
    UPDATE public.menu_items SET in_stock = stock_value, stock_pause_until = NULL
    WHERE id = (p_payload->>'item_id')::uuid AND vendor_id = vendor_row.id
    RETURNING * INTO item_row;
    IF item_row.id IS NULL THEN RAISE EXCEPTION 'Menu item not found.'; END IF;
    output := to_jsonb(item_row);
  END IF;

  INSERT INTO public.vendor_action_receipts(user_id, action_id, action_type, payload, result)
  VALUES(actor, p_action_id, p_action_type, p_payload, output);
  RETURN output;
END;
$function$;

REVOKE ALL ON FUNCTION public.vendor_apply_offline_action(uuid, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vendor_apply_offline_action(uuid, text, jsonb) TO authenticated;
