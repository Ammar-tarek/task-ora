# Montage hierarchy — concurrency + depth verification (reproducible, v5)

> **STATUS: UNVERIFIED.** This machine has no local Postgres, Docker, psql, or
> Supabase CLI, so the tests below were **NOT executed**. Do NOT run them against
> production. Run on a throwaway Postgres before approving. Nothing — including
> the lock-ordering/deadlock behaviour — is "passed" until you run it.

Installs the **real v5 guard** from `PROPOSED_montage_hierarchy_columns.sql`:
a **BEFORE STATEMENT** advisory-lock trigger + a **BEFORE ROW** cycle/depth guard
(`FOR SHARE` walk, convert-to-main validated). Point 5 (index) confirmed live
(read-only): `CREATE INDEX idx_tasks_parent ON public.tasks USING btree (parent_task_id)`.

---

## Lock-ordering fix (what to prove)

**v4 bug:** the row-level trigger took the advisory lock *after* Postgres had
locked the UPDATE's target row → two sessions could invert row-lock vs advisory
and **deadlock**.

**v5:** advisory lock moves to a **statement-level** trigger, which fires *before*
the statement locks any row. So a second hierarchy statement blocks on the
advisory lock *before* it takes its row lock, and the first session's `FOR SHARE`
walk never waits on it. The exact two-session scenario should now end in a clean
**cycle rejection, not a deadlock** (§2).

**Proven by semantics:** BEFORE STATEMENT fires before BEFORE ROW and before row
locks; `FOR SHARE` reads the latest committed row.
**Reasoned (not guaranteed):** a residual deadlock is still possible if a txn
holds a row lock from an EARLIER statement that the walker needs and then does its
own hierarchy change — Postgres aborts one txn, so no cycle is ever committed (§2c).
**Unverified:** not run live here.

---

## 0) Throwaway Postgres
```bash
docker run --rm -d --name pgcyc -e POSTGRES_PASSWORD=pw -p 5433:5432 postgres:16
# psql "postgresql://postgres:pw@localhost:5433/postgres"   |   docker rm -f pgcyc
```

## 1) setup.sql — minimal table + the REAL v5 triggers
```sql
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.tasks (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parent_task_id uuid REFERENCES public.tasks(id) ON DELETE CASCADE
);
CREATE INDEX IF NOT EXISTS idx_tasks_parent ON public.tasks(parent_task_id);

-- Statement-level: advisory lock FIRST (before any row lock).
CREATE OR REPLACE FUNCTION public.tg_lock_task_hierarchy()
  RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $fn$
BEGIN
  PERFORM pg_advisory_xact_lock(hashtext('taskora:tasks:hierarchy'));
  RETURN NULL;
END; $fn$;

-- Row-level: cycle + depth (no advisory lock here).
CREATE OR REPLACE FUNCTION public.tg_prevent_task_cycle()
  RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $fn$
DECLARE
  cur uuid; new_depth integer := 0; subtree_height integer := 0;
  max_depth constant integer := 6;
BEGIN
  IF NEW.parent_task_id IS NOT NULL AND NEW.parent_task_id = NEW.id THEN
    RAISE EXCEPTION 'A task cannot be its own parent (task %).', NEW.id USING ERRCODE='23514';
  END IF;
  IF NEW.parent_task_id IS NOT NULL THEN
    cur := NEW.parent_task_id;
    WHILE cur IS NOT NULL AND new_depth < 1000 LOOP
      IF cur = NEW.id THEN
        RAISE EXCEPTION 'Invalid move: task % would become a descendant of itself (cycle).',
          NEW.id USING ERRCODE='23514';
      END IF;
      new_depth := new_depth + 1;
      SELECT parent_task_id INTO cur FROM public.tasks WHERE id = cur FOR SHARE;
    END LOOP;
  END IF;
  WITH RECURSIVE sub(id, d) AS (
    SELECT NEW.id, 0
    UNION ALL
    SELECT t.id, s.d + 1 FROM public.tasks t JOIN sub s ON t.parent_task_id = s.id
    WHERE s.d < 100
  )
  SELECT COALESCE(MAX(d), 0) INTO subtree_height FROM sub;
  IF new_depth + subtree_height > max_depth THEN
    RAISE EXCEPTION 'Max hierarchy depth is % (main = 0): deepest subtask would be at depth % (task %).',
      max_depth, new_depth + subtree_height, NEW.id USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END; $fn$;

REVOKE ALL ON FUNCTION public.tg_lock_task_hierarchy() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.tg_prevent_task_cycle()  FROM PUBLIC;
DO $do$
DECLARE r text;
BEGIN
  FOREACH r IN ARRAY ARRAY['anon','authenticated','service_role'] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname=r) THEN
      EXECUTE format('REVOKE ALL ON FUNCTION public.tg_lock_task_hierarchy() FROM %I', r);
      EXECUTE format('REVOKE ALL ON FUNCTION public.tg_prevent_task_cycle()  FROM %I', r);
    END IF;
  END LOOP;
END $do$;

DROP TRIGGER IF EXISTS tg_tasks_hierarchy_lock ON public.tasks;
CREATE TRIGGER tg_tasks_hierarchy_lock
  BEFORE INSERT OR UPDATE OF parent_task_id ON public.tasks
  FOR EACH STATEMENT EXECUTE FUNCTION public.tg_lock_task_hierarchy();

DROP TRIGGER IF EXISTS tg_tasks_prevent_cycle ON public.tasks;
CREATE TRIGGER tg_tasks_prevent_cycle
  BEFORE INSERT OR UPDATE OF parent_task_id ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.tg_prevent_task_cycle();

INSERT INTO public.tasks(id) VALUES
  ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
  ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb')
ON CONFLICT DO NOTHING;
```
Run: `psql "<conn>" -f setup.sql`

