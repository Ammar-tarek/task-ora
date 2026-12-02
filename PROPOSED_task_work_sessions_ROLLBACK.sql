-- ============================================================================
-- ROLLBACK for PROPOSED_task_work_sessions.sql
-- Removes the trigger, its function and the table (recorded rounds are lost).
-- The app tolerates the table being absent (the Work time section is hidden).
-- ============================================================================
BEGIN;
DROP TRIGGER IF EXISTS trg_task_work_sessions ON public.tasks;
DROP FUNCTION IF EXISTS public.tg_task_work_sessions();
DROP TABLE IF EXISTS public.task_work_sessions;
COMMIT;
