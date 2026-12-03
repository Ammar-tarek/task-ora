-- ROLLBACK for PROPOSED_user_push_tokens.sql
-- (Redeploy the previous send-fcm-notification first, or it will find no table.)
BEGIN;
DROP FUNCTION IF EXISTS public.register_push_token(text, text);
DROP FUNCTION IF EXISTS public.unregister_push_token(text);
DROP TABLE IF EXISTS public.user_push_tokens;
COMMIT;
