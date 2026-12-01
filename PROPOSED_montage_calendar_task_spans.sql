-- ============================================================================
-- PROPOSED — Montage calendar task bars: record when work STARTS and ENDS
-- (NOT YET APPLIED — apply only after explicit approval)
-- ============================================================================
-- Why: the Montage calendar draws each started task as a bar from the day the
-- employee pressed "Start work" until the day they submitted for review. Today
-- neither moment is stored durably:
--   • Start work only flips tasks.status → 'in_progress' (no timestamp).
--   • task_assignees.submitted_at IS cleared by review_task() on APPROVE (and on
--     changes-requested / unsubmit), so an approved task loses its end time.
--
-- Adds (additive, idempotent, nullable — existing behaviour unchanged):
--   1. tasks.started_at            — first time the task left 'not_started'
--                                    for a working status. Server-stamped,
--                                    immutable from the app (cannot be forged
--                                    or cleared by a client).
--   2. task_assignees.finished_at  — this assignee's LAST submit time. Copied
--                                    from submitted_at whenever a submit
--                                    happens; NEVER cleared by the approve /
--                                    changes-requested / unsubmit resets.
--                                    The app decides whether a bar is "open"
--                                    from the task status + submitted_at.
--   3. Two BEFORE-ROW triggers that only modify NEW (no cross-table writes →
--      cannot trip the handoff guards). Trigger names sort AFTER the existing
--      trg_guard_* triggers so the guards never see the stamped column diff.
--   4. One-time backfill for existing rows (approximate, see below).
--
-- Does NOT touch RLS, existing functions, or any other column.
-- Rollback = PROPOSED_montage_calendar_task_spans_ROLLBACK.sql
-- ============================================================================

BEGIN;

-- ── 1. Columns ──────────────────────────────────────────────────────────────
ALTER TABLE public.tasks          ADD COLUMN IF NOT EXISTS started_at  timestamptz;
ALTER TABLE public.task_assignees ADD COLUMN IF NOT EXISTS finished_at timestamptz;

COMMENT ON COLUMN public.tasks.started_at IS
  'When work on the task first started (first move out of not_started into a working status). Server-stamped by trg_tasks_stamp_started_at; immutable from clients. Used by the Montage calendar task bars.';
COMMENT ON COLUMN public.task_assignees.finished_at IS
  'This assignee''s last submit-for-review time. Copied from submitted_at on submit and kept when review resets submitted_at. Used by the Montage calendar task bars.';

-- ── 2. tasks.started_at stamp ───────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.tg_tasks_stamp_started_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    -- Immutable from the app: whatever the client sends, keep the stored value.
    NEW.started_at := OLD.started_at;
  ELSE
    -- INSERT: never trust a client-supplied value.
    NEW.started_at := NULL;
  END IF;

  -- First move into a working status stamps it (tasks may be created directly
  -- as in_progress, or submitted straight from not_started).
  IF NEW.started_at IS NULL
     AND NEW.status::text IN ('in_progress', 'employee_done', 'changes_requested',
                              'completed', 'client_approved', 'client_rejected') THEN
    NEW.started_at := now();
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_tasks_stamp_started_at ON public.tasks;
CREATE TRIGGER trg_tasks_stamp_started_at
  BEFORE INSERT OR UPDATE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.tg_tasks_stamp_started_at();

-- ── 3. task_assignees.finished_at stamp ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.tg_task_assignees_stamp_finished_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.finished_at := NEW.submitted_at;
  ELSIF NEW.submitted_at IS NOT NULL
        AND NEW.submitted_at IS DISTINCT FROM OLD.submitted_at THEN
    -- A (re)submit → this is the newest end of work.
    NEW.finished_at := NEW.submitted_at;
  ELSE
    -- Any other update (accept/reject, review reset, unsubmit, client write)
    -- keeps the stored value. Clients cannot forge or clear it.
    NEW.finished_at := OLD.finished_at;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_task_assignees_stamp_finished_at ON public.task_assignees;
CREATE TRIGGER trg_task_assignees_stamp_finished_at
  BEFORE INSERT OR UPDATE ON public.task_assignees
  FOR EACH ROW EXECUTE FUNCTION public.tg_task_assignees_stamp_finished_at();

