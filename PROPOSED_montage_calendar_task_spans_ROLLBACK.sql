-- ============================================================================
-- ROLLBACK for PROPOSED_montage_calendar_task_spans.sql
-- ============================================================================
-- Drops ONLY what that migration created. Dropping the columns discards the
-- recorded start/finish times. The app tolerates the columns being absent
-- (Montage calendar bars simply stop appearing).
-- ============================================================================
BEGIN;
DROP TRIGGER IF EXISTS trg_tasks_stamp_started_at ON public.tasks;
DROP TRIGGER IF EXISTS trg_task_assignees_stamp_finished_at ON public.task_assignees;
DROP FUNCTION IF EXISTS public.tg_tasks_stamp_started_at();
DROP FUNCTION IF EXISTS public.tg_task_assignees_stamp_finished_at();
ALTER TABLE public.tasks          DROP COLUMN IF EXISTS started_at;
ALTER TABLE public.task_assignees DROP COLUMN IF EXISTS finished_at;
COMMIT;
