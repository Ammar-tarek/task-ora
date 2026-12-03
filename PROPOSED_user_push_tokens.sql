-- ============================================================================
-- PROPOSED — Push notifications to EVERY device of a user
-- (NOT YET APPLIED — apply only after explicit approval)
-- ============================================================================
-- Why: profiles.fcm_token holds ONE token per user. A user on phone + PC
-- browser only gets pushes on whichever device registered last, and logging
-- out on one device (sets fcm_token = NULL) silences the other.
--
-- Adds (additive — profiles.fcm_token is kept for older app versions):
--   1. public.user_push_tokens — one row per device token.
--   2. register_push_token(token, platform)  — this device now belongs to the
--      caller (moves the token if another account used this device before).
--   3. unregister_push_token(token)          — remove only the caller's row.
--   Both SECURITY DEFINER, callable by signed-in users only (not anon).
--   4. Backfill from profiles.fcm_token.
-- The send-fcm-notification Edge Function then sends to all rows of the
-- recipient (plus the legacy profiles.fcm_token), and deletes dead tokens.
--
-- PostgREST note: the FK user_id → profiles(id) is the ONLY relationship
-- between these two tables, so no embed becomes ambiguous (cf. the
-- task_assignees inherited_from_task_id incident).
-- Rollback = PROPOSED_user_push_tokens_ROLLBACK.sql
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS public.user_push_tokens (
  token      text PRIMARY KEY,
  user_id    uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  platform   text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS user_push_tokens_user_idx
  ON public.user_push_tokens (user_id);

COMMENT ON TABLE public.user_push_tokens IS
  'FCM token per device (phone, browser). Written via register_push_token / unregister_push_token; read by the send-fcm-notification Edge Function (service role).';

ALTER TABLE public.user_push_tokens ENABLE ROW LEVEL SECURITY;

-- Users may see their own devices; all writes go through the RPCs below.
DROP POLICY IF EXISTS user_push_tokens_read_own ON public.user_push_tokens;
CREATE POLICY user_push_tokens_read_own ON public.user_push_tokens
  FOR SELECT TO authenticated
  USING (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.register_push_token(p_token text, p_platform text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated.' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_token IS NULL OR length(btrim(p_token)) < 20 OR length(p_token) > 4096 THEN
    RAISE EXCEPTION 'Invalid push token.' USING ERRCODE = 'check_violation';
  END IF;
  -- The token identifies a device; whoever registers it last owns it.
  INSERT INTO public.user_push_tokens (token, user_id, platform)
  VALUES (p_token, v_uid, left(p_platform, 20))
  ON CONFLICT (token) DO UPDATE
    SET user_id = EXCLUDED.user_id,
        platform = COALESCE(EXCLUDED.platform, public.user_push_tokens.platform),
        updated_at = now();
END;
$$;

CREATE OR REPLACE FUNCTION public.unregister_push_token(p_token text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN;
  END IF;
  DELETE FROM public.user_push_tokens
   WHERE token = p_token AND user_id = auth.uid();
END;
$$;

REVOKE EXECUTE ON FUNCTION public.register_push_token(text, text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.unregister_push_token(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_push_token(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.unregister_push_token(text) TO authenticated;

-- Backfill: every token currently stored on a profile becomes a device row.
INSERT INTO public.user_push_tokens (token, user_id, platform)
SELECT p.fcm_token, p.id, NULL
  FROM public.profiles p
 WHERE p.fcm_token IS NOT NULL AND length(p.fcm_token) >= 20
ON CONFLICT (token) DO NOTHING;

COMMIT;

-- Verify:
-- SELECT user_id, platform, left(token, 12), updated_at FROM public.user_push_tokens;
