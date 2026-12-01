-- ============================================================================
-- PROPOSED — WiFi attendance: admin-only visibility + tamper-proof self writes
-- + switch it ON. (NOT YET APPLIED — apply only after explicit approval)
-- ============================================================================
-- Context: WiFi attendance is re-enabled as a SILENT feature. Staff phones
-- check themselves in/out on the company WiFi; ONLY global admins see
-- attendance (admin page, department-separated).
--
-- Today's RLS on public.attendance:
--   • "Admin full on attendance"        ALL  is_global_admin()          → KEEP
--   • "Employee manages own attendance" ALL  employee + own rows        → REPLACE
--   • "manager_team_attendance"         ALL  manager + own team's rows  → DROP
--
-- After this migration:
--   • Admins: full access (unchanged).
--   • Employees AND managers: SELECT / INSERT / UPDATE their OWN rows only
--     (the device needs this to check itself in/out). No DELETE. Managers can
--     no longer read or edit their team's attendance.
--   • A BEFORE trigger makes every non-admin write tamper-proof: the server —
--     not the phone — sets the date and the check-in/out times, and the admin
--     fields (approval / manual / override) cannot be touched. So nobody can
--     forge their hours through the API.
--   • wifi_attendance_enabled = true (the admin can switch it off again from
--     the Attendance page).
--
-- Not changed: the hours trigger (calc_attendance_hours), the status trigger,
-- the already-disabled check-in/out notification triggers, and cron jobs
-- (attendance reminders / auto-absent stay OFF).
-- Rollback = PROPOSED_attendance_admin_only_ROLLBACK.sql
-- ============================================================================

BEGIN;

-- ── 1. RLS ──────────────────────────────────────────────────────────────────
DROP POLICY IF EXISTS manager_team_attendance ON public.attendance;
DROP POLICY IF EXISTS "Employee manages own attendance" ON public.attendance;

DROP POLICY IF EXISTS attendance_self_select ON public.attendance;
CREATE POLICY attendance_self_select ON public.attendance
  FOR SELECT TO authenticated
  USING (employee_id = auth.uid()
         AND public.get_my_role() IN ('employee', 'manager'));

DROP POLICY IF EXISTS attendance_self_insert ON public.attendance;
CREATE POLICY attendance_self_insert ON public.attendance
  FOR INSERT TO authenticated
  WITH CHECK (employee_id = auth.uid()
              AND public.get_my_role() IN ('employee', 'manager'));

DROP POLICY IF EXISTS attendance_self_update ON public.attendance;
CREATE POLICY attendance_self_update ON public.attendance
  FOR UPDATE TO authenticated
  USING (employee_id = auth.uid()
         AND public.get_my_role() IN ('employee', 'manager'))
  WITH CHECK (employee_id = auth.uid()
              AND public.get_my_role() IN ('employee', 'manager'));

-- ── 2. Tamper-proof self writes ─────────────────────────────────────────────
-- Named so it fires BEFORE attendance_hours_calc / on_attendance_compute_status
-- (BEFORE triggers run in name order: "attendance_guard…" < "attendance_hours…"),
-- so hours/status are always computed from the server-set times.
CREATE OR REPLACE FUNCTION public.tg_attendance_guard_self_write()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_today date := (now() AT TIME ZONE 'Africa/Cairo')::date;
BEGIN
  -- Admins (and trusted server code) keep full control.
  IF public.is_global_admin() OR auth.role() = 'service_role' THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.attendance_date := v_today;
    NEW.check_in_time   := CASE WHEN NEW.check_in_time IS NOT NULL THEN now() END;
    NEW.check_out_time  := NULL;
    NEW.total_hours     := NULL;
  ELSE
    NEW.employee_id     := OLD.employee_id;
    NEW.attendance_date := OLD.attendance_date;
    -- The first check-in of a day is final; a missing one is set to now().
    NEW.check_in_time   := COALESCE(OLD.check_in_time,
                                    CASE WHEN NEW.check_in_time IS NOT NULL THEN now() END);
    -- Check-out: clearing it (back on WiFi) is allowed; setting it = now().
    IF NEW.check_out_time IS NOT NULL
       AND NEW.check_out_time IS DISTINCT FROM OLD.check_out_time THEN
      NEW.check_out_time := now();
    END IF;
    NEW.total_hours     := OLD.total_hours; -- recomputed by attendance_hours_calc
  END IF;

  -- Admin-only fields are never writable by staff.
  NEW.is_approved     := COALESCE(CASE WHEN TG_OP = 'UPDATE' THEN OLD.is_approved END, false);
  NEW.approved_by     := CASE WHEN TG_OP = 'UPDATE' THEN OLD.approved_by END;
  NEW.is_manual       := COALESCE(CASE WHEN TG_OP = 'UPDATE' THEN OLD.is_manual END, false);
  NEW.manual_note     := CASE WHEN TG_OP = 'UPDATE' THEN OLD.manual_note END;
  NEW.is_overridden   := COALESCE(CASE WHEN TG_OP = 'UPDATE' THEN OLD.is_overridden END, false);
  NEW.override_reason := CASE WHEN TG_OP = 'UPDATE' THEN OLD.override_reason END;
  NEW.overridden_by   := CASE WHEN TG_OP = 'UPDATE' THEN OLD.overridden_by END;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.tg_attendance_guard_self_write() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS attendance_guard_self_write ON public.attendance;
CREATE TRIGGER attendance_guard_self_write
  BEFORE INSERT OR UPDATE ON public.attendance
  FOR EACH ROW EXECUTE FUNCTION public.tg_attendance_guard_self_write();

-- ── 3. Switch WiFi attendance ON ────────────────────────────────────────────
-- Company networks stay as configured: ["MOMO","Cashback"] (editable by the
-- admin on the Attendance page).
UPDATE public.app_settings
   SET value = 'true'
 WHERE key = 'wifi_attendance_enabled';

COMMIT;

-- ── Verify after apply ──────────────────────────────────────────────────────
-- SELECT policyname, cmd FROM pg_policies WHERE tablename = 'attendance' ORDER BY 1;
--   → "Admin full on attendance", attendance_self_insert/select/update
-- SELECT tgname FROM pg_trigger WHERE tgrelid = 'public.attendance'::regclass
--    AND NOT tgisinternal ORDER BY 1;   → attendance_guard_self_write listed first
-- SELECT value FROM public.app_settings WHERE key = 'wifi_attendance_enabled'; → true