## 2) Concurrency — A→B and B→A (no deadlock expected)
**Session 1 (hold, do NOT commit):**
```sql
BEGIN;
UPDATE public.tasks SET parent_task_id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
 WHERE id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';   -- advisory lock taken first; UPDATE 1
```
**Session 2 (while S1 open):**
```sql
BEGIN;
UPDATE public.tasks SET parent_task_id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
 WHERE id='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';   -- EXPECT: BLOCKS on advisory
                                                     -- lock BEFORE locking row B
```
**Session 1:** `COMMIT;`  → **Session 2 unblocks and EXPECT (clean rejection, NOT deadlock):**
```
ERROR:  Invalid move: task bbbbbbbb-... would become a descendant of itself (cycle).
```
`ROLLBACK;`  then `SELECT id, parent_task_id FROM public.tasks;` → only A→B.
Confirm neither session reported `ERROR: deadlock detected`.

**Self-parent on INSERT (point 1):**
```sql
INSERT INTO public.tasks(id, parent_task_id)
VALUES ('cccccccc-cccc-cccc-cccc-cccccccccccc','cccccccc-cccc-cccc-cccc-cccccccccccc');
-- EXPECT: ERROR 'A task cannot be its own parent'.
```

## 2b) Depth-6 + convert-to-main
```sql
INSERT INTO public.tasks(id) VALUES ('00000000-0000-0000-0000-000000000000');
INSERT INTO public.tasks(id, parent_task_id) VALUES
  ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-000000000000'),
  ('22222222-2222-2222-2222-222222222222','11111111-1111-1111-1111-111111111111'),
  ('33333333-3333-3333-3333-333333333333','22222222-2222-2222-2222-222222222222'),
  ('44444444-4444-4444-4444-444444444444','33333333-3333-3333-3333-333333333333'),
  ('55555555-5555-5555-5555-555555555555','44444444-4444-4444-4444-444444444444'),
  ('66666666-6666-6666-6666-666666666666','55555555-5555-5555-5555-555555555555');
-- d7 rejected:
INSERT INTO public.tasks(id, parent_task_id)
VALUES ('77777777-7777-7777-7777-777777777777','66666666-6666-6666-6666-666666666666');
-- EXPECT: ERROR 'Max hierarchy depth is 6 ... depth 7'.

-- Convert-to-main ALLOWED (d1 subtree height 5 → 0+5=5):
UPDATE public.tasks SET parent_task_id=NULL WHERE id='11111111-1111-1111-1111-111111111111';
-- EXPECT: success; then put it back:
UPDATE public.tasks SET parent_task_id='00000000-0000-0000-0000-000000000000'
 WHERE id='11111111-1111-1111-1111-111111111111';

-- Convert-to-main REJECT (seed too-tall subtree with trigger OFF, then convert root):
ALTER TABLE public.tasks DISABLE TRIGGER tg_tasks_prevent_cycle;
INSERT INTO public.tasks(id) VALUES ('c0000000-0000-0000-0000-000000000000');
INSERT INTO public.tasks(id, parent_task_id) VALUES
  ('c1000000-0000-0000-0000-000000000000','c0000000-0000-0000-0000-000000000000'),
  ('c2000000-0000-0000-0000-000000000000','c1000000-0000-0000-0000-000000000000'),
  ('c3000000-0000-0000-0000-000000000000','c2000000-0000-0000-0000-000000000000'),
  ('c4000000-0000-0000-0000-000000000000','c3000000-0000-0000-0000-000000000000'),
  ('c5000000-0000-0000-0000-000000000000','c4000000-0000-0000-0000-000000000000'),
  ('c6000000-0000-0000-0000-000000000000','c5000000-0000-0000-0000-000000000000'),
  ('c7000000-0000-0000-0000-000000000000','c6000000-0000-0000-0000-000000000000'); -- height 7
ALTER TABLE public.tasks ENABLE TRIGGER tg_tasks_prevent_cycle;
UPDATE public.tasks SET parent_task_id=NULL WHERE id='c0000000-0000-0000-0000-000000000000';
-- EXPECT: ERROR 'Max hierarchy depth is 6 ... depth 7'  (convert-to-main IS validated)
```

