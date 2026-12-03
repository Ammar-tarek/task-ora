-- ROLLBACK for PROPOSED_moved_tasks_sender_view.sql
-- Restores the previous tasks_sender_view (any sending-team member) and
-- removes the sender read policies + helper.
BEGIN;
DROP POLICY IF EXISTS sender_reads_moved_task_attachments ON public.task_attachments;
DROP POLICY IF EXISTS sender_reads_moved_task_comments ON public.task_comments;
DROP POLICY IF EXISTS sender_reads_moved_task_assignees ON public.task_assignees;
DROP POLICY IF EXISTS tasks_sender_view ON public.tasks;
CREATE POLICY tasks_sender_view ON public.tasks
  FOR SELECT
  USING ((handoff_from_team_id IS NOT NULL) AND (handoff_from_team_id = my_team_id()));
DROP FUNCTION IF EXISTS public.sender_task_ids();
COMMIT;
