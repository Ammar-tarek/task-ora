-- ============================================================================
-- ROLLBACK for PROPOSED_montage_hierarchy_columns.sql (HARDENED v5)
-- ============================================================================
-- Fully undoes that migration. Drops ONLY the objects it created:
--   • trigger  tg_tasks_hierarchy_lock   (statement-level advisory lock)
--   • trigger  tg_tasks_prevent_cycle    (row-level cycle + depth guard)
--   • function tg_lock_task_hierarchy()
--   • function tg_prevent_task_cycle()
--   • CHECK constraint tasks_time_estimate_nonneg
--   • columns start_date, time_estimate_minutes, sort_order
--
-- Does NOT drop idx_tasks_parent — that index PRE-EXISTS the migration.
--
-- WARNING: dropping the three columns permanently discards any values written to
-- them AFTER the migration was applied. Roll back only before shipping UI that
-- reads/writes these columns (today the Montage UI keeps Start Date and Time
-- Estimate DISABLED, so nothing is at risk yet). Dropping the guard removes cycle
-- + depth protection — only roll back if you intend to.
--
-- Idempotent: safe even if the migration was only partially applied.
-- ============================================================================

BEGIN;

DROP TRIGGER  IF EXISTS tg_tasks_hierarchy_lock ON public.tasks;
DROP TRIGGER  IF EXISTS tg_tasks_prevent_cycle  ON public.tasks;
DROP FUNCTION IF EXISTS public.tg_lock_task_hierarchy();
DROP FUNCTION IF EXISTS public.tg_prevent_task_cycle();

ALTER TABLE public.tasks
  DROP CONSTRAINT IF EXISTS tasks_time_estimate_nonneg;

ALTER TABLE public.tasks
  DROP COLUMN IF EXISTS start_date,
  DROP COLUMN IF EXISTS time_estimate_minutes,
  DROP COLUMN IF EXISTS sort_order;

COMMIT;

-- Verify (read-only): all should return 0 rows.
--   SELECT 1 FROM pg_trigger WHERE tgname IN ('tg_tasks_hierarchy_lock','tg_tasks_prevent_cycle');
--   SELECT 1 FROM pg_proc    WHERE proname IN ('tg_lock_task_hierarchy','tg_prevent_task_cycle');
--   SELECT 1 FROM information_schema.columns
--     WHERE table_name='tasks'
--       AND column_name IN ('start_date','time_estimate_minutes','sort_order');
-- idx_tasks_parent should STILL exist (not dropped):
--   SELECT indexdef FROM pg_indexes WHERE indexname='idx_tasks_parent';
