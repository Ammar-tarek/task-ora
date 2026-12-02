-- ============================================================================
-- PROPOSED — Task work sessions: Start work → Submit for review, per round
-- (NOT YET APPLIED — apply only after explicit approval)
-- ============================================================================
-- Why: Task details should show when work STARTED ("Start work") and ENDED
-- ("Submit for review"), for main tasks and subtasks alike. When a manager
-- requests changes and the employee starts again, the earlier start/end must
-- stay in the task's history. Today "Start work" only flips tasks.status, so
-- the start moment is not stored anywhere.
--
-- Adds (additive — no existing table/policy/function is changed):
--   1. public.task_work_sessions — one row per work round of a task:
--        round, started_at/started_by, ended_at/ended_by, end_reason,
--        start_is_estimated (true only for backfilled rows).
--   2. AFTER INSERT/UPDATE OF status trigger on public.tasks that maintains it
--      no matter which screen/RPC changed the status:
--        • → in_progress            opens a new round (Start work / start again)
--        • employee_done → in_progress (withdraw from review) REOPENS the round
--          that was just submitted instead of starting a new one
--        • → employee_done           closes the open round  ("submitted")
--        • → completed / client_approved without a submit closes it ("completed")
--        • submit straight from not_started → a zero-length round (start = end)
--      Only this trigger writes the table (SECURITY DEFINER); clients can only
--      read, and only sessions of tasks they can already see (tasks RLS).
--   3. One-time backfill for existing tasks from task_audit_log
--      (submit times exact; start times estimated → start_is_estimated = true).
--
-- Rollback = PROPOSED_task_work_sessions_ROLLBACK.sql
-- ============================================================================

BEGIN;

-- ── 1. Table ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.task_work_sessions (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  task_id            uuid NOT NULL REFERENCES public.tasks(id) ON DELETE CASCADE,
  round              integer NOT NULL CHECK (round >= 1),
  started_at         timestamptz NOT NULL,
  started_by         uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  ended_at           timestamptz,
  ended_by           uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  end_reason         text CHECK (end_reason IN ('submitted', 'completed')),
  start_is_estimated boolean NOT NULL DEFAULT false,
  created_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT task_work_sessions_round_uq UNIQUE (task_id, round),
  CONSTRAINT task_work_sessions_end_after_start
    CHECK (ended_at IS NULL OR ended_at >= started_at)
);

COMMENT ON TABLE public.task_work_sessions IS
  'Work rounds per task: Start work → Submit for review. Maintained only by trg_task_work_sessions; read-only for clients (visible when the task is visible).';

CREATE INDEX IF NOT EXISTS task_work_sessions_task_idx
  ON public.task_work_sessions (task_id, round);
CREATE INDEX IF NOT EXISTS task_work_sessions_started_by_idx
  ON public.task_work_sessions (started_by);
CREATE INDEX IF NOT EXISTS task_work_sessions_ended_by_idx
  ON public.task_work_sessions (ended_by);

ALTER TABLE public.task_work_sessions ENABLE ROW LEVEL SECURITY;

-- Read: exactly the people who can see the task (tasks RLS applies inside).
DROP POLICY IF EXISTS task_work_sessions_read ON public.task_work_sessions;
CREATE POLICY task_work_sessions_read ON public.task_work_sessions
  FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.tasks t WHERE t.id = task_id));
-- No INSERT/UPDATE/DELETE policies: only the trigger below writes.

-- ── 2. Maintenance trigger ──────────────────────────────────────────────────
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
      v_round := COALESCE(v_last.round, 0) + 1;
      INSERT INTO public.task_work_sessions (task_id, round, started_at, started_by)
      VALUES (NEW.id, v_round, now(), v_actor);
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
    -- Closed by management without a submit.
    UPDATE public.task_work_sessions
       SET ended_at = now(), ended_by = v_actor, end_reason = 'completed'
     WHERE id = v_open.id;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.tg_task_work_sessions() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_task_work_sessions ON public.tasks;
CREATE TRIGGER trg_task_work_sessions
  AFTER INSERT OR UPDATE OF status ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.tg_task_work_sessions();

-- ── 3. Backfill existing tasks (start times estimated) ─────────────────────
-- Walks each started task's audit log in order:
--   round 1 starts at the first ACCEPT of the assignment (else assignment, else
--   creation) — capped at the first submit;
--   submit_for_review closes the open round (exact time);
--   after changes_requested, the next round starts at that request (the real
--   restart moment was never recorded).
DO $$
DECLARE
  t        record;
  ev       record;
  v_round  integer;
  v_open   boolean;
  v_start  timestamptz;
  v_pend   timestamptz;   -- changes requested, round not restarted yet
BEGIN
  FOR t IN
    SELECT id, status::text AS status, created_at
      FROM public.tasks
     WHERE status::text <> 'not_started'
       AND NOT EXISTS (SELECT 1 FROM public.task_work_sessions s WHERE s.task_id = tasks.id)
  LOOP
    v_round := 0;
    v_open  := false;
    v_pend  := NULL;
    v_start := LEAST(
      COALESCE(
        (SELECT min(a.responded_at) FROM public.task_assignees a
          WHERE a.task_id = t.id AND a.response = 'accepted'),
        (SELECT min(a.assigned_at) FROM public.task_assignees a WHERE a.task_id = t.id),
        t.created_at),
      COALESCE(
        (SELECT min(l.created_at) FROM public.task_audit_log l
          WHERE l.task_id = t.id AND l.action = 'submit_for_review'),
        'infinity'::timestamptz));

    FOR ev IN
      SELECT action, actor_id, created_at FROM public.task_audit_log
       WHERE task_id = t.id AND action IN ('submit_for_review', 'changes_requested')
       ORDER BY created_at
    LOOP
      IF ev.action = 'submit_for_review' THEN
        IF NOT v_open THEN
          v_round := v_round + 1;
          INSERT INTO public.task_work_sessions
            (task_id, round, started_at, start_is_estimated)
          VALUES (t.id, v_round,
                  LEAST(COALESCE(v_pend, v_start), ev.created_at), true);
          v_open := true;
          v_pend := NULL;
        END IF;
        UPDATE public.task_work_sessions
           SET ended_at = ev.created_at, ended_by = ev.actor_id, end_reason = 'submitted'
         WHERE task_id = t.id AND round = v_round;
        v_open := false;
      ELSE -- changes_requested
        v_pend := ev.created_at;
      END IF;
    END LOOP;

    -- Still working right now → an open round.
    IF t.status = 'in_progress' AND NOT v_open THEN
      v_round := v_round + 1;
      INSERT INTO public.task_work_sessions (task_id, round, started_at, start_is_estimated)
      VALUES (t.id, v_round, COALESCE(v_pend, v_start), true);
    END IF;
  END LOOP;
END;
$$;

COMMIT;

-- ── Verify after apply ──────────────────────────────────────────────────────
-- SELECT t.title, s.round, s.started_at, s.ended_at, s.end_reason, s.start_is_estimated
--   FROM public.task_work_sessions s JOIN public.tasks t ON t.id = s.task_id
--  ORDER BY t.title, s.round;
