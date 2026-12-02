-- ============================================================================
-- PROPOSED — Subtasks inherit the main task's assignees
-- (NOT YET APPLIED — apply only after explicit approval)
-- ============================================================================
-- Why: assigning an employee to a main task now assigns them to every subtask
-- under it too (each as its own pending assignment). Removing them from the
-- main task removes them from those subtasks — but ONLY where the assignment
-- came from the main task, never where a manager assigned them to the subtask
-- directly. To tell the two apart, each inherited row remembers its source.
--
-- Adds (additive, nullable, no behaviour change for existing rows):
--   task_assignees.inherited_from_task_id  — the main task this assignment was
--   cascaded from; NULL = assigned directly. If the source task is deleted the
--   marker is cleared (the assignment itself stays).
--
-- No RLS change: the existing task_assignees policies already decide who may
-- add/remove assignees on each subtask (admins; managers of the team).
-- Rollback: ALTER TABLE public.task_assignees DROP COLUMN inherited_from_task_id;
-- ============================================================================

BEGIN;

ALTER TABLE public.task_assignees
  ADD COLUMN IF NOT EXISTS inherited_from_task_id uuid
  REFERENCES public.tasks(id) ON DELETE SET NULL;

COMMENT ON COLUMN public.task_assignees.inherited_from_task_id IS
  'Main task this assignment was cascaded from (NULL = assigned directly). Removing the employee from that main task removes only these inherited rows.';

CREATE INDEX IF NOT EXISTS task_assignees_inherited_from_idx
  ON public.task_assignees (inherited_from_task_id)
  WHERE inherited_from_task_id IS NOT NULL;

COMMIT;
