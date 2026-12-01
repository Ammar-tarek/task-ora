-- ============================================================================
-- ROLLBACK for PROPOSED_attendance_admin_only.sql
-- Restores the previous attendance policies exactly, removes the self-write
-- guard, and switches WiFi attendance back OFF.
-- ============================================================================
BEGIN;
DROP TRIGGER IF EXISTS attendance_guard_self_write ON public.attendance;
DROP FUNCTION IF EXISTS public.tg_attendance_guard_self_write();

DROP POLICY IF EXISTS attendance_self_select ON public.attendance;
DROP POLICY IF EXISTS attendance_self_insert ON public.attendance;
DROP POLICY IF EXISTS attendance_self_update ON public.attendance;

CREATE POLICY "Employee manages own attendance" ON public.attendance
  FOR ALL
  USING ((public.get_my_role() = 'employee'::public.user_role) AND (employee_id = auth.uid()));

CREATE POLICY manager_team_attendance ON public.attendance
  FOR ALL
  USING (public.is_manager() AND (employee_id IN (SELECT manager_member_ids.id FROM public.manager_member_ids() manager_member_ids(id))))
  WITH CHECK (public.is_manager() AND (employee_id IN (SELECT manager_member_ids.id FROM public.manager_member_ids() manager_member_ids(id))));

UPDATE public.app_settings SET value = 'false' WHERE key = 'wifi_attendance_enabled';
COMMIT;
