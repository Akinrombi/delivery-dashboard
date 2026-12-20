BEGIN;

DO $test$
DECLARE
  v_definition text := pg_get_functiondef('public.vendor_decide_order(uuid,text)'::regprocedure);
BEGIN
  IF v_definition NOT LIKE '%v_decision = ''accept'' AND v_order.status = ''new''%'
     OR v_definition NOT LIKE '%status = ''vendor_accepted''%' THEN
    RAISE EXCEPTION 'Accept must move new orders to vendor_accepted.';
  END IF;
  IF v_definition NOT LIKE '%v_decision = ''prepare'' AND v_order.status = ''vendor_accepted''%'
     OR v_definition NOT LIKE '%status = ''preparing''%' THEN
    RAISE EXCEPTION 'Preparation must follow vendor acceptance.';
  END IF;
  IF v_definition NOT LIKE '%v_decision = ''ready'' AND v_order.status = ''preparing''%' THEN
    RAISE EXCEPTION 'Ready-for-pickup must follow preparation.';
  END IF;
  IF NOT has_function_privilege('authenticated','public.vendor_apply_offline_action(uuid,text,jsonb)','EXECUTE') THEN
    RAISE EXCEPTION 'Authenticated vendors cannot execute offline action RPC.';
  END IF;
END;
$test$;

ROLLBACK;