## 2c) Residual deadlock case (reasoned; expect a SAFE abort)
```sql
-- S1: BEGIN; SELECT * FROM public.tasks WHERE id='<A>' FOR UPDATE;  -- pre-lock row A, stay open
-- S2: BEGIN; UPDATE public.tasks SET parent_task_id='<A>' WHERE id='<B>'; -- holds advisory, walk FOR SHARE on A waits on S1
-- S1: UPDATE public.tasks SET parent_task_id='<B>' WHERE id='<A>';   -- blocks on advisory (held by S2)
-- EXPECT: Postgres reports 'ERROR: deadlock detected' and ABORTS one txn.
--         No cycle is committed → safe. This is the documented residual limit.
```

## 3) Ownership + EXECUTE (PUBLIC via ACL, roles via has_function_privilege)
```sql
SELECT proname, pg_get_userbyid(proowner) AS owner, proacl
FROM pg_proc WHERE proname IN ('tg_lock_task_hierarchy','tg_prevent_task_cycle');

-- PUBLIC is a PSEUDO-ROLE → has_function_privilege('public',...) is INVALID.
-- PUBLIC = grantee OID 0. After REVOKE → 0 rows:
SELECT p.proname, a.grantee, a.privilege_type
FROM pg_proc p
CROSS JOIN LATERAL aclexplode(COALESCE(p.proacl, acldefault('f', p.proowner))) AS a
WHERE p.proname IN ('tg_lock_task_hierarchy','tg_prevent_task_cycle') AND a.grantee = 0;
-- EXPECT: 0 rows.

SELECT
  has_function_privilege('anon','public.tg_prevent_task_cycle()','EXECUTE')          AS anon_cycle,
  has_function_privilege('authenticated','public.tg_prevent_task_cycle()','EXECUTE') AS auth_cycle,
  has_function_privilege('service_role','public.tg_prevent_task_cycle()','EXECUTE')  AS svc_cycle,
  has_function_privilege('anon','public.tg_lock_task_hierarchy()','EXECUTE')          AS anon_lock,
  has_function_privilege('authenticated','public.tg_lock_task_hierarchy()','EXECUTE') AS auth_lock,
  has_function_privilege('service_role','public.tg_lock_task_hierarchy()','EXECUTE')  AS svc_lock;
-- EXPECT: all FALSE.
```

---

## Proven vs reasoned vs unverified
- **Proven (Postgres semantics):** statement-level trigger runs before row locks → advisory lock first; FOR SHARE sees latest committed; NEW.id set on INSERT; recursive CTE bounded.
- **Reasoned:** the exact A/B scenario no longer deadlocks (§2); the residual pre-locked-row case (§2c) ends in a safe abort, never a committed cycle.
- **UNVERIFIED (must run here):** §2 no-deadlock + cycle reject, §2b depth + convert-to-main, §2c safe abort, §3 grants. No live run was done on this machine.
