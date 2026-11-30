-- ============================================================================
-- PROPOSED — Montage task-hierarchy enhancements (HARDENED v5, NOT YET APPLIED)
-- ============================================================================
-- Run in the Supabase SQL editor AFTER review + AFTER the concurrency/depth test
-- is actually executed on throwaway Postgres (MONTAGE_HIERARCHY_CONCURRENCY_TEST.md).
-- Additive + idempotent. ADDS three nullable columns, a non-negative CHECK, and
-- TWO triggers (statement-level serialization + row-level cycle/depth guard).
-- Creates NO index (one already exists). Does NOT alter/drop existing columns,
-- does NOT touch RLS, does NOT modify sync_task_progress(). Existing rows
-- untouched. Rollback = SEPARATE file.
--
-- ── Change vs v4 (lock-ordering deadlock fix) ───────────────────────────────
--  v4 took the advisory lock inside the BEFORE ROW trigger — i.e. AFTER Postgres
--  had already taken the UPDATE's target row lock. Two sessions could invert:
--    S1 locks row A, takes advisory; S2 locks row B, waits for advisory;
--    S1's FOR SHARE walk waits on row B (held by S2)  → DEADLOCK.
--  v5 moves the advisory lock into a BEFORE **STATEMENT** trigger. Statement-level
--  BEFORE triggers fire before the statement scans/locks any row, so the advisory
--  lock is the FIRST lock acquired. S2 now blocks on the advisory lock BEFORE it
--  locks row B, so S1's walk never waits on S2 → the described scenario cannot
--  deadlock. (Proven by Postgres trigger-firing order; see test for live proof.)
--  Row-level validation (cycle + depth) is unchanged and no longer touches the
--  advisory lock → statement-level serialization and row-level validation are
--  cleanly separated.
--
-- ── Residual deadlock limitation (honest) ───────────────────────────────────
--  If a transaction ALREADY holds a row lock (from an earlier statement) on a row
--  that the advisory-lock holder's FOR SHARE walk needs, AND that transaction then
--  issues its own hierarchy change (blocking on the advisory lock), the two can
--  still deadlock. Postgres DETECTS this and aborts one transaction, so a cycle is
--  NEVER committed — the outcome is a safe abort, not a silently bad write. This
--  residual case needs two concurrent hierarchy writers plus a pre-existing row
--  lock; ordinary use does not hit it.
--
-- ── Guarantees: proven vs reasoned vs unverified ────────────────────────────
--  PROVEN by Postgres semantics:
--    • BEFORE STATEMENT fires before BEFORE ROW and before row locks → advisory
--      lock is acquired first.
--    • SELECT ... FOR SHARE re-reads the latest committed row (EvalPlanQual), so
--      a committed re-parent is visible regardless of snapshot timing.
--    • NEW.id is populated in BEFORE INSERT (defaults precede BEFORE triggers).
--  REASONED (not a hard guarantee): the residual pre-existing-lock deadlock is
--    always resolved safely by Postgres' deadlock detector (abort one).
--  UNVERIFIED: no live two-session run was executed here (no local Postgres).
--    Run the test file before approving.
--
-- ── Recursive subtree CTE safety ────────────────────────────────────────────
--  Single-valued parent_task_id → descendants form a TREE (no diamonds) unless
--  corrupt data holds a cycle; `WHERE s.d < 100` bounds recursion so it always
--  terminates, and a cyclic subtree inflates the height past max_depth → the op
--  is safely REJECTED (fail-closed). Join rides idx_tasks_parent.
--
-- ── Preserved ───────────────────────────────────────────────────────────────
--  max_depth = 6 · convert-to-main validation · subtree-aware depth · existing
--  idx_tasks_parent (no duplicate) · no RLS / auth / global-trigger changes.
--  App is stricter (6 levels, depth <= 5); DB allows depth <= 6 → app stricter,
--  no conflict. Align later in app code if wanted.
-- ============================================================================

BEGIN;

