BEGIN;

-- Vendor order history is immutable from browser/mobile client roles.
-- Vendors must use the audited cancellation workflow instead of DELETE.
DROP POLICY IF EXISTS "Vendors delete new or cancelled orders" ON public.orders;
DROP POLICY IF EXISTS "Vendors insert own orders" ON public.orders;
-- All legitimate customer and WhatsApp order creation already goes through
-- trusted Edge Functions / service-role RPCs, not direct browser inserts.
REVOKE INSERT, DELETE, TRUNCATE ON TABLE public.orders FROM PUBLIC, anon, authenticated;

-- Admin policy helpers are SECURITY DEFINER and must not inherit a mutable search path.
ALTER FUNCTION public.is_admin() SET search_path = '';
ALTER FUNCTION public.quickeats_is_admin() SET search_path = '';

-- Match the main vendor order-list filter and sort.
CREATE INDEX IF NOT EXISTS orders_vendor_created_at_idx
  ON public.orders (vendor_id, created_at DESC);

-- Reject NULL/non-array option payloads before touching existing options.
-- Also pin the SECURITY DEFINER search_path and qualify all objects.
CREATE OR REPLACE FUNCTION public.vendor_replace_menu_item_options(
  p_menu_item_id uuid,
  p_options jsonb
)
RETURNS SETOF public.menu_item_options
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  actor uuid := auth.uid();
  option_row jsonb;
BEGIN
  IF actor IS NULL THEN
    RAISE EXCEPTION 'You must be signed in.';
  END IF;

  IF p_options IS NULL
     OR jsonb_typeof(p_options) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Menu options must be provided as a JSON array.';
  END IF;

  IF jsonb_array_length(p_options) > 30 THEN
    RAISE EXCEPTION 'Add no more than 30 menu options.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.menu_items mi
    JOIN public.vendors v ON v.id = mi.vendor_id
    WHERE mi.id = p_menu_item_id
      AND v.owner_id = actor
  ) THEN
    RAISE EXCEPTION 'Menu item not found or not owned by you.';
  END IF;

  FOR option_row IN
    SELECT value FROM jsonb_array_elements(p_options)
  LOOP
    IF length(trim(coalesce(option_row->>'option_group',''))) = 0
       OR length(trim(coalesce(option_row->>'option_name',''))) = 0
       OR length(option_row->>'option_group') > 60
       OR length(option_row->>'option_name') > 100
       OR coalesce((option_row->>'price_delta')::numeric, -1) < 0 THEN
      RAISE EXCEPTION 'Each option needs a group, name and non-negative price.';
    END IF;
  END LOOP;

  DELETE FROM public.menu_item_options
  WHERE menu_item_id = p_menu_item_id;

  RETURN QUERY
  INSERT INTO public.menu_item_options (
    menu_item_id, option_group, option_name, price_delta, is_required, sort_order
  )
  SELECT
    p_menu_item_id,
    trim(item->>'option_group'),
    trim(item->>'option_name'),
    coalesce((item->>'price_delta')::numeric, 0),
    coalesce((item->>'is_required')::boolean, false),
    ordinality::integer
  FROM jsonb_array_elements(p_options)
    WITH ORDINALITY AS rows(item, ordinality)
  RETURNING *;
END;
$function$;

REVOKE ALL ON FUNCTION public.vendor_replace_menu_item_options(uuid, jsonb)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vendor_replace_menu_item_options(uuid, jsonb)
  TO authenticated;

-- Pin SECURITY DEFINER vendor RPCs to an empty search_path. Their table and
-- auth references are schema-qualified in their existing definitions.
ALTER FUNCTION public.vendor_accept_order(uuid) SET search_path = '';
ALTER FUNCTION public.vendor_analytics_summary(text) SET search_path = '';
ALTER FUNCTION public.vendor_apply_offline_action(uuid, text, jsonb) SET search_path = '';
ALTER FUNCTION public.vendor_decide_order(uuid, text) SET search_path = '';
ALTER FUNCTION public.vendor_get_bank_details() SET search_path = '';
ALTER FUNCTION public.vendor_request_withdrawal(numeric, text, text, text) SET search_path = '';
ALTER FUNCTION public.vendor_save_bank_details(text, text) SET search_path = '';
ALTER FUNCTION public.vendor_set_accepting_orders(boolean) SET search_path = '';
ALTER FUNCTION public.vendor_set_order_prep_time(uuid, integer) SET search_path = '';
ALTER FUNCTION public.vendor_update_order_status(uuid, text) SET search_path = '';
ALTER FUNCTION public.vendor_update_order_status(uuid, text, text) SET search_path = '';
ALTER FUNCTION public.vendor_verify_rider_pickup_code(uuid, text) SET search_path = '';

COMMIT;
