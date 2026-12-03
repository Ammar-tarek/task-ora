-- ============================================================================
-- PROPOSED — Moved tasks: the SENDING department's manager follows the task
-- read-only (progress, details, links, comments, assignees, work time)
-- (APPLIED 2026-12-03 by the user in the SQL editor — do not re-run)
-- ============================================================================
-- Context: "Move to another department" (handoff_task) transfers the task:
-- team_id = receiving dept, handoff_from_team_id = sending dept. Policy
-- tasks_sender_view already lets the sending team READ the task row, and the
-- transferred-task guards already block every edit by the sender.
--
-- Gaps fixed here:
--   1. tasks_sender_view allowed ANY member of the sending team (employees
--      too). Now: the sending department's MANAGER only (admins keep full
--      access through their own policy).
--   2. The sender could not read what the receiving department adds:
--      links (task_attachments), comments (task_comments) and who is assigned
--      (task_assignees). New SELECT-only policies for the sending manager.
--   Work time (task_work_sessions) needs nothing: it is readable whenever the
--   task row is readable.
-- No INSERT/UPDATE/DELETE is granted — the sender stays strictly read-only.
-- Rollback = PROPOSED_moved_tasks_sender_view_ROLLBACK.sql
-- ============================================================================

BEGIN;

-- Tasks this caller's department moved out, if the caller is a manager.
-- SECURITY DEFINER so policies on child tables can use it without re-running
-- the tasks RLS (same pattern as manager_task_ids()).
CREATE OR REPLACE FUNCTION public.sender_task_ids()
RETURNS SETOF uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT t.id
    FROM public.tasks t
   WHERE public.is_manager()
     AND t.handoff_from_team_id IS NOT NULL
     AND t.handoff_from_team_id = public.my_team_id();
$$;

REVOKE EXECUTE ON FUNCTION public.sender_task_ids() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sender_task_ids() TO authenticated;

-- 1. Task row: sending MANAGER only.
DROP POLICY IF EXISTS tasks_sender_view ON public.tasks;
CREATE POLICY tasks_sender_view ON public.tasks
  FOR SELECT TO authenticated
  USING (public.is_manager()
         AND handoff_from_team_id IS NOT NULL
         AND handoff_from_team_id = public.my_team_id());

-- 2. Read-only follow-up data for the sending manager.
DROP POLICY IF EXISTS sender_reads_moved_task_attachments ON public.task_attachments;
CREATE POLICY sender_reads_moved_task_attachments ON public.task_attachments
  FOR SELECT TO authenticated
  USING (task_id IN (SELECT public.sender_task_ids()));

DROP POLICY IF EXISTS sender_reads_moved_task_comments ON public.task_comments;
CREATE POLICY sender_reads_moved_task_comments ON public.task_comments
  FOR SELECT TO authenticated
  USING (task_id IN (SELECT public.sender_task_ids()));

DROP POLICY IF EXISTS sender_reads_moved_task_assignees ON public.task_assignees;
CREATE POLICY sender_reads_moved_task_assignees ON public.task_assignees
  FOR SELECT TO authenticated
  USING (task_id IN (SELECT public.sender_task_ids()));

COMMIT;
