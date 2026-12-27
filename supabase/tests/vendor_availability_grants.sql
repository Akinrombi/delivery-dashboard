BEGIN;

DO $test$
BEGIN
  IF NOT has_column_privilege('authenticated', 'public.vendors', 'is_open', 'UPDATE') THEN
    RAISE EXCEPTION 'Authenticated vendors must be able to update vendors.is_open';
  END IF;

  IF NOT has_column_privilege('authenticated', 'public.vendors', 'accepting_orders', 'UPDATE') THEN
    RAISE EXCEPTION 'Authenticated vendors must be able to update vendors.accepting_orders';
  END IF;

  IF has_column_privilege('authenticated', 'public.vendors', 'commission_rate', 'UPDATE') THEN
    RAISE EXCEPTION 'Availability grant must not expose commission_rate updates';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'vendors'
      AND cmd = 'UPDATE'
      AND roles @> ARRAY['authenticated']::name[]
      AND qual ILIKE '%owner_id%'
  ) THEN
    RAISE EXCEPTION 'Expected owner-scoped authenticated vendor UPDATE policy';
  END IF;
END;
$test$;

ROLLBACK;
