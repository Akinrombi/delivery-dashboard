BEGIN;

SELECT plan(6);

SELECT ok(
  NOT has_table_privilege('anon', 'public.orders', 'DELETE'),
  'anonymous clients cannot delete orders'
);

SELECT ok(
  NOT has_table_privilege('authenticated', 'public.orders', 'DELETE'),
  'authenticated vendors cannot delete orders'
);

SELECT ok(
  NOT has_table_privilege('anon', 'public.orders', 'TRUNCATE'),
  'anonymous clients cannot truncate orders'
);

SELECT ok(
  NOT has_table_privilege('authenticated', 'public.orders', 'TRUNCATE'),
  'authenticated vendors cannot truncate orders'
);

SELECT ok(
  NOT has_table_privilege('anon', 'public.orders', 'INSERT'),
  'anonymous clients cannot forge orders directly'
);

SELECT ok(
  NOT has_table_privilege('authenticated', 'public.orders', 'INSERT'),
  'authenticated vendors cannot forge orders directly'
);

SELECT * FROM finish();

ROLLBACK;
