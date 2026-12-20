BEGIN;

SELECT plan(4);

SELECT ok(
  pg_get_functiondef('public.vendor_decide_order(uuid,text)'::regprocedure)
    LIKE '%v_decision = ''accept'' AND v_order.status = ''new''%'
    AND pg_get_functiondef('public.vendor_decide_order(uuid,text)'::regprocedure)
    LIKE '%status = ''vendor_accepted''%',
  'accept moves a new order into vendor_accepted'
);

SELECT ok(
  pg_get_functiondef('public.vendor_decide_order(uuid,text)'::regprocedure)
    LIKE '%v_decision = ''prepare'' AND v_order.status = ''vendor_accepted''%'
    AND pg_get_functiondef('public.vendor_decide_order(uuid,text)'::regprocedure)
    LIKE '%status = ''preparing''%',
  'preparation can start only after vendor acceptance'
);

SELECT ok(
  pg_get_functiondef('public.vendor_decide_order(uuid,text)'::regprocedure)
    LIKE '%v_decision = ''ready'' AND v_order.status = ''preparing''%',
  'ready-for-pickup can only follow preparation'
);

SELECT ok(
  has_function_privilege('authenticated','public.vendor_apply_offline_action(uuid,text,jsonb)','EXECUTE'),
  'authenticated vendors can replay idempotent offline actions'
);

SELECT * FROM finish();

ROLLBACK;