-- 1-3) Additive nullable columns (metadata-only; no table rewrite) -----------
ALTER TABLE public.tasks
  ADD COLUMN IF NOT EXISTS start_date            timestamptz,
  ADD COLUMN IF NOT EXISTS time_estimate_minutes integer,
  ADD COLUMN IF NOT EXISTS sort_order            integer;

COMMENT ON COLUMN public.tasks.start_date IS
  'Optional ClickUp-style start date (Montage hierarchy). NULL = unset.';
COMMENT ON COLUMN public.tasks.time_estimate_minutes IS
  'Optional time estimate in whole minutes (Montage hierarchy). NULL = unset.';
COMMENT ON COLUMN public.tasks.sort_order IS
  'Optional manual sibling ordering (Montage hierarchy). NULL = fall back to created_at.';

-- Non-negative estimate. Idempotent (no ADD CONSTRAINT IF NOT EXISTS in PG).
DO $do$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid = 'public.tasks'::regclass
      AND conname  = 'tasks_time_estimate_nonneg'
  ) THEN
    ALTER TABLE public.tasks
      ADD CONSTRAINT tasks_time_estimate_nonneg
      CHECK (time_estimate_minutes IS NULL OR time_estimate_minutes >= 0) NOT VALID;
  END IF;
END
$do$;

-- 4a) STATEMENT-level serialization: take the advisory lock BEFORE any row lock.
CREATE OR REPLACE FUNCTION public.tg_lock_task_hierarchy()
  RETURNS trigger
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = pg_catalog, public
AS $fn$
BEGIN
  -- First lock acquired by a hierarchy-changing statement, so it cannot invert
  -- with row locks. Transaction-scoped; auto-released at COMMIT/ROLLBACK.
  PERFORM pg_advisory_xact_lock(hashtext('taskora:tasks:hierarchy'));
  RETURN NULL;  -- return value ignored for statement-level triggers
END;
$fn$;

-- 4b) ROW-level validation: cycle prevention + max depth (no advisory lock here).
CREATE OR REPLACE FUNCTION public.tg_prevent_task_cycle()
  RETURNS trigger
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = pg_catalog, public
AS $fn$
DECLARE
  cur            uuid;
  new_depth      integer := 0;             -- depth the moved/created node sits at
  subtree_height integer := 0;             -- levels below the moved node
  max_depth      constant integer := 6;    -- main task = 0 … deepest allowed = 6
BEGIN
  -- Self-parent (null-safe: NULL = id → NULL → not triggered).
  IF NEW.parent_task_id IS NOT NULL AND NEW.parent_task_id = NEW.id THEN
    RAISE EXCEPTION 'A task cannot be its own parent (task %).', NEW.id
      USING ERRCODE = '23514';
  END IF;

  -- Ancestor walk — only when a parent is set. Detects a cycle and measures
  -- new_depth. FOR SHARE re-reads the LATEST COMMITTED ancestor row so a
  -- concurrently-committed re-parent is seen regardless of snapshot timing.
  IF NEW.parent_task_id IS NOT NULL THEN
    cur := NEW.parent_task_id;
    WHILE cur IS NOT NULL AND new_depth < 1000 LOOP
      IF cur = NEW.id THEN
        RAISE EXCEPTION
          'Invalid move: task % would become a descendant of itself (cycle).',
          NEW.id USING ERRCODE = '23514';
      END IF;
      new_depth := new_depth + 1;
      SELECT parent_task_id INTO cur
      FROM public.tasks WHERE id = cur
      FOR SHARE;
    END LOOP;
  END IF;

  -- Height of the subtree being moved/converted (0 for a leaf or a new row).
  -- Checked for EVERY hierarchy change, convert-to-main included (new_depth=0).
  WITH RECURSIVE sub(id, d) AS (
    SELECT NEW.id, 0
    UNION ALL
    SELECT t.id, s.d + 1
    FROM public.tasks t
    JOIN sub s ON t.parent_task_id = s.id
    WHERE s.d < 100
  )
  SELECT COALESCE(MAX(d), 0) INTO subtree_height FROM sub;

  -- Validate the DEEPEST descendant, not just the moved node.
  IF new_depth + subtree_height > max_depth THEN
    RAISE EXCEPTION
      'Max hierarchy depth is % (main = 0): deepest subtask would be at depth % (task %).',
      max_depth, new_depth + subtree_height, NEW.id
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$fn$;

