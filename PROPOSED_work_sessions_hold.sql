-- ============================================================================
-- PROPOSED — Work clock stops while a task is ON HOLD
-- (APPLIED 2026-12-03 as migration work_sessions_hold_stops_clock — do not re-run)
-- ============================================================================
-- Why: Montage admins/managers can now HOLD a task (so the employee works on
-- another one) and RESUME it later. Today the work round keeps running while
-- the task is on_hold, so hold time is counted as work time.
--
-- Changes (task_work_sessions, already live):
--   1. end_reason may also be 'on_hold'.
--   2. tg_task_work_sessions: moving a task to on_hold CLOSES the running round
--      (end_reason 'on_hold', ended_by = who held it). Resuming (on_hold →
--      in_progress) already opens a NEW round with the existing logic, so each
--      stretch of real work is its own round in the task's history.
-- Everything else in the trigger is unchanged.
-- Rollback: re-run the function body from PROPOSED_task_work_sessions.sql and
--   ALTER the CHECK back to ('submitted','completed') after clearing on_hold rows.
-- ============================================================================

BEGIN;

ALTER TABLE public.task_work_sessions
  DROP CONSTRAINT IF EXISTS task_work_sessions_end_reason_check;
ALTER TABLE public.task_work_sessions
  ADD CONSTRAINT task_work_sessions_end_reason_check
  CHECK (end_reason IN ('submitted', 'completed', 'on_hold'));

CREATE OR REPLACE FUNCTION public.tg_task_work_sessions()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_old    text := CASE WHEN TG_OP = 'UPDATE' THEN OLD.status::text END;
  v_new    text := NEW.status::text;
  v_actor  uuid := auth.uid();
  v_open   public.task_work_sessions%ROWTYPE;
  v_last   public.task_work_sessions%ROWTYPE;
  v_round  integer;
BEGIN
  IF v_old IS NOT DISTINCT FROM v_new THEN
    RETURN NEW;
  END IF;

  SELECT * INTO v_open FROM public.task_work_sessions
   WHERE task_id = NEW.id AND ended_at IS NULL
   ORDER BY round DESC LIMIT 1;

  IF v_new = 'in_progress' THEN
    IF v_open.id IS NOT NULL THEN
      RETURN NEW;                                   -- already running
    END IF;
    SELECT * INTO v_last FROM public.task_work_sessions
     WHERE task_id = NEW.id ORDER BY round DESC LIMIT 1;
    IF v_old = 'employee_done' AND v_last.id IS NOT NULL
       AND v_last.end_reason = 'submitted' THEN
      -- Withdrawn from review before anyone reviewed it → same round continues.
      UPDATE public.task_work_sessions
         SET ended_at = NULL, ended_by = NULL, end_reason = NULL
       WHERE id = v_last.id;
    ELSE
      -- Start work, start again after changes, or RESUME after a hold.
      v_round := COALESCE(v_last.round, 0) + 1;
      INSERT INTO public.task_work_sessions (task_id, round, started_at, started_by)
      VALUES (NEW.id, v_round, now(), v_actor);
    END IF;

  ELSIF v_new = 'on_hold' THEN
    -- Held: stop the clock. Resume opens a new round.
    IF v_open.id IS NOT NULL THEN
      UPDATE public.task_work_sessions
         SET ended_at = now(), ended_by = v_actor, end_reason = 'on_hold'
       WHERE id = v_open.id;
    END IF;

  ELSIF v_new = 'employee_done' THEN
    IF v_open.id IS NOT NULL THEN
      UPDATE public.task_work_sessions
         SET ended_at = now(), ended_by = v_actor, end_reason = 'submitted'
       WHERE id = v_open.id;
    ELSE
      -- Submitted without pressing Start work → zero-length round.
      SELECT COALESCE(max(round), 0) + 1 INTO v_round
        FROM public.task_work_sessions WHERE task_id = NEW.id;
      INSERT INTO public.task_work_sessions
        (task_id, round, started_at, started_by, ended_at, ended_by, end_reason)
      VALUES (NEW.id, v_round, now(), v_actor, now(), v_actor, 'submitted');
    END IF;

  ELSIF v_new IN ('completed', 'client_approved') AND v_open.id IS NOT NULL THEN
    UPDATE public.task_work_sessions
       SET ended_at = now(), ended_by = v_actor, end_reason = 'completed'
     WHERE id = v_open.id;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.tg_task_work_sessions() FROM PUBLIC, anon, authenticated;

COMMIT;
