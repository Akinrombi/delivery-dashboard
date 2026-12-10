-- Fix enum/text coercion in the referral trigger.
-- order_status_enum cannot be coalesced with an empty text literal.
CREATE OR REPLACE FUNCTION public.award_customer_referral_on_first_delivery()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_use public.customer_referral_uses%rowtype;
  v_referrer uuid;
  v_referral_tx text;
BEGIN
  IF new.status::text = 'delivered'
     AND old.status::text IS DISTINCT FROM 'delivered' THEN
    SELECT u.* INTO v_use
    FROM public.customer_referral_uses u
    WHERE u.referred_customer_id = new.customer_id
      AND u.reward_status = 'pending'
    LIMIT 1;

    IF FOUND THEN
      SELECT r.referrer_id INTO v_referrer
      FROM public.customer_referrals r
      WHERE r.referral_code = v_use.referral_code;

      IF v_referrer IS NOT NULL THEN
        v_referral_tx := 'referral:' || v_use.id::text;
        INSERT INTO public.customer_wallets(user_id, balance)
        VALUES(v_referrer, 0)
        ON CONFLICT(user_id) DO NOTHING;

        IF NOT EXISTS (
          SELECT 1 FROM public.customer_wallet_transactions
          WHERE reference = v_referral_tx
        ) THEN
          UPDATE public.customer_wallets
          SET balance = balance + 500, updated_at = now()
          WHERE user_id = v_referrer;

          INSERT INTO public.customer_wallet_transactions(
            user_id, transaction_type, amount, description, reference
          ) VALUES (
            v_referrer, 'credit', 500, 'Referral reward', v_referral_tx
          );
        END IF;

        UPDATE public.customer_referral_uses
        SET reward_status = 'paid', rewarded_at = now()
        WHERE id = v_use.id;
      END IF;
    END IF;
  END IF;
  RETURN new;
END;
$function$;