-- Lock down direct EXECUTE on both functions. PUBLIC always; anon/authenticated/
-- service_role explicitly WHEN they exist (Supabase) — guarded so this stays
-- runnable on a plain Postgres that lacks those roles. Triggers still fire
-- regardless of EXECUTE privilege.
REVOKE ALL ON FUNCTION public.tg_lock_task_hierarchy() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.tg_prevent_task_cycle()  FROM PUBLIC;
DO $do$
DECLARE r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('REVOKE ALL ON FUNCTION public.tg_lock_task_hierarchy() FROM %I', r);
      EXECUTE format('REVOKE ALL ON FUNCTION public.tg_prevent_task_cycle()  FROM %I', r);
    END IF;
  END LOOP;
END
$do$;

-- Triggers. Statement-level BEFORE fires before row-level BEFORE and before row
-- locks → advisory lock is taken first. DROP-then-CREATE = idempotent.
DROP TRIGGER IF EXISTS tg_tasks_hierarchy_lock ON public.tasks;
CREATE TRIGGER tg_tasks_hierarchy_lock
  BEFORE INSERT OR UPDATE OF parent_task_id ON public.tasks
  FOR EACH STATEMENT
  EXECUTE FUNCTION public.tg_lock_task_hierarchy();

DROP TRIGGER IF EXISTS tg_tasks_prevent_cycle ON public.tasks;
CREATE TRIGGER tg_tasks_prevent_cycle
  BEFORE INSERT OR UPDATE OF parent_task_id ON public.tasks
  FOR EACH ROW
  EXECUTE FUNCTION public.tg_prevent_task_cycle();

COMMIT;

-- ── Read-only verification AFTER apply (do NOT assume) ───────────────────────
--   SELECT column_name FROM information_schema.columns
--     WHERE table_name='tasks'
--       AND column_name IN ('start_date','time_estimate_minutes','sort_order');  -- 3 rows
--   SELECT conname FROM pg_constraint WHERE conname='tasks_time_estimate_nonneg';
--   SELECT tgname FROM pg_trigger WHERE tgname IN ('tg_tasks_hierarchy_lock','tg_tasks_prevent_cycle');
--   SELECT proname, pg_get_userbyid(proowner) AS owner, proacl
--     FROM pg_proc WHERE proname IN ('tg_lock_task_hierarchy','tg_prevent_task_cycle');
--   -- PUBLIC grants (grantee 0) — expect 0 rows for each function:
--   SELECT p.proname, a.privilege_type
--     FROM pg_proc p
--     CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) a
--     WHERE p.proname IN ('tg_lock_task_hierarchy','tg_prevent_task_cycle') AND a.grantee = 0;
--   -- Real roles (expect all FALSE):
--   SELECT
--     has_function_privilege('anon','public.tg_prevent_task_cycle()','EXECUTE')          AS anon_cycle,
--     has_function_privilege('authenticated','public.tg_prevent_task_cycle()','EXECUTE') AS auth_cycle,
--     has_function_privilege('service_role','public.tg_prevent_task_cycle()','EXECUTE')  AS svc_cycle,
--     has_function_privilege('anon','public.tg_lock_task_hierarchy()','EXECUTE')          AS anon_lock,
--     has_function_privilege('authenticated','public.tg_lock_task_hierarchy()','EXECUTE') AS auth_lock,
--     has_function_privilege('service_role','public.tg_lock_task_hierarchy()','EXECUTE')  AS svc_lock;
--   SELECT indexdef FROM pg_indexes WHERE indexname='idx_tasks_parent';   -- unchanged, no duplicate
