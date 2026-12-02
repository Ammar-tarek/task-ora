-- ============================================================================
-- ALREADY APPLIED (2026-12-02) — DO NOT RUN AGAIN.
-- Live DB already has the column + index, and the bad FK was removed by the
-- hotfix migration hotfix_drop_task_assignees_inherited_fk. Kept for history.
-- Subtasks inherit the main task's assignees
-- ============================================================================
-- Why: assigning an employee to a main task now assigns them to every subtask
-- under it too (each as its own pending assignment). Removing them from the
-- main task removes them from those subtasks — but ONLY where the assignment
-- came from the main task, never where a manager assigned them to the subtask
-- directly. To tell the two apart, each inherited row remembers its source.
--
-- Adds (additive, nullable, no behaviour change for existing rows):
--   task_assignees.inherited_from_task_id  — the main task this assignment was
--   cascaded from; NULL = assigned directly. Plain uuid (no FK, see below); a
--   marker pointing at a deleted main task is harmless.
--
-- No RLS change: the existing task_assignees policies already decide who may
-- add/remove assignees on each subtask (admins; managers of the team).
-- Rollback: ALTER TABLE public.task_assignees DROP COLUMN inherited_from_task_id;
-- ============================================================================

BEGIN;

-- APPLIED 2026-12-02. IMPORTANT: NO foreign key on this column. A FK to
-- tasks(id) gives PostgREST a SECOND tasks<->task_assignees relationship, so
-- every `tasks?select=*,task_assignees(...)` embed fails with HTTP 300
-- (PGRST201) — that broke task/assignee loading in every app version until the
-- FK was dropped (hotfix_drop_task_assignees_inherited_fk). Keep it a plain
-- uuid marker.
ALTER TABLE public.task_assignees
  ADD COLUMN IF NOT EXISTS inherited_from_task_id uuid;

COMMENT ON COLUMN public.task_assignees.inherited_from_task_id IS
  'Main task this assignment was cascaded from (NULL = assigned directly). Removing the employee from that main task removes only these inherited rows.';

CREATE INDEX IF NOT EXISTS task_assignees_inherited_from_idx
  ON public.task_assignees (inherited_from_task_id)
  WHERE inherited_from_task_id IS NOT NULL;

COMMIT;
