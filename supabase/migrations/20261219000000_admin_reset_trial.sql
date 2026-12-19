-- ============================================================
-- ZCARE — ADMIN: Grant or reset 24-hour free trial for a user
-- ============================================================
-- Additive and safe to re-run.
-- Only verified administrators (zc_require_admin) can execute this.
-- Every execution is recorded in public.admin_audit_log.
-- ============================================================

CREATE OR REPLACE FUNCTION public.admin_reset_free_trial(
  p_user_id UUID,
  p_reason TEXT DEFAULT NULL
)
RETURNS public.subscriptions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_sub public.subscriptions;
  v_now TIMESTAMPTZ := pg_catalog.now();
  v_reason TEXT := pg_catalog.left(
    COALESCE(NULLIF(pg_catalog.btrim(p_reason), ''), 'Admin granted free access'),
    500
  );
BEGIN
  PERFORM public.zc_require_admin(false);

  IF p_user_id IS NULL OR NOT EXISTS (SELECT 1 FROM auth.users u WHERE u.id = p_user_id) THEN
    RAISE EXCEPTION 'user_not_found' USING ERRCODE = 'P0002';
  END IF;

  PERFORM public.zc_lock_user_subscriptions(p_user_id);

  -- Expire any currently active/trial rows for this user.
  UPDATE public.subscriptions s
  SET status = 'expired'
  WHERE s.user_id = p_user_id
    AND s.status IN ('active', 'trial')
    AND s.plan <> 'trial';

  -- Reuse the existing trial row if one exists (uq_subscriptions_one_trial_per_user).
  UPDATE public.subscriptions s
  SET status = 'trial',
      amount = 0,
      currency = 'INR',
      provider_reference = NULL,
      period_start = v_now,
      period_end = v_now + INTERVAL '100 years'
  WHERE s.user_id = p_user_id
    AND s.plan = 'trial'
  RETURNING * INTO v_sub;

  IF NOT FOUND THEN
    INSERT INTO public.subscriptions (
      user_id, plan, status, amount, currency, period_start, period_end
    )
    VALUES (
      p_user_id, 'trial', 'trial', 0, 'INR', v_now, v_now + INTERVAL '100 years'
    )
    RETURNING * INTO v_sub;
  END IF;

  INSERT INTO public.admin_audit_log (actor_id, action, target_type, target_id, metadata)
  VALUES (
    v_actor,
    'subscription.free_access_granted',
    'user',
    p_user_id::text,
    pg_catalog.jsonb_build_object('reason', v_reason)
  );

  RETURN v_sub;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_reset_free_trial(UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_reset_free_trial(UUID, TEXT) TO authenticated;
