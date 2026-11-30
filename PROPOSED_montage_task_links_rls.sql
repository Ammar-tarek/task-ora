-- ============================================================================
-- PROPOSED — let assignees (employees) add their own task links (NOT APPLIED)
-- ============================================================================
-- The Montage "Material / References / Final" links are stored as rows in the
-- existing public.task_attachments table (file_type = category, file_url = the
-- link / \\server\share path, file_name = label). Admins and team managers can
-- already write there (existing policies). Employees currently have READ-ONLY
-- access, so this adds TWO narrow policies so an assigned employee can ADD a
-- link to a task they are on, and REMOVE only the links they added.
--
-- Additive + idempotent. No column/table/trigger changes. Does NOT touch the
-- existing admin/manager/client policies. Scope note: this is the attachments
-- table globally, but only the Montage UI exposes link add/remove, so other
-- departments' behaviour is unchanged in the app. If you want it hard-limited to
-- the Montage team at the DB layer too, say so and I'll add a team check.
--
-- Apply in the Supabase SQL editor after review.
-- ============================================================================

BEGIN;

-- Assigned employees may ADD an attachment/link to their own task.
DROP POLICY IF EXISTS assignee_insert_attachments ON public.task_attachments;
CREATE POLICY assignee_insert_attachments
  ON public.task_attachments
  FOR INSERT
  TO authenticated
  WITH CHECK (
    public.get_my_role() = 'employee'
    AND uploaded_by = auth.uid()
    AND task_id IN (
      SELECT task_id FROM public.task_assignees WHERE profile_id = auth.uid()
    )
  );

-- …and REMOVE only the links they uploaded themselves (never others').
DROP POLICY IF EXISTS assignee_delete_own_attachments ON public.task_attachments;
CREATE POLICY assignee_delete_own_attachments
  ON public.task_attachments
  FOR DELETE
  TO authenticated
  USING (
    public.get_my_role() = 'employee'
    AND uploaded_by = auth.uid()
    AND task_id IN (
      SELECT task_id FROM public.task_assignees WHERE profile_id = auth.uid()
    )
  );

COMMIT;

-- Verify (read-only):
--   SELECT polname, polcmd FROM pg_policy
--   WHERE polrelid='public.task_attachments'::regclass
--     AND polname IN ('assignee_insert_attachments','assignee_delete_own_attachments');
--
-- ROLLBACK (undo):
--   DROP POLICY IF EXISTS assignee_insert_attachments ON public.task_attachments;
--   DROP POLICY IF EXISTS assignee_delete_own_attachments ON public.task_attachments;
