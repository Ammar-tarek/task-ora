-- ============================================================================
-- FIX — "New user pending / needs a team" fired even when a team was assigned.
-- ============================================================================
-- Creating a user runs: auth.users INSERT → on_auth_user_created →
-- handle_new_user() makes the profile with NO team → notify_profile_team's INSERT
-- branch (role=employee AND team_id IS NULL) notifies admins "needs a team" →
-- only THEN does admin-user-ops set the team. So the pending alert fired for a
-- user who was being added straight into a team (e.g. Marketing).
--
-- Fix: handle_new_user now reads team_id (and role) from the signup metadata, so
-- an admin/manager-created employee is born in their team → no "needs a team".
-- A real self-signup passes no team_id → team stays NULL → the pending alert
-- still fires correctly. Pair with the admin-user-ops change that now sends
-- role + team_id in user_metadata (redeploy that function too).
--
-- Apply in the Supabase SQL editor. Idempotent / safe to re-run.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  INSERT INTO public.profiles (id, full_name, role, team_id)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data->>'full_name', 'New User'),
    COALESCE(
      (NEW.raw_user_meta_data->>'role')::public.user_role,
      'employee'
    ),
    -- NULL when no team was supplied (a genuine self-signup) → the
    -- "needs a team" alert still fires for those, as intended.
    NULLIF(NEW.raw_user_meta_data->>'team_id', '')::uuid
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$function$;
