BEGIN;

-- Track webhook processing state so a failed handler can be retried safely.
-- Existing rows are treated as already processed for backward compatibility.
ALTER TABLE public.whatsapp_processed_messages
  ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'processed',
  ADD COLUMN IF NOT EXISTS attempts integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now(),
  ADD COLUMN IF NOT EXISTS last_error text;

ALTER TABLE public.whatsapp_processed_messages
  ALTER COLUMN processed_at DROP NOT NULL,
  ALTER COLUMN processed_at DROP DEFAULT;

CREATE OR REPLACE FUNCTION public.claim_whatsapp_message(p_message_id text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  claimed_id text;
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    RAISE EXCEPTION 'Service role required.';
  END IF;

  IF nullif(btrim(p_message_id), '') IS NULL OR length(p_message_id) > 512 THEN
    RAISE EXCEPTION 'Invalid WhatsApp message ID.';
  END IF;

  INSERT INTO public.whatsapp_processed_messages (
    message_id, status, attempts, updated_at, processed_at, last_error
  )
  VALUES (p_message_id, 'processing', 1, now(), NULL, NULL)
  ON CONFLICT (message_id) DO NOTHING;

  IF FOUND THEN
    RETURN true;
  END IF;

  UPDATE public.whatsapp_processed_messages
  SET status = 'processing',
      attempts = attempts + 1,
      updated_at = now(),
      processed_at = NULL,
      last_error = NULL
  WHERE message_id = p_message_id
    AND status <> 'processed'
    AND (
      status = 'failed'
      OR updated_at < now() - interval '2 minutes'
    )
  RETURNING message_id INTO claimed_id;

  RETURN claimed_id IS NOT NULL;
END;
$function$;

REVOKE ALL ON FUNCTION public.claim_whatsapp_message(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_whatsapp_message(text) TO service_role;

COMMIT;
