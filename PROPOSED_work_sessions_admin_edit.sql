-- ============================================================================
-- PROPOSED — Admins can correct a work round's start / end time
-- (APPLIED 2026-12-03 as migration work_sessions_admin_edit — do not re-run)
-- ============================================================================
-- Why: the work clock is recorded automatically (Start work / Submit / Hold),
-- but admins need to fix mistakes (forgot to press Start, pressed it late…).
-- Only ADMINS (global admin / super admin) may change a round's times —
-- managers and employees cannot.
--
-- Adds (additive):
--   1. task_work_sessions.edited_by / edited_at — who corrected it and when
--      (plain uuid, NO foreign key: a second FK to profiles would make
--      PostgREST embeds ambiguous — see the 2026-12-02 incident).
--   2. edit_work_session(p_id, p_started_at, p_ended_at) — SECURITY DEFINER,
--      admin-only, validated:
--        • start not in the future; end ≥ start and not in the future;
--        • a round that is still running keeps running (end must stay empty);
--          a finished round must keep an end;
--        • no overlap with the previous / next round of the same task.
--   No UPDATE policy is added: the RPC is the only way to change times, so the
--   automatic clock trigger keeps working exactly as before.
-- Rollback:
--   DROP FUNCTION public.edit_work_session(uuid, timestamptz, timestamptz);
--   ALTER TABLE public.task_work_sessions DROP COLUMN edited_by, DROP COLUMN edited_at;
-- ============================================================================

BEGIN;

ALTER TABLE public.task_work_sessions
  ADD COLUMN IF NOT EXISTS edited_by uuid,
  ADD COLUMN IF NOT EXISTS edited_at timestamptz;

CREATE OR REPLACE FUNCTION public.edit_work_session(
  p_id uuid,
  p_started_at timestamptz,
  p_ended_at timestamptz
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_row  public.task_work_sessions%ROWTYPE;
  v_prev timestamptz;
  v_next timestamptz;
BEGIN
  IF NOT public.is_global_admin() THEN
    RAISE EXCEPTION 'Only admins can edit work times.'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT * INTO v_row FROM public.task_work_sessions WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Work round not found.' USING ERRCODE = 'no_data_found';
  END IF;

  IF p_started_at IS NULL OR p_started_at > now() THEN
    RAISE EXCEPTION 'Start time cannot be empty or in the future.'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_row.ended_at IS NULL AND p_ended_at IS NOT NULL THEN
    RAISE EXCEPTION 'This round is still running — it ends when the task is submitted or held.'
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_row.ended_at IS NOT NULL THEN
    IF p_ended_at IS NULL THEN
      RAISE EXCEPTION 'A finished round needs an end time.'
        USING ERRCODE = 'check_violation';
    END IF;
    IF p_ended_at < p_started_at OR p_ended_at > now() THEN
      RAISE EXCEPTION 'End time must be after the start and not in the future.'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- No overlap with the neighbouring rounds of the same task.
  SELECT ended_at INTO v_prev FROM public.task_work_sessions
   WHERE task_id = v_row.task_id AND round < v_row.round
   ORDER BY round DESC LIMIT 1;
  IF v_prev IS NOT NULL AND p_started_at < v_prev THEN
    RAISE EXCEPTION 'Start overlaps the previous round (it ended %).', v_prev
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT started_at INTO v_next FROM public.task_work_sessions
   WHERE task_id = v_row.task_id AND round > v_row.round
   ORDER BY round ASC LIMIT 1;
  IF v_next IS NOT NULL AND COALESCE(p_ended_at, p_started_at) > v_next THEN
    RAISE EXCEPTION 'End overlaps the next round (it started %).', v_next
      USING ERRCODE = 'check_violation';
  END IF;

  UPDATE public.task_work_sessions
     SET started_at = p_started_at,
         ended_at = p_ended_at,
         start_is_estimated = false,
         edited_by = auth.uid(),
         edited_at = now()
   WHERE id = p_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.edit_work_session(uuid, timestamptz, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.edit_work_session(uuid, timestamptz, timestamptz) TO authenticated;

COMMIT;