-- Trigger functions are never called directly; keep them off the RPC surface.
REVOKE EXECUTE ON FUNCTION public.tg_tasks_stamp_started_at()         FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.tg_task_assignees_stamp_finished_at() FROM PUBLIC, anon, authenticated;

-- ── 4. One-time backfill (existing rows) ────────────────────────────────────
-- Existing triggers would otherwise fire on these maintenance UPDATEs (bump
-- updated_at, re-run CRM/notification triggers, block transferred tasks, and the
-- new stamps would overwrite the backfilled values). Disable ONLY the named
-- triggers for this transaction, then re-enable exactly those.
-- (notify_n8n_task_assignees is already disabled and is NOT touched.)
ALTER TABLE public.tasks DISABLE TRIGGER tasks_updated_at;
ALTER TABLE public.tasks DISABLE TRIGGER trg_guard_task_employee_fields;
ALTER TABLE public.tasks DISABLE TRIGGER trg_guard_task_payment_status;
ALTER TABLE public.tasks DISABLE TRIGGER trg_guard_transferred_task_definition;
ALTER TABLE public.tasks DISABLE TRIGGER task_approved_crm;
ALTER TABLE public.tasks DISABLE TRIGGER trg_notify_task_status;
ALTER TABLE public.tasks DISABLE TRIGGER trg_tasks_stamp_started_at;
ALTER TABLE public.task_assignees DISABLE TRIGGER trg_guard_transferred_task_assignees;
ALTER TABLE public.task_assignees DISABLE TRIGGER trg_task_assignees_stamp_finished_at;

-- Start (approximate): the first ACCEPT of the assignment, else the first
-- assignment, else task creation — capped so it is never after the first submit.
UPDATE public.tasks t
SET started_at = LEAST(
      COALESCE(
        (SELECT min(a.responded_at) FROM public.task_assignees a
          WHERE a.task_id = t.id AND a.response = 'accepted'),
        (SELECT min(a.assigned_at) FROM public.task_assignees a
          WHERE a.task_id = t.id),
        t.created_at),
      COALESCE(
        (SELECT min(l.created_at) FROM public.task_audit_log l
          WHERE l.task_id = t.id AND l.action IN ('submit_for_review', 'submit_partial')),
        'infinity'::timestamptz))
WHERE t.started_at IS NULL
  AND t.status::text IN ('in_progress', 'employee_done', 'changes_requested',
                         'completed', 'client_approved', 'client_rejected');

-- End: the current submitted_at, else this assignee's last submit in the
-- append-only audit log (survives the approve reset).
UPDATE public.task_assignees a
SET finished_at = COALESCE(
      a.submitted_at,
      (SELECT max(l.created_at) FROM public.task_audit_log l
        WHERE l.task_id = a.task_id AND l.actor_id = a.profile_id
          AND l.action IN ('submit_for_review', 'submit_partial')))
WHERE a.finished_at IS NULL;

ALTER TABLE public.tasks ENABLE TRIGGER tasks_updated_at;
ALTER TABLE public.tasks ENABLE TRIGGER trg_guard_task_employee_fields;
ALTER TABLE public.tasks ENABLE TRIGGER trg_guard_task_payment_status;
ALTER TABLE public.tasks ENABLE TRIGGER trg_guard_transferred_task_definition;
ALTER TABLE public.tasks ENABLE TRIGGER task_approved_crm;
ALTER TABLE public.tasks ENABLE TRIGGER trg_notify_task_status;
ALTER TABLE public.tasks ENABLE TRIGGER trg_tasks_stamp_started_at;
ALTER TABLE public.task_assignees ENABLE TRIGGER trg_guard_transferred_task_assignees;
ALTER TABLE public.task_assignees ENABLE TRIGGER trg_task_assignees_stamp_finished_at;

COMMIT;

-- ── Verify after apply ──────────────────────────────────────────────────────
-- SELECT tgname, tgenabled FROM pg_trigger
--  WHERE tgrelid IN ('public.tasks'::regclass, 'public.task_assignees'::regclass)
--    AND NOT tgisinternal ORDER BY 1;          -- all 'O' except notify_n8n_task_assignees 'D'
-- SELECT status, count(*), count(started_at) FROM public.tasks GROUP BY 1;
