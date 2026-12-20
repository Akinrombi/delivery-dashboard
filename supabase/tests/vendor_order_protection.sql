BEGIN;

DO $test$
BEGIN
  IF has_table_privilege('anon','public.orders','INSERT')
     OR has_table_privilege('authenticated','public.orders','INSERT') THEN
    RAISE EXCEPTION 'Client roles must not insert orders directly.';
  END IF;
  IF has_table_privilege('anon','public.orders','DELETE')
     OR has_table_privilege('authenticated','public.orders','DELETE') THEN
    RAISE EXCEPTION 'Client roles must not delete orders.';
  END IF;
  IF has_table_privilege('anon','public.orders','TRUNCATE')
     OR has_table_privilege('authenticated','public.orders','TRUNCATE') THEN
    RAISE EXCEPTION 'Client roles must not truncate orders.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='public' AND tablename='orders'
      AND policyname IN ('Vendors insert own orders','Vendors delete new or cancelled orders')
  ) THEN
    RAISE EXCEPTION 'Unsafe vendor order insert/delete policies remain.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid='public.is_admin()'::regprocedure AND proconfig @> ARRAY['search_path=""'])
     OR NOT EXISTS (SELECT 1 FROM pg_proc WHERE oid='public.quickeats_is_admin()'::regprocedure AND proconfig @> ARRAY['search_path=""']) THEN
    RAISE EXCEPTION 'Admin policy helpers must use an empty search path.';
  END IF;
END;
$test$;

ROLLBACK;
