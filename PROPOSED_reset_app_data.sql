-- ============================================================================
-- RESET APP DATA — run in the Supabase SQL editor. IRREVERSIBLE. NO BACKUP.
-- ============================================================================
-- Does what the "Reset Application Data" button intends, done directly in SQL
-- (the edge function fails on web via CORS). Whole thing is ONE transaction:
-- if any statement errors, EVERYTHING rolls back and nothing is deleted.
--
-- KEEP:   • the super-admin account  Ammar  (3dd18334-8d23-4f7d-bd22-67621d2633e6)
--         • all TEAMS (6)  • expense_categories  • penalty_types
--         • app_settings   • task_status_options • calendar_team_groups
-- DELETE: • ALL app data (tasks, events, finance/CRM, company ledger, expenses,
--           attendance, penalties, notes, notifications, rooms, custom tables)
--         • EVERY other user account (profiles + auth.users) except the super admin
--
-- Phase 1 wipes public data with triggers + FK checks OFF (so the task guard
-- triggers don't block, and delete order doesn't matter). Phase 2 deletes the
-- accounts with FK checks back ON, so Supabase's auth-internal cascades fire.
-- ============================================================================

BEGIN;

-- ── Phase 1: app data, triggers + FK enforcement disabled ──────────────────
SET session_replication_role = replica;

DELETE FROM public.crm_payment_audit;
DELETE FROM public.crm_entry_corrections;
DELETE FROM public.company_ledger;
DELETE FROM public.task_due_reminder_log;
DELETE FROM public.event_start_reminder_log;
DELETE FROM public.event_reminders;
DELETE FROM public.attendance_reminders;

DELETE FROM public.task_comments;
DELETE FROM public.task_mentions;
DELETE FROM public.task_assignees;
DELETE FROM public.task_approvals;
DELETE FROM public.task_attachments;
DELETE FROM public.task_audit_log;
DELETE FROM public.client_task_visibility;
DELETE FROM public.client_task_column_visibility;
DELETE FROM public.tasks;
DELETE FROM public.task_board_columns;
DELETE FROM public.task_boards;

DELETE FROM public.attendance;
DELETE FROM public.expenses;
DELETE FROM public.penalties;

DELETE FROM public.crm_payments;
DELETE FROM public.crm_entries;

DELETE FROM public.event_attendees;
DELETE FROM public.event_attachments;
DELETE FROM public.room_bookings;
DELETE FROM public.events;
DELETE FROM public.rooms;

DELETE FROM public.note_audit_log;
DELETE FROM public.note_links;
DELETE FROM public.note_attachments;
DELETE FROM public.note_shares;
DELETE FROM public.note_tags;
DELETE FROM public.notes;

DELETE FROM public.cell_audit_log;
DELETE FROM public.custom_cell_values;
DELETE FROM public.custom_rows;
DELETE FROM public.column_status_options;
DELETE FROM public.custom_columns;
DELETE FROM public.table_permissions;
DELETE FROM public.table_views;
DELETE FROM public.custom_tables;

DELETE FROM public.notifications;
DELETE FROM public.ai_interactions;
DELETE FROM public.client_profiles;
DELETE FROM public.user_privileges;
DELETE FROM public.team_privileges;

-- ── Phase 2: accounts, FK enforcement back ON (auth cascades fire) ──────────
SET session_replication_role = DEFAULT;

-- Delete every profile except the super admin. All RESTRICT references to
-- profiles live in the app-data tables wiped above, so this is now unblocked;
-- teams.team_lead_id + app_settings.updated_by auto-null via their SET NULL FKs.
DELETE FROM public.profiles
  WHERE id <> '3dd18334-8d23-4f7d-bd22-67621d2633e6';

-- Delete the matching Auth users (keeps the super admin's login).
DELETE FROM auth.users
  WHERE id <> '3dd18334-8d23-4f7d-bd22-67621d2633e6';

COMMIT;

-- Sanity check after commit (optional):
--   select count(*) from public.profiles;   -- expect 1
--   select count(*) from public.tasks;       -- expect 0
--   select count(*) from public.teams;       -- expect 6
