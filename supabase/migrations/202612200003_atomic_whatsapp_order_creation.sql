BEGIN;

-- Create WhatsApp orders from the current saved menu in one database transaction.
-- This closes the race between the bot's menu refresh and the final order insert.
CREATE OR REPLACE FUNCTION public.create_whatsapp_order(
  p_vendor_id uuid,
  p_items jsonb,
  p_delivery_address text,
  p_customer_name text,
  p_customer_phone text,
  p_notes text,
  p_delivery_distance_km numeric,
  p_payment_method text,
  p_order_number text,
  p_payment_reference text,
  p_delivery_code text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_vendor_open boolean;
  v_vendor_accepting boolean;
  v_items jsonb;
  v_subtotal numeric(12,2);
  v_count integer;
  v_delivery_fee numeric(12,2);
  v_order_id uuid;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Service role required.';
  END IF;

  IF p_vendor_id IS NULL
     OR p_items IS NULL
     OR jsonb_typeof(p_items) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Invalid vendor or order items.';
  END IF;

  IF jsonb_array_length(p_items) < 1 OR jsonb_array_length(p_items) > 50 THEN
    RAISE EXCEPTION 'An order must contain between 1 and 50 item lines.';
  END IF;

  IF length(trim(coalesce(p_delivery_address,''))) < 5
     OR length(trim(coalesce(p_customer_name,''))) < 2
     OR length(trim(coalesce(p_customer_phone,''))) < 7 THEN
    RAISE EXCEPTION 'Complete the customer delivery details.';
  END IF;

  IF p_payment_method IS NULL OR p_payment_method NOT IN ('bank_transfer','card') THEN
    RAISE EXCEPTION 'Unsupported WhatsApp payment method.';
  END IF;

  IF p_delivery_distance_km IS NULL
     OR p_delivery_distance_km < 0
     OR p_delivery_distance_km > 250 THEN
    RAISE EXCEPTION 'Invalid delivery distance.';
  END IF;

  IF p_order_number IS NULL OR length(trim(p_order_number)) < 5 OR length(p_order_number) > 40
     OR p_payment_reference IS NULL OR length(p_payment_reference) < 12 OR length(p_payment_reference) > 100
     OR p_delivery_code IS NULL OR p_delivery_code !~ '^[0-9]{4}
    RAISE EXCEPTION 'Invalid order or payment reference.';
  END IF;

  -- Prevent a concurrent store pause/close from slipping between validation and insert.
  SELECT v.is_open, v.accepting_orders
    INTO v_vendor_open, v_vendor_accepting
  FROM public.vendors v
  WHERE v.id = p_vendor_id
  FOR SHARE;

  IF NOT FOUND OR v_vendor_open IS DISTINCT FROM true OR v_vendor_accepting IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'This restaurant is closed or has paused new orders.';
  END IF;

  -- Lock every matching menu row while validating stock and price.
  PERFORM mi.id
  FROM public.menu_items mi
  JOIN jsonb_array_elements(p_items) WITH ORDINALITY AS e(value, ordinality)
    ON mi.id = (e.value->>'id')::uuid
  WHERE mi.vendor_id = p_vendor_id
    AND mi.in_stock IS TRUE
    AND (mi.stock_pause_until IS NULL OR mi.stock_pause_until <= now())
    AND (e.value->>'qty')::integer BETWEEN 1 AND 50
    AND (e.value->>'price')::numeric = mi.price
  FOR SHARE OF mi;

  SELECT
    jsonb_agg(
      jsonb_build_object(
        'id', mi.id,
        'menu_item_id', mi.id,
        'name', mi.name,
        'qty', x.qty,
        'quantity', x.qty,
        'price', mi.price,
        'unit_price', mi.price,
        'line_total', round(mi.price * x.qty, 2),
        'custom', false,
        'unit', NULL
      ) ORDER BY e.ordinality
    ),
    sum(mi.price * x.qty),
    count(*)
  INTO v_items, v_subtotal, v_count
  FROM jsonb_array_elements(p_items) WITH ORDINALITY AS e(value, ordinality)
  CROSS JOIN LATERAL (
    SELECT
      (e.value->>'id')::uuid AS item_id,
      (e.value->>'qty')::integer AS qty,
      (e.value->>'price')::numeric AS expected_price
  ) x
  JOIN public.menu_items mi
    ON mi.id = x.item_id
   AND mi.vendor_id = p_vendor_id
   AND mi.in_stock IS TRUE
   AND (mi.stock_pause_until IS NULL OR mi.stock_pause_until <= now())
   AND mi.price = x.expected_price
  WHERE x.qty BETWEEN 1 AND 50;

  IF v_count IS NULL OR v_count <> jsonb_array_length(p_items) OR v_subtotal IS NULL OR v_subtotal <= 0 THEN
    RAISE EXCEPTION 'A menu item is unavailable or its price changed. Please review the cart.';
  END IF;

  v_delivery_fee := public.calculate_zenzora_delivery_fee(p_delivery_distance_km);
  IF v_delivery_fee IS NULL THEN
    RAISE EXCEPTION 'Could not calculate a valid delivery fee.';
  END IF;

  INSERT INTO public.orders (
    order_number, vendor_id, customer_name, customer_phone, delivery_address,
    notes, items, total, delivery_fee, status, delivery_code, source,
    payment_status, payment_reference, customer_payment_method,
    delivery_distance_km, wa_pending
  )
  VALUES (
    trim(p_order_number), p_vendor_id, trim(p_customer_name), trim(p_customer_phone),
    trim(p_delivery_address), nullif(trim(coalesce(p_notes,'')), ''),
    v_items, v_subtotal, v_delivery_fee, 'awaiting_payment'::public.order_status_enum,
    p_delivery_code, 'whatsapp', 'unpaid', trim(p_payment_reference),
    p_payment_method, p_delivery_distance_km, false
  )
  RETURNING id INTO v_order_id;

  RETURN jsonb_build_object(
    'id', v_order_id,
    'order_number', trim(p_order_number),
    'total', v_subtotal,
    'delivery_fee', v_delivery_fee,
    'payment_reference', trim(p_payment_reference)
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.create_whatsapp_order(
  uuid, jsonb, text, text, text, text, numeric, text, text, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_whatsapp_order(
  uuid, jsonb, text, text, text, text, numeric, text, text, text, text
) TO service_role;

COMMIT;
 THEN
    RAISE EXCEPTION 'Invalid order or payment reference.';
  END IF;

  -- Prevent a concurrent store pause/close from slipping between validation and insert.
  SELECT v.is_open, v.accepting_orders
    INTO v_vendor_open, v_vendor_accepting
  FROM public.vendors v
  WHERE v.id = p_vendor_id
  FOR SHARE;

  IF NOT FOUND OR v_vendor_open IS DISTINCT FROM true OR v_vendor_accepting IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'This restaurant is closed or has paused new orders.';
  END IF;

  -- Lock every matching menu row while validating stock and price.
  PERFORM mi.id
  FROM public.menu_items mi
  JOIN jsonb_array_elements(p_items) WITH ORDINALITY AS e(value, ordinality)
    ON mi.id = (e.value->>'id')::uuid
  WHERE mi.vendor_id = p_vendor_id
    AND mi.in_stock IS TRUE
    AND (mi.stock_pause_until IS NULL OR mi.stock_pause_until <= now())
    AND (e.value->>'qty')::integer BETWEEN 1 AND 50
    AND (e.value->>'price')::numeric = mi.price
  FOR SHARE OF mi;

  SELECT
    jsonb_agg(
      jsonb_build_object(
        'id', mi.id,
        'menu_item_id', mi.id,
        'name', mi.name,
        'qty', x.qty,
        'quantity', x.qty,
        'price', mi.price,
        'unit_price', mi.price,
        'line_total', round(mi.price * x.qty, 2),
        'custom', false,
        'unit', NULL
      ) ORDER BY e.ordinality
    ),
    sum(mi.price * x.qty),
    count(*)
  INTO v_items, v_subtotal, v_count
  FROM jsonb_array_elements(p_items) WITH ORDINALITY AS e(value, ordinality)
  CROSS JOIN LATERAL (
    SELECT
      (e.value->>'id')::uuid AS item_id,
      (e.value->>'qty')::integer AS qty,
      (e.value->>'price')::numeric AS expected_price
  ) x
  JOIN public.menu_items mi
    ON mi.id = x.item_id
   AND mi.vendor_id = p_vendor_id
   AND mi.in_stock IS TRUE
   AND (mi.stock_pause_until IS NULL OR mi.stock_pause_until <= now())
   AND mi.price = x.expected_price
  WHERE x.qty BETWEEN 1 AND 50;

  IF v_count IS NULL OR v_count <> jsonb_array_length(p_items) OR v_subtotal IS NULL OR v_subtotal <= 0 THEN
    RAISE EXCEPTION 'A menu item is unavailable or its price changed. Please review the cart.';
  END IF;

  v_delivery_fee := public.calculate_zenzora_delivery_fee(p_delivery_distance_km);
  IF v_delivery_fee IS NULL THEN
    RAISE EXCEPTION 'Could not calculate a valid delivery fee.';
  END IF;

  INSERT INTO public.orders (
    order_number, vendor_id, customer_name, customer_phone, delivery_address,
    notes, items, total, delivery_fee, status, delivery_code, source,
    payment_status, payment_reference, customer_payment_method,
    delivery_distance_km, wa_pending
  )
  VALUES (
    trim(p_order_number), p_vendor_id, trim(p_customer_name), trim(p_customer_phone),
    trim(p_delivery_address), nullif(trim(coalesce(p_notes,'')), ''),
    v_items, v_subtotal, v_delivery_fee, 'awaiting_payment'::public.order_status_enum,
    p_delivery_code, 'whatsapp', 'unpaid', trim(p_payment_reference),
    p_payment_method, p_delivery_distance_km, false
  )
  RETURNING id INTO v_order_id;

  RETURN jsonb_build_object(
    'id', v_order_id,
    'order_number', trim(p_order_number),
    'total', v_subtotal,
    'delivery_fee', v_delivery_fee,
    'payment_reference', trim(p_payment_reference)
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.create_whatsapp_order(
  uuid, jsonb, text, text, text, text, numeric, text, text, text, text
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_whatsapp_order(
  uuid, jsonb, text, text, text, text, numeric, text, text, text, text
) TO service_role;

COMMIT;
