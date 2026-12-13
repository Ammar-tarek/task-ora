// lib/core/repositories/task_repository.dart
// All Supabase queries related to tasks, boards, columns, assignees,
// comments, and edit history.

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/task_model.dart';
import '../models/task_work_session.dart';
import '../utils/assignee_diff.dart';
import '../models/profile_model.dart';
import '../services/supabase_service.dart';
import '../services/realtime_service.dart';
import 'notification_repository.dart';
import 'team_repository.dart';

import 'app_settings_repository.dart';

class TaskRepository {
  static final _client = SupabaseService.client;

  // ── Task select fragment (reused across methods) ────────────────────────────
  static const _taskSelect =
      '*, client:client_profiles(company_name), task_assignees(profile_id, is_lead, response, responded_at, response_reason, assigned_by, profile:profiles!task_assignees_profile_id_fkey(full_name), assigner:profiles!task_assignees_assigned_by_fkey(full_name))';

  // ═══════════════════════════════════════════════════════════════════════════
  // Role-aware fetch (primary entry point)
  // ═══════════════════════════════════════════════════════════════════════════

  /// Fetch tasks visible to [profile] according to role:
  ///   admin / manager → all tasks (manager scoped to their team)
  ///   employee        → team tasks + tasks they are assigned to
  ///   client          → tasks where client_id = profile.id
  ///
  /// [overrideTeamId] is admin-only: forces a team filter on top of the
  /// normal "all" admin view (used by the admin team-switcher UI).
  static Future<List<TaskModel>> fetchTasksForProfile(
    ProfileModel profile, {
    String? overrideTeamId,
  }) async {
    List<TaskModel> tasks = [];
    if (profile.isAdminOrManager) {
      final teamId =
          overrideTeamId ?? (profile.isManager ? profile.teamId : null);
      tasks = await _fetchAll(teamId: teamId);
    } else if (profile.isEmployee) {
      tasks = await _fetchEmployeeTasks(profile);
    } else if (profile.isClient) {
      tasks = await _fetchClientTasks(profile);
    }

    if (!profile.isAdmin) {
      tasks.removeWhere((t) => t.isArchived);
    }

    if (!profile.isSuperAdmin) {
      final cutoff = await AppSettingsRepository.getWorkDataCutoffDate();
      if (cutoff != null && cutoff.trim().isNotEmpty) {
        final cutoffDt = DateTime.tryParse(cutoff);
        if (cutoffDt != null) {
          tasks.removeWhere((t) {
            final dtStr = t.createdAt;
            final dt = DateTime.tryParse(
              dtStr.length >= 10 ? dtStr.substring(0, 10) : dtStr,
            );
            if (dt == null) return false;
            return dt.isBefore(cutoffDt);
          });
        }
      }
    }

    return tasks;
  }

  /// Super Admin manual archive operation:
  /// Archives all completed tasks (`status = 'completed'` and `is_archived = false`).
  /// Stores timestamp and archived_by profile ID.
  /// Idempotent operation — skips tasks already archived.
  static Future<Map<String, dynamic>> archiveCompletedTasks({
    required String superAdminId,
  }) async {
    final now = DateTime.now().toIso8601String();

    try {
      // 1. Fetch unarchived completed tasks
      final unarchivedRes = await _client
          .from('tasks')
          .select('id')
          .eq('status', 'completed')
          .or('is_archived.is.null,is_archived.eq.false');

      final unarchivedList = unarchivedRes as List<dynamic>? ?? [];
      final totalToArchive = unarchivedList.length;

      // 2. Fetch already archived completed tasks (for summary count)
      final alreadyArchivedRes = await _client
          .from('tasks')
          .select('id')
          .eq('status', 'completed')
          .eq('is_archived', true);

      final skippedCount = (alreadyArchivedRes as List<dynamic>? ?? []).length;

      if (totalToArchive > 0) {
        final idsToArchive = unarchivedList
            .map((t) => t['id'] as String)
            .toList();
        await _client
            .from('tasks')
            .update({
              'is_archived': true,
              'archived_at': now,
              'archived_by': superAdminId,
              'updated_at': now,
            })
            .inFilter('id', idsToArchive);
      }

      return {
        'archivedCount': totalToArchive,
        'skippedCount': skippedCount,
        'timestamp': now,
        'error': null,
      };
    } catch (e) {
      return {
        'archivedCount': 0,
        'skippedCount': 0,
        'timestamp': now,
        'error': e.toString(),
      };
    }
  }

  /// Selective archive a single task regardless of status.
  static Future<bool> archiveTask(
    String taskId, {
    required String profileId,
  }) async {
    final now = DateTime.now().toIso8601String();
    try {
      // RLS client: a manager can archive only their own team's task; admin any.
      await _client
          .from('tasks')
          .update({
            'is_archived': true,
            'archived_at': now,
            'archived_by': profileId,
            'updated_at': now,
          })
          .eq('id', taskId);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Batch archive multiple tasks by IDs regardless of status.
  static Future<bool> archiveMultipleTasks(
    List<String> taskIds, {
    required String profileId,
  }) async {
    if (taskIds.isEmpty) return true;
    final now = DateTime.now().toIso8601String();
    try {
      // Chunk into batches of 500 for safety with large lists
      for (var i = 0; i < taskIds.length; i += 500) {
        final chunk = taskIds.sublist(
          i,
          (i + 500 > taskIds.length) ? taskIds.length : i + 500,
        );
        await _client
            .from('tasks')
            .update({
              'is_archived': true,
              'archived_at': now,
              'archived_by': profileId,
              'updated_at': now,
            })
            .inFilter('id', chunk);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Batch mark multiple tasks as completed (status = 'completed', completion_percentage = 100).
  /// Returns `null` on success, or an error message string on failure.
  static Future<String?> completeMultipleTasks(
    List<String> taskIds, {
    required String profileId,
  }) async {
    if (taskIds.isEmpty) return null;
    final now = DateTime.now().toIso8601String();
    try {
      for (var i = 0; i < taskIds.length; i += 500) {
        final chunk = taskIds.sublist(
          i,
          (i + 500 > taskIds.length) ? taskIds.length : i + 500,
        );
        await _client
            .from('tasks')
            .update({
              'status': 'completed',
              'completion_percentage': 100,
              'updated_at': now,
            })
            .inFilter('id', chunk);
      }
      return null;
    } catch (e, stack) {
      debugPrint('Error completing multiple tasks: $e\n$stack');
      return e.toString();
    }
  }

  /// Batch update status and completion percentage for multiple tasks.
  /// Returns `null` on success, or an error message string on failure.
  static Future<String?> updateMultipleTasksStatus(
    List<String> taskIds,
    String newStatus, {
    required String profileId,
  }) async {
    if (taskIds.isEmpty) return null;
    final now = DateTime.now().toIso8601String();
    final updatePayload = <String, dynamic>{
      'status': newStatus,
      'updated_at': now,
    };
    if (newStatus == 'completed') {
      updatePayload['completion_percentage'] = 100;
    } else if (newStatus == 'not_started') {
      updatePayload['completion_percentage'] = 0;
    }

    try {
      for (var i = 0; i < taskIds.length; i += 500) {
        final chunk = taskIds.sublist(
          i,
          (i + 500 > taskIds.length) ? taskIds.length : i + 500,
        );
        await _client.from('tasks').update(updatePayload).inFilter('id', chunk);
      }
      return null;
    } catch (e, stack) {
      debugPrint('Error updating multiple tasks status: $e\n$stack');
      return e.toString();
    }
  }

  /// Count unarchived tasks matching date range and status criteria.
  static Future<int> countUnarchivedTasks({
    DateTime? startDate,
    DateTime? endDate,
    String? statusFilter,
  }) async {
    try {
      dynamic query = _client
          .from('tasks')
          .select('id')
          .or('is_archived.is.null,is_archived.eq.false');

      if (statusFilter != null && statusFilter != 'all') {
        query = query.eq('status', statusFilter);
      }

      if (startDate != null) {
        final startIso = DateTime(
          startDate.year,
          startDate.month,
          startDate.day,
          0,
          0,
          0,
        ).toIso8601String();
        query = query.gte('created_at', startIso);
      }

      if (endDate != null) {
        final endIso = DateTime(
          endDate.year,
          endDate.month,
          endDate.day,
          23,
          59,
          59,
        ).toIso8601String();
        query = query.lte('created_at', endIso);
      }

      final res = await query;
      return (res as List<dynamic>? ?? []).length;
    } catch (_) {
      return 0;
    }
  }

  /// Super Admin manual archive operation by date range and optional status filter.
  static Future<Map<String, dynamic>> archiveTasksByFilter({
    required String superAdminId,
    DateTime? startDate,
    DateTime? endDate,
    String? statusFilter,
  }) async {
    final now = DateTime.now().toIso8601String();

    try {
      dynamic query = _client
          .from('tasks')
          .select('id')
          .or('is_archived.is.null,is_archived.eq.false');

      if (statusFilter != null && statusFilter != 'all') {
        query = query.eq('status', statusFilter);
      }

      if (startDate != null) {
        final startIso = DateTime(
          startDate.year,
          startDate.month,
          startDate.day,
          0,
          0,
          0,
        ).toIso8601String();
        query = query.gte('created_at', startIso);
      }

      if (endDate != null) {
        final endIso = DateTime(
          endDate.year,
          endDate.month,
          endDate.day,
          23,
          59,
          59,
        ).toIso8601String();
        query = query.lte('created_at', endIso);
      }

      final unarchivedRes = await query;
      final unarchivedList = unarchivedRes as List<dynamic>? ?? [];
      final totalToArchive = unarchivedList.length;

      if (totalToArchive > 0) {
        final idsToArchive = unarchivedList
            .map((t) => t['id'] as String)
            .toList();
        for (var i = 0; i < idsToArchive.length; i += 500) {
          final chunk = idsToArchive.sublist(
            i,
            (i + 500 > idsToArchive.length) ? idsToArchive.length : i + 500,
          );
          await _client
              .from('tasks')
              .update({
                'is_archived': true,
                'archived_at': now,
                'archived_by': superAdminId,
                'updated_at': now,
              })
              .inFilter('id', chunk);
        }
      }

      return {'archivedCount': totalToArchive, 'timestamp': now, 'error': null};
    } catch (e) {
      return {'archivedCount': 0, 'timestamp': now, 'error': e.toString()};
    }
  }

  /// Retrieve / unarchive one or more tasks back to active task views.
  static Future<bool> unarchiveTasks(List<String> taskIds) async {
    if (taskIds.isEmpty) return true;
    final now = DateTime.now().toIso8601String();
    try {
      await _client
          .from('tasks')
          .update({
            'is_archived': false,
            'archived_at': null,
            'archived_by': null,
            'updated_at': now,
          })
          .inFilter('id', taskIds);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Fetch all archived tasks (where is_archived = true).
  static Future<List<TaskModel>> fetchArchivedTasks() async {
    try {
      final data = await _client
          .from('tasks')
          .select(_taskSelect)
          .eq('is_archived', true)
          .order('archived_at', ascending: false);
      return (data as List).map((m) => TaskModel.fromMap(m)).toList();
    } catch (_) {
      try {
        final data = await _client
            .from('tasks')
            .select('*')
            .eq('is_archived', true)
            .order('created_at', ascending: false);
        return (data as List).map((m) => TaskModel.fromMap(m)).toList();
      } catch (_) {
        return [];
      }
    }
  }

  static Future<List<TaskModel>> _fetchAll({String? teamId}) async {
    // Manager view (direct-transfer model): own team's tasks (team_id) PLUS
    // tasks this team has handed off (handoff_from_team_id) so the sending
    // manager keeps SELECT-only visibility. RLS still enforces both.
    try {
      final base = _client.from('tasks').select(_taskSelect);
      final query = teamId != null
          ? base
                .or('team_id.eq.$teamId,handoff_from_team_id.eq.$teamId')
                .order('created_at', ascending: false)
          : base.order('created_at', ascending: false);
      final data = await query;
      return (data as List).map((m) => TaskModel.fromMap(m)).toList();
    } catch (_) {
      try {
        final base = _client.from('tasks').select('*');
        final query = teamId != null
            ? base
                  .or('team_id.eq.$teamId,handoff_from_team_id.eq.$teamId')
                  .order('created_at', ascending: false)
            : base.order('created_at', ascending: false);
        final data = await query;
        return (data as List).map((m) => TaskModel.fromMap(m)).toList();
      } catch (_) {
        return [];
      }
    }
  }

  // ── Department handoff (waiting list) ───────────────────────────────────────

  /// Manager sends a task to another department. Detaches it from the source
  /// team so no employee sees it; only the target department's manager sees it
  /// in their Waiting List until they accept it.
  static Future<void> handoffTask({
    required String taskId,
    required String fromTeamId,
    required String toTeamId,
    required String byProfileId,
    String? note,
  }) async {
    // Secure handoff via SECURITY DEFINER RPC: validates caller, source team,
    // destination (exists+active), handoff state and concurrency; clears
    // assignees; writes audit. NO service-role fallback — if the RPC is not
    // deployed this throws and no insecure write happens.
    // DEPLOYMENT DEPENDENCY: apply PROPOSED_handoff_rpcs.sql.
    await _client.rpc(
      'handoff_task',
      params: {'p_task_id': taskId, 'p_to_team_id': toTeamId, 'p_note': note},
    );

    // Send notifications to target & source team leads, managers, and admins
    try {
      final taskData = await fetchTaskDetail(taskId);
      final title = taskData?['title'] as String? ?? 'Task';
      final toTeam = await TeamRepository.fetchById(toTeamId);
      final recipients = <String>{};

      if (toTeam?.teamLeadId != null) {
        recipients.add(toTeam!.teamLeadId!);
      }

      final targetManagers = await _client
          .from('profiles')
          .select('id')
          .eq('team_id', toTeamId)
          .eq('role', 'manager');
      for (final row in (targetManagers as List)) {
        recipients.add(row['id'] as String);
      }

      final fromTeam = await TeamRepository.fetchById(fromTeamId);
      if (fromTeam?.teamLeadId != null) {
        recipients.add(fromTeam!.teamLeadId!);
      }
      final sourceManagers = await _client
          .from('profiles')
          .select('id')
          .eq('team_id', fromTeamId)
          .eq('role', 'manager');
      for (final row in (sourceManagers as List)) {
        recipients.add(row['id'] as String);
      }

      final adminRows = await _client
          .from('profiles')
          .select('id')
          .eq('role', 'admin');
      for (final row in (adminRows as List)) {
        recipients.add(row['id'] as String);
      }

      for (final recipientId in recipients) {
        await NotificationRepository.createNotification(
          recipientId: recipientId,
          type: 'task_handoff',
          title: 'Department Task Switch',
          body:
              'Task "$title" has been moved to ${toTeam?.name ?? "another department"}.',
          referenceType: 'task',
          referenceId: taskId,
        );
      }
    } catch (_) {}
  }

  /// Batch handoff multiple tasks to another department.
  /// Returns `null` on success, or an error message string on failure.
  static Future<String?> handoffMultipleTasks(
    List<TaskModel> tasks, {
    required String toTeamId,
    required String byProfileId,
    String? defaultFromTeamId,
    String? note,
  }) async {
    if (tasks.isEmpty) return null;
    try {
      // Secure per-task handoff via RPC (no service-role fallback). Each call
      // validates authority and clears assignees + writes audit server-side.
      for (final task in tasks) {
        await _client.rpc(
          'handoff_task',
          params: {
            'p_task_id': task.id,
            'p_to_team_id': toTeamId,
            'p_note': note,
          },
        );
      }

      // Send notifications (best effort)
      try {
        final toTeam = await TeamRepository.fetchById(toTeamId);
        final recipients = <String>{};

        if (toTeam?.teamLeadId != null) {
          recipients.add(toTeam!.teamLeadId!);
        }

        final targetManagers = await _client
            .from('profiles')
            .select('id')
            .eq('team_id', toTeamId)
            .eq('role', 'manager');
        for (final row in (targetManagers as List)) {
          recipients.add(row['id'] as String);
        }

        final adminRows = await _client
            .from('profiles')
            .select('id')
            .eq('role', 'admin');
        for (final row in (adminRows as List)) {
          recipients.add(row['id'] as String);
        }

        final count = tasks.length;
        for (final recipientId in recipients) {
          await NotificationRepository.createNotification(
            recipientId: recipientId,
            type: 'task_handoff',
            title: 'Department Task Switch',
            body:
                '$count task(s) have been moved to ${toTeam?.name ?? "another department"}.',
            referenceType: 'task',
            referenceId: tasks.first.id,
          );
        }
      } catch (err) {
        debugPrint('Notification error in handoffMultipleTasks: $err');
      }

      return null;
    } catch (e, stack) {
      debugPrint('Error moving multiple tasks to department: $e\n$stack');
      return e.toString();
    }
  }

  // REMOVED (direct-transfer model): acceptHandoff / rejectHandoff. handoff_task
  // now transfers ownership immediately (team_id = receiving team), so there is
  // no pending accept/reject step and the accept_handoff/reject_handoff RPCs are
  // dropped by PROPOSED_handoff_rpcs.sql. The receiving manager assigns the task
  // from their board; the sending team keeps SELECT-only visibility.

  static Future<List<TaskModel>> _fetchEmployeeTasks(
    ProfileModel profile,
  ) async {
    // Employees see ONLY tasks explicitly assigned to them — never all team
    // tasks. A moved task stays hidden until the manager assigns them.
    try {
      final assigneeRows = await _client
          .from('task_assignees')
          .select('task_id, response')
          .eq('profile_id', profile.id);

      // Hide tasks the employee REJECTED (their row is kept, marked rejected,
      // so managers see it — but the rejecting employee should not).
      final ids = (assigneeRows as List)
          .where((r) => (r as Map)['response'] != 'rejected')
          .map((r) => (r as Map)['task_id'] as String)
          .toList();
      if (ids.isEmpty) return [];

      final data = await _client
          .from('tasks')
          .select(_taskSelect)
          .inFilter('id', ids)
          .order('created_at', ascending: false);
      return (data as List).map((m) => TaskModel.fromMap(m)).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<List<TaskModel>> _fetchClientTasks(ProfileModel profile) async {
    try {
      final data = await _client
          .from('tasks')
          .select(_taskSelect)
          .eq('client_id', profile.id)
          .eq('hidden_from_client', false)
          .order('created_at', ascending: false);
      return (data as List).map((m) => TaskModel.fromMap(m)).toList();
    } catch (_) {
      try {
        final data = await _client
            .from('tasks')
            .select('*')
            .eq('client_id', profile.id)
            .eq('hidden_from_client', false)
            .order('created_at', ascending: false);
        return (data as List).map((m) => TaskModel.fromMap(m)).toList();
      } catch (_) {
        return [];
      }
    }
  }

  /// Tasks a given employee is assigned to, for the Team performance hub.
  /// RLS scopes what the VIEWER may see (admin: all; manager: own team), so a
  /// manager can never pull tasks outside their department via this call.
  static Future<List<TaskModel>> fetchTasksAssignedTo(String profileId) async {
    try {
      final rows = await _client
          .from('task_assignees')
          .select('task_id')
          .eq('profile_id', profileId);
      final ids = (rows as List).map((r) => r['task_id'] as String).toList();
      if (ids.isEmpty) return [];
      final data = await _client
          .from('tasks')
          .select(_taskSelect)
          .inFilter('id', ids)
          .order('created_at', ascending: false);
      return (data as List).map((m) => TaskModel.fromMap(m)).toList();
    } catch (_) {
      return [];
    }
  }

  /// Work rounds (Start work → Submit for review) of [taskId], oldest first.
  /// Returns null when the task_work_sessions table is not available yet
  /// (migration not applied) so the UI can hide the section entirely.
  static Future<List<TaskWorkSession>?> fetchWorkSessions(String taskId) async {
    try {
      final data = await _client
          .from('task_work_sessions')
          // `*` so newer optional columns (edited_at…) are read when present
          // and never break the query before their migration is applied.
          .select(
            '*, '
            'starter:profiles!task_work_sessions_started_by_fkey(full_name), '
            'ender:profiles!task_work_sessions_ended_by_fkey(full_name)',
          )
          .eq('task_id', taskId)
          .order('round', ascending: true);
      return (data as List)
          .map((m) => TaskWorkSession.fromMap(m as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('fetchWorkSessions: $e');
      return null;
    }
  }

  /// Work rounds of many tasks at once (Montage calendar bars), keyed by task
  /// id, oldest round first. Null when the table is not available.
  static Future<Map<String, List<TaskWorkSession>>?> fetchWorkSessionsForTasks(
    List<String> taskIds,
  ) async {
    final out = <String, List<TaskWorkSession>>{};
    if (taskIds.isEmpty) return out;
    try {
      // Chunked so the id list never makes the URL too long.
      for (var i = 0; i < taskIds.length; i += 150) {
        final chunk = taskIds.sublist(i, (i + 150).clamp(0, taskIds.length));
        final data = await _client
            .from('task_work_sessions')
            .select('*')
            .inFilter('task_id', chunk)
            .order('round', ascending: true);
        for (final m in data as List) {
          final r = TaskWorkSession.fromMap(m as Map<String, dynamic>);
          if (r.taskId != null) (out[r.taskId!] ??= []).add(r);
        }
      }
      return out;
    } catch (e) {
      debugPrint('fetchWorkSessionsForTasks: $e');
      return null;
    }
  }

  /// ADMIN only (enforced by the edit_work_session RPC): correct a work
  /// round's start / end. [endedAt] must be null for a still-running round.
  /// Returns null on success, else the server's message.
  static Future<String?> editWorkSession({
    required String sessionId,
    required DateTime startedAt,
    DateTime? endedAt,
  }) async {
    try {
      await _client.rpc(
        'edit_work_session',
        params: {
          'p_id': sessionId,
          'p_started_at': startedAt.toUtc().toIso8601String(),
          'p_ended_at': endedAt?.toUtc().toIso8601String(),
        },
      );
      // Open calendars (e.g. the Montage tab kept alive in the background)
      // redraw their bars right away.
      RealtimeService.instance.notifyLocal('task_work_sessions');
      return null;
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.message.contains('edit_work_session')) {
        return 'Editing work times is not enabled yet '
            '(PROPOSED_work_sessions_admin_edit.sql not applied).';
      }
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Montage calendar: every STARTED task of [teamId] plus every NEW task not
  /// started yet (drawn as a black bar), with each assignee's assigned /
  /// submitted / finished timestamps for the calendar bars.
  /// RLS still decides what the viewer may see. Returns [] when the
  /// started_at / finished_at migration is not applied yet (query error).
  static Future<List<TaskModel>> fetchStartedTasksForCalendar(
    String teamId,
  ) async {
    try {
      final data = await _client
          .from('tasks')
          .select(
            '*, task_assignees(*, profile:profiles!task_assignees_profile_id_fkey(full_name))',
          )
          .eq('team_id', teamId)
          .or('started_at.not.is.null,status.eq.not_started')
          .order('created_at', ascending: true);
      return (data as List)
          .map((m) => TaskModel.fromMap(m as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('fetchStartedTasksForCalendar: $e');
      return [];
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Legacy fetch (kept for backward compat — prefer fetchTasksForProfile)
  // ═══════════════════════════════════════════════════════════════════════════

  static Future<List<TaskModel>> fetchTasks({
    String? userId,
    String? teamId,
  }) async {
    try {
      final base = _client.from('tasks').select(_taskSelect);
      dynamic query;
      if (userId != null) {
        query = base
            .eq('created_by', userId)
            .order('created_at', ascending: false);
      } else if (teamId != null) {
        query = base
            .eq('team_id', teamId)
            .order('created_at', ascending: false);
      } else {
        query = base.order('created_at', ascending: false);
      }
      final data = await query;
      return (data as List).map((m) => TaskModel.fromMap(m)).toList();
    } catch (_) {
      try {
        final base = _client.from('tasks').select('*');
        dynamic query;
        if (userId != null) {
          query = base
              .eq('created_by', userId)
              .order('created_at', ascending: false);
        } else if (teamId != null) {
          query = base
              .eq('team_id', teamId)
              .order('created_at', ascending: false);
        } else {
          query = base.order('created_at', ascending: false);
        }
        final data = await query;
        return (data as List).map((m) => TaskModel.fromMap(m)).toList();
      } catch (_) {
        return [];
      }
    }
  }

  static Future<Map<String, List<TaskModel>>> fetchKanbanTasks({
    String? userId,
    String? teamId,
  }) async {
    final tasks = await fetchTasks(userId: userId, teamId: teamId);
    return {
      'not_started': tasks.where((t) => t.status == 'not_started').toList(),
      'in_progress': tasks.where((t) => t.status == 'in_progress').toList(),
      'employee_done': tasks.where((t) => t.status == 'employee_done').toList(),
      'client_approved': tasks
          .where((t) => t.status == 'client_approved')
          .toList(),
      'client_rejected': tasks
          .where((t) => t.status == 'client_rejected')
          .toList(),
      'completed': tasks.where((t) => t.status == 'completed').toList(),
      'on_hold': tasks.where((t) => t.status == 'on_hold').toList(),
    };
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Task detail — full join
  // ═══════════════════════════════════════════════════════════════════════════

  static Future<Map<String, dynamic>?> fetchTaskDetail(String taskId) async {
    // Level 1 — full join (all optional tables)
    try {
      final data = await _client
          .from('tasks')
          .select('''
            *,
            task_assignees(profile_id, is_lead, response, responded_at, response_reason, submitted_at, profile:profiles!task_assignees_profile_id_fkey(full_name, avatar_url)),
            task_comments(id, content, is_internal, created_at, author:profiles(full_name)),
            task_attachments(id, file_name, file_url, file_type, is_client_visible),
            task_approvals(id, employee_done_at, client_decision, client_reviewed_at, review_decision, review_reason, reviewed_at, reviewer_id)
          ''')
          .eq('id', taskId)
          .single();
      return data;
    } catch (_) {}

    // Level 2 — assignees + comments (most commonly present tables)
    try {
      final data = await _client
          .from('tasks')
          .select('''
            *,
            task_assignees(profile_id, is_lead, response, submitted_at, profile:profiles!task_assignees_profile_id_fkey(full_name, avatar_url)),
            task_comments(id, content, is_internal, created_at, author:profiles(full_name))
          ''')
          .eq('id', taskId)
          .single();
      return data;
    } catch (_) {}

    // Level 3 — assignees only
    try {
      final data = await _client
          .from('tasks')
          .select(
            '*, task_assignees(profile_id, is_lead, response, submitted_at, profile:profiles!task_assignees_profile_id_fkey(full_name, avatar_url))',
          )
          .eq('id', taskId)
          .single();
      return data;
    } catch (_) {}

    // Level 4 — bare task row
    try {
      return await _client.from('tasks').select('*').eq('id', taskId).single();
    } catch (_) {
      return null;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Edit history
  // ═══════════════════════════════════════════════════════════════════════════

  /// Fetch the last 20 edits for [taskId].
  /// Silently returns [] if the task_edit_logs table does not exist yet.
  static Future<List<TaskEditLog>> fetchEditHistory(String taskId) async {
    try {
      final data = await _client
          .from('task_audit_log')
          .select('*, actor:profiles!actor_id(full_name)')
          .eq('task_id', taskId)
          .order('created_at', ascending: false)
          .limit(20);
      return (data as List)
          .map((m) => TaskEditLog.fromMap(m as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Insert one row into task_edit_logs.
  /// Fire-and-forget: errors are swallowed so that a missing table never
  /// blocks a legitimate task save.
  static Future<void> logTaskEdit(
    String taskId,
    String editedBy,
    String summary,
  ) async {
    try {
      await _client
          .from('task_audit_log')
          .insert(
            buildAuditInsert(taskId: taskId, actorId: editedBy, notes: summary),
          );
    } catch (_) {}
  }

  /// Build the audit-log insert payload. [actorId] is always the acting user,
  /// so the row can never be forged for someone else — matching the RLS CHECK
  /// (actor_id = auth.uid()). Pure + testable.
  static Map<String, dynamic> buildAuditInsert({
    required String taskId,
    required String actorId,
    required String notes,
    String action = 'edit',
  }) => {
    'task_id': taskId,
    'actor_id': actorId,
    'action': action,
    'notes': notes,
  };

  // ═══════════════════════════════════════════════════════════════════════════
  // Comments
  // ═══════════════════════════════════════════════════════════════════════════

  static Future<List<TaskComment>> fetchComments(String taskId) async {
    try {
      final data = await _client
          .from('task_comments')
          .select(
            'id, content, is_internal, created_at, author:profiles(full_name)',
          )
          .eq('task_id', taskId)
          .order('created_at', ascending: true);
      return (data as List)
          .map((m) => TaskComment.fromMap(m as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<bool> addComment(
    String taskId,
    String authorId,
    String content, {
    bool isInternal = true,
  }) async {
    try {
      await _client.from('task_comments').insert({
        'task_id': taskId,
        'author_id': authorId,
        'content': content,
        'is_internal': isInternal,
      });

      try {
        final taskData = await fetchTaskDetail(taskId);
        if (taskData != null) {
          final title = taskData['title'] as String? ?? 'Task';
          final teamId = taskData['team_id'] as String?;
          final assignees = taskData['task_assignees'] as List? ?? [];
          final assigneeIds = assignees
              .map((a) => a['profile_id'] as String)
              .toList();

          final authorData = await _client
              .from('profiles')
              .select('full_name')
              .eq('id', authorId)
              .maybeSingle();
          final authorName = authorData?['full_name'] as String? ?? 'A user';
          final preview = content.length > 50
              ? '${content.substring(0, 50)}…'
              : content;

          await NotificationRepository.notifyAction(
            title: 'New Comment on "$title"',
            body: '$authorName: $preview',
            type: 'task_comment',
            referenceType: 'task',
            referenceId: taskId,
            teamId: teamId,
            targetUserIds: assigneeIds,
            actorId: authorId,
          );
        }
      } catch (_) {}

      return true;
    } catch (_) {
      return false;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // CRUD helpers
  // ═══════════════════════════════════════════════════════════════════════════

  static Future<void> updateTaskStatus(
    String taskId,
    String newStatus, {
    String? updatedBy,
  }) async {
    try {
      await _client
          .from('tasks')
          .update({'status': newStatus})
          .eq('id', taskId);
      // Status-change notifications are sent by the DB trigger notify_task_status
      // (single authoritative path). Do NOT notify here or recipients double up.
    } on PostgrestException catch (e) {
      throw Exception('Status update failed [${e.code}]: ${e.message}');
    }
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // Approval workflow (internal review — no client gate)
  //   employee_done → manager/admin approve → completed
  //   employee_done → manager/admin reject  → changes_requested (+reason)
  // Status + task_approvals + audit are written atomically server-side by the
  // SECURITY DEFINER RPCs. Notifications are sent by the notify_task_status
  // trigger (NOT from here) so there is a single source and no duplicates.
  // DEPLOYMENT DEPENDENCY: apply PROPOSED_task_approval_workflow.sql first.
  // ═══════════════════════════════════════════════════════════════════════════

  /// Full name for a profile id (used to show the reviewer). Null on miss.
  static Future<String?> fetchProfileName(String profileId) async {
    try {
      final r = await _client
          .from('profiles')
          .select('full_name')
          .eq('id', profileId)
          .maybeSingle();
      return r?['full_name'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Employee submits an assigned task for review (→ 'employee_done').
  /// Returns null on success, or an error message string on failure.
  static Future<String?> submitForReview(String taskId) async {
    try {
      await _client.rpc(
        'submit_task_for_review',
        params: {'p_task_id': taskId},
      );
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Assignee pulls THEIR OWN submission back out before the task reaches review
  /// (used while teammates have not submitted yet). Returns null on success.
  static Future<String?> unsubmitForReview(String taskId) async {
    try {
      await _client.rpc(
        'unsubmit_task_for_review',
        params: {'p_task_id': taskId},
      );
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Employee accepts or rejects a task assigned to them. [accept] false
  /// requires [reason]. Writes task_assignees.response server-side (RPC);
  /// never changes the task's review/completion status. Returns null on
  /// success, else an error message.
  static Future<String?> respondToAssignment(
    String taskId, {
    required bool accept,
    String? reason,
  }) async {
    try {
      await _client.rpc(
        'respond_to_assignment',
        params: {
          'p_task_id': taskId,
          'p_decision': accept ? 'accepted' : 'rejected',
          'p_reason': reason,
        },
      );
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Employee-permitted edit: update ONLY the task deadline (due_date). The
  /// employee field-guard trigger blocks any other column. [dueDate] is a plain
  /// date string (yyyy-MM-dd) or null to clear. Returns null on success.
  static Future<String?> updateDeadline(String taskId, String? dueDate) async {
    try {
      await _client
          .from('tasks')
          .update({'due_date': dueDate})
          .eq('id', taskId);
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Employee workflow action: move an accepted task to 'in_progress'.
  /// Returns null on success, else an error message.
  static Future<String?> startWork(String taskId) async {
    try {
      await _client
          .from('tasks')
          .update({'status': 'in_progress'})
          .eq('id', taskId);
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Admin / manager (Montage): put a task ON HOLD so the employee works on
  /// another task ([hold] true), or RESUME it ([hold] false → in_progress).
  /// The DB trigger stops the work clock on hold and starts a new work round
  /// on resume. The status guard limits managers to their own department.
  static Future<String?> setTaskHold(
    String taskId, {
    required bool hold,
  }) async {
    try {
      await _client
          .from('tasks')
          .update({'status': hold ? 'on_hold' : 'in_progress'})
          .eq('id', taskId);
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Assignee retreats a submitted task back OUT of review → 'in_progress'.
  /// RLS (tasks_employee_update) limits this to the assignee/creator.
  static Future<String?> withdrawFromReview(String taskId) async {
    try {
      await _client
          .from('tasks')
          .update({'status': 'in_progress'})
          .eq('id', taskId);
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Manager (own team) or admin approves or requests changes on a submitted
  /// task. [approved] true → 'completed'; false → 'changes_requested' and
  /// [reason] is required. Returns null on success, else an error message.
  static Future<String?> reviewTask(
    String taskId, {
    required bool approved,
    String? reason,
  }) async {
    try {
      await _client.rpc(
        'review_task',
        params: {
          'p_task_id': taskId,
          'p_decision': approved ? 'approved' : 'changes_requested',
          'p_reason': reason,
        },
      );
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Montage-only: set the reel payment status ('paid' | 'not_paid' | 'done').
  /// RLS + the payment-guard trigger enforce who may change it (admin or the
  /// task's team manager); this call just writes and notifies.
  static Future<void> updatePaymentStatus(
    String taskId,
    String paymentStatus, {
    String? updatedBy,
  }) async {
    try {
      await _client
          .from('tasks')
          .update({'payment_status': paymentStatus})
          .eq('id', taskId);

      try {
        final taskData = await fetchTaskDetail(taskId);
        if (taskData != null) {
          final title = taskData['title'] as String? ?? 'Task';
          final teamId = taskData['team_id'] as String?;
          final assignees = taskData['task_assignees'] as List? ?? [];
          final assigneeIds = assignees
              .map((a) => a['profile_id'] as String)
              .toList();
          final label = paymentStatus == 'not_paid'
              ? 'Not Paid'
              : paymentStatus == 'paid'
              ? 'Paid'
              : 'Done';
          await NotificationRepository.notifyAction(
            title: 'Payment Status Updated',
            body: 'Task "$title" payment status changed to "$label".',
            type: 'task_status_changed',
            referenceType: 'task',
            referenceId: taskId,
            teamId: teamId,
            targetUserIds: assigneeIds,
            actorId: updatedBy,
          );
        }
      } catch (_) {}
    } on PostgrestException catch (e) {
      throw Exception('Payment status update failed [${e.code}]: ${e.message}');
    }
  }

  static Future<void> updateTaskProgress(String taskId, int pct) async {
    await _client
        .from('tasks')
        .update({'completion_percentage': pct})
        .eq('id', taskId);
  }

  static Future<String?> createTask({
    required String title,
    required String createdBy,
    String? teamId,
    String? clientId,
    String? description,
    String priority = 'medium',
    String status = 'not_started',
    String? dueDate,
    double? cost,
    int completionPercentage = 0,
    String? parentTaskId,
    String? startDate,
    int? timeEstimateMinutes,
  }) async {
    try {
      final result = await _client
          .from('tasks')
          .insert({
            'title': title,
            'created_by': createdBy,
            'team_id': teamId,
            'client_id': clientId,
            'description': description,
            'priority': priority,
            'due_date': dueDate,
            'status': status,
            'completion_percentage': completionPercentage,
            'cost': ?cost,
            // Hierarchy link (column already exists). null = a Main Task.
            'parent_task_id': ?parentTaskId,
            // Montage hierarchy columns (migration applied). Omitted when null.
            'start_date': ?startDate,
            'time_estimate_minutes': ?timeEstimateMinutes,
          })
          .select('id')
          .single();
      final taskId = result['id'] as String;

      try {
        await NotificationRepository.notifyAction(
          title: 'New Task Created',
          body: 'Task "$title" has been created.',
          type: 'task_created',
          referenceType: 'task',
          referenceId: taskId,
          teamId: teamId,
          actorId: createdBy,
        );
      } catch (_) {}

      return taskId;
    } catch (_) {
      return null;
    }
  }

  /// Turn [task] into the first of a numbered series and create [count] more.
  /// The main task is renamed to "Title 1"; the new copies continue from 2
  /// ("Title 2", "Title 3", …). Copies carry ONLY the client and department
  /// (team) — no assignees, default priority/status, no other details. The
  /// original task keeps its assignees and all its details (only the title
  /// gains the " 1" suffix).
  /// Returns the number of copies created, or 0 on failure.
  static Future<int> incrementTask({
    required TaskModel task,
    required int count,
    required String createdBy,
  }) async {
    if (count <= 0) return 0;
    try {
      // Strip any existing trailing " <number>" so re-incrementing stays clean.
      final base = task.title.replaceFirst(RegExp(r'\s+\d+$'), '').trim();

      // Copies numbered from 2 (the main task is #1).
      final rows = <Map<String, dynamic>>[
        for (var i = 2; i <= count + 1; i++)
          {
            'title': '$base $i',
            'created_by': createdBy,
            'team_id': task.teamId,
            'client_id': task.clientId,
            'priority': 'medium',
            'status': 'not_started',
          },
      ];
      await _client.from('tasks').insert(rows);

      // Rename the main task to "<base> 1" so the series reads 1, 2, 3, …
      await _client
          .from('tasks')
          .update({'title': '$base 1'})
          .eq('id', task.id);

      try {
        await NotificationRepository.notifyAction(
          title: 'Tasks Created',
          body: '$count copies of "$base" were created.',
          type: 'task_created',
          referenceType: 'task',
          referenceId: task.id,
          teamId: task.teamId,
          actorId: createdBy,
        );
      } catch (_) {}

      return count;
    } catch (_) {
      return 0;
    }
  }

  /// Update task fields and optionally log the edit.
  /// Pass [editedBy] + [editSummary] to record who changed what.
  /// Admin/manager toggle: show or hide a task from the client portal view.
  /// Staff always keep seeing it; only the client's own list is filtered.
  static Future<bool> setTaskClientVisibility(
    String taskId,
    bool hiddenFromClient,
  ) async {
    try {
      await _client
          .from('tasks')
          .update({'hidden_from_client': hiddenFromClient})
          .eq('id', taskId);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> updateTask({
    required String id,
    required String title,
    String? description,
    required String priority,
    required String status,
    String? dueDate,
    required int completionPercentage,
    double? cost,
    String? clientId,
    bool clearClient = false,
    String? teamId,
    bool? hiddenFromClient,
    String? editedBy,
    String? editSummary,
    // Montage: planned start (tasks.start_date). Written only when
    // [setStartDate] is true, so other teams' saves never touch it.
    String? startDate,
    bool setStartDate = false,
  }) async {
    try {
      final payload = <String, dynamic>{
        'title': title,
        'priority': priority,
        'status': status,
        'due_date': dueDate,
        if (setStartDate) 'start_date': startDate,
        'completion_percentage': completionPercentage,
        // explicit null clears the FK; only set when admin chose to change it
        if (clientId != null || clearClient) 'client_id': clientId,
        'team_id': teamId,
      };
      if (hiddenFromClient != null) {
        payload['hidden_from_client'] = hiddenFromClient;
      }
      if (description != null) payload['description'] = description;
      if (cost != null) payload['cost'] = cost;
      if (cost == null) payload['cost'] = null;

      await _client.from('tasks').update(payload).eq('id', id);

      // Log the edit (fire-and-forget — missing table is fine)
      if (editedBy != null) {
        await logTaskEdit(id, editedBy, editSummary ?? 'Task updated');
      }

      try {
        final taskData = await fetchTaskDetail(id);
        if (taskData != null) {
          final assignees = taskData['task_assignees'] as List? ?? [];
          final assigneeIds = assignees
              .map((a) => a['profile_id'] as String)
              .toList();
          await NotificationRepository.notifyAction(
            title: 'Task Updated',
            body: 'Task "$title" details were updated.',
            type: 'task_updated',
            referenceType: 'task',
            referenceId: id,
            teamId: teamId,
            targetUserIds: assigneeIds,
            actorId: editedBy,
          );
        }
      } catch (_) {}

      return true;
    } on PostgrestException catch (e) {
      throw Exception('Task update failed [${e.code}]: ${e.message}');
    } catch (e) {
      throw Exception('Task update error: $e');
    }
  }

  /// Employee-only save: update ONLY status and completion_percentage.
  static Future<bool> updateTaskStatusAndProgress({
    required String id,
    required String status,
    required int completionPercentage,
    String? editedBy,
  }) async {
    try {
      await _client
          .from('tasks')
          .update({
            'status': status,
            'completion_percentage': completionPercentage,
          })
          .eq('id', id);

      if (editedBy != null) {
        await logTaskEdit(id, editedBy, 'Status / progress updated');
      }
      // Status-change notifications come from the DB trigger notify_task_status
      // (single authoritative path) — no app-side notify here (avoids duplicates).

      return true;
    } on PostgrestException catch (e) {
      throw Exception('Update failed [${e.code}]: ${e.message}');
    } catch (e) {
      throw Exception('Update error: $e');
    }
  }

  static Future<bool> deleteTask(String id) async {
    try {
      String? title;
      String? teamId;
      List<String> assigneeIds = [];
      try {
        final taskData = await fetchTaskDetail(id);
        if (taskData != null) {
          title = taskData['title'] as String?;
          teamId = taskData['team_id'] as String?;
          final assignees = taskData['task_assignees'] as List? ?? [];
          assigneeIds = assignees
              .map((a) => a['profile_id'] as String)
              .toList();
        }
      } catch (_) {}

      await _client.from('tasks').delete().eq('id', id);

      if (title != null) {
        try {
          await NotificationRepository.notifyAction(
            title: 'Task Deleted',
            body: 'Task "$title" was removed.',
            type: 'task_deleted',
            teamId: teamId,
            targetUserIds: assigneeIds,
          );
        } catch (_) {}
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> updateTaskAssignees(
    String taskId,
    List<String> profileIds, {
    required String assignedBy,
  }) {
    return assignEmployees(
      taskId: taskId,
      profileIds: profileIds,
      assignedBy: assignedBy,
    );
  }

  /// Saves the assignee list of [taskId] as a DIFF against what is stored:
  /// only newly selected people are added (pending + notified) and only
  /// deselected people are removed. Everyone else keeps their accept / submit
  /// state. (The old version deleted and re-inserted every row on every save,
  /// which reset all accepts and re-notified everybody.)
  ///
  /// Subtasks: people added here are also assigned to every subtask under
  /// [taskId] (each its own pending assignment + notification); people removed
  /// here are removed from the subtasks where the assignment came from this
  /// task — direct subtask assignments are kept.
  ///
  /// [inheritedFrom]: profile id → source main task, for rows created on a
  /// new subtask from its parent's pre-selected assignees.
  static Future<bool> assignEmployees({
    required String taskId,
    required List<String> profileIds,
    required String assignedBy,
    Map<String, String> inheritedFrom = const {},
  }) async {
    try {
      final rows = await _client
          .from('task_assignees')
          .select('profile_id, is_lead')
          .eq('task_id', taskId);
      final current = <String, bool>{
        for (final r in rows as List)
          r['profile_id'] as String: r['is_lead'] as bool? ?? false,
      };
      final diff = AssigneeDiff.compute(current, profileIds);

      if (diff.removed.isNotEmpty) {
        await _client
            .from('task_assignees')
            .delete()
            .eq('task_id', taskId)
            .inFilter('profile_id', diff.removed);
      }

      if (diff.added.isNotEmpty) {
        await _insertAssignees([
          for (final pId in diff.added)
            {
              'task_id': taskId,
              'profile_id': pId,
              'is_lead': pId == diff.lead,
              'assigned_by': assignedBy,
              if (inheritedFrom[pId] != null)
                'inherited_from_task_id': inheritedFrom[pId],
              // response defaults to 'pending' at the DB level.
            },
        ]);
      }

      if (diff.leadChanged && diff.lead != null) {
        await _client
            .from('task_assignees')
            .update({'is_lead': false})
            .eq('task_id', taskId)
            .neq('profile_id', diff.lead!);
        await _client
            .from('task_assignees')
            .update({'is_lead': true})
            .eq('task_id', taskId)
            .eq('profile_id', diff.lead!);
      }

      // Notify ONLY the newly added assignees (never self).
      if (diff.added.isNotEmpty) {
        try {
          final taskData = await fetchTaskDetail(taskId);
          if (taskData != null) {
            final body = _assignmentBody(taskData);
            for (final pid in diff.added) {
              if (pid == assignedBy) continue;
              await NotificationRepository.createNotification(
                recipientId: pid,
                type: 'task_assigned',
                title: 'New task assigned to you',
                body: body,
                referenceType: 'task',
                referenceId: taskId,
              );
            }
          }
        } catch (_) {}
      }

      // Cascade to subtasks.
      if (diff.added.isNotEmpty || diff.removed.isNotEmpty) {
        await _cascadeToSubtasks(
          mainTaskId: taskId,
          added: diff.added,
          removed: diff.removed,
          assignedBy: assignedBy,
        );
      }

      return true;
    } on PostgrestException catch (e) {
      throw Exception('Assignees update failed [${e.code}]: ${e.message}');
    } catch (e) {
      throw Exception('Assignees update error: $e');
    }
  }

  /// Active (not rejected) assignees of [parentId] → the main task their
  /// assignment originates from (their own inherited source, else the parent
  /// itself). Used to pre-select a new subtask's assignees so that removing
  /// someone from the main task later also removes them from the new subtask.
  static Future<Map<String, String>> fetchInheritableAssignees(
    String parentId,
  ) async {
    try {
      final rows = await _client
          .from('task_assignees')
          .select('*')
          .eq('task_id', parentId);
      return {
        for (final r in rows as List)
          if (r['response'] != 'rejected')
            r['profile_id'] as String:
                (r['inherited_from_task_id'] as String?) ?? parentId,
      };
    } catch (_) {
      return const {};
    }
  }

  /// Body for assignment pings: title, optional "Part of", description, due
  /// date and priority — one per line.
  static String _assignmentBody(
    Map<String, dynamic> taskData, {
    String? partOf,
  }) {
    final title = taskData['title'] as String? ?? 'New Task';
    final desc = (taskData['description'] as String?)?.trim() ?? '';
    final due = (taskData['due_date'] as String?)?.trim() ?? '';
    final priority = (taskData['priority'] as String?)?.trim() ?? '';
    final buf = StringBuffer('Task: $title');
    if (partOf != null && partOf.isNotEmpty) buf.write('\nPart of: $partOf');
    if (desc.isNotEmpty) buf.write('\n$desc');
    if (due.isNotEmpty) buf.write('\nDue: $due');
    if (priority.isNotEmpty) buf.write('\nPriority: $priority');
    return buf.toString();
  }

  /// Insert assignee rows. If the inherited_from_task_id column does not exist
  /// yet (PROPOSED_task_assignee_inheritance.sql not applied), retry without it
  /// so assigning keeps working.
  static Future<void> _insertAssignees(List<Map<String, dynamic>> rows) async {
    try {
      await _client.from('task_assignees').insert(rows);
    } on PostgrestException catch (e) {
      final missingColumn = e.message.contains('inherited_from_task_id');
      if (!missingColumn) rethrow;
      await _client.from('task_assignees').insert([
        for (final r in rows) Map.of(r)..remove('inherited_from_task_id'),
      ]);
    }
  }

  /// All tasks below [taskId] (children, grandchildren, …) as id → title.
  static Future<Map<String, String>> _descendants(String taskId) async {
    final out = <String, String>{};
    var frontier = [taskId];
    for (var depth = 0; depth < 10 && frontier.isNotEmpty; depth++) {
      final data = await _client
          .from('tasks')
          .select('id, title')
          .inFilter('parent_task_id', frontier);
      final next = <String>[];
      for (final r in data as List) {
        final id = r['id'] as String;
        if (out.containsKey(id) || id == taskId) continue; // cycle-safe
        out[id] = r['title'] as String? ?? 'Subtask';
        next.add(id);
      }
      frontier = next;
    }
    return out;
  }

  /// Assign [added] to every subtask of [mainTaskId] (skipping anyone already
  /// on that subtask) and remove [removed] from the subtasks where their
  /// assignment was inherited from [mainTaskId]. Best-effort: a failure here
  /// never undoes the main task's assignment.
  static Future<void> _cascadeToSubtasks({
    required String mainTaskId,
    required List<String> added,
    required List<String> removed,
    required String assignedBy,
  }) async {
    try {
      final subs = await _descendants(mainTaskId);
      if (subs.isEmpty) return;
      final subIds = subs.keys.toList();

      if (removed.isNotEmpty) {
        try {
          await _client
              .from('task_assignees')
              .delete()
              .inFilter('task_id', subIds)
              .inFilter('profile_id', removed)
              .eq('inherited_from_task_id', mainTaskId);
        } catch (e) {
          // Column not migrated yet → can't tell inherited from direct
          // assignments, so leave the subtasks untouched (never over-delete).
          debugPrint('cascade remove skipped: $e');
        }
      }

      if (added.isEmpty) return;
      final existing = await _client
          .from('task_assignees')
          .select('task_id, profile_id')
          .inFilter('task_id', subIds)
          .inFilter('profile_id', added);
      final have = {
        for (final r in existing as List) '${r['task_id']}|${r['profile_id']}',
      };
      final inserts = <Map<String, dynamic>>[];
      for (final sid in subIds) {
        for (final pid in added) {
          if (have.contains('$sid|$pid')) continue;
          inserts.add({
            'task_id': sid,
            'profile_id': pid,
            'is_lead': false,
            'assigned_by': assignedBy,
            'inherited_from_task_id': mainTaskId,
          });
        }
      }
      if (inserts.isEmpty) return;
      await _insertAssignees(inserts);

      // One notification per new subtask assignment (never self).
      String? mainTitle;
      try {
        final m = await _client
            .from('tasks')
            .select('title')
            .eq('id', mainTaskId)
            .maybeSingle();
        mainTitle = m?['title'] as String?;
      } catch (_) {}
      for (final row in inserts) {
        final pid = row['profile_id'] as String;
        if (pid == assignedBy) continue;
        final sid = row['task_id'] as String;
        try {
          await NotificationRepository.createNotification(
            recipientId: pid,
            type: 'task_assigned',
            title: 'New task assigned to you',
            body: _assignmentBody({'title': subs[sid]}, partOf: mainTitle),
            referenceType: 'task',
            referenceId: sid,
          );
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('cascade to subtasks failed: $e');
    }
  }

  // ── Hierarchy (parent_task_id — column already exists, no migration) ────────

  /// Set (or clear) a task's parent. [newParentId] == null converts the task
  /// into a Main Task. Writes only the existing `parent_task_id` column via the
  /// RLS client (no service role). Cycle/depth validation is done by the caller
  /// with the Stage 1 tree helpers before calling this.
  static Future<bool> moveTaskToParent({
    required String taskId,
    required String? newParentId,
    String? editedBy,
  }) async {
    if (newParentId == taskId) return false; // never its own parent
    try {
      await _client
          .from('tasks')
          .update({'parent_task_id': newParentId})
          .eq('id', taskId);
      if (editedBy != null) {
        await logTaskEdit(
          taskId,
          editedBy,
          newParentId == null
              ? 'Converted to main task'
              : 'Moved to new parent',
        );
      }
      return true;
    } on PostgrestException catch (e) {
      throw Exception('Move failed [${e.code}]: ${e.message}');
    } catch (e) {
      throw Exception('Move error: $e');
    }
  }

  /// Direct children of [taskId] (one level). Scoped by RLS like every read.
  static Future<List<TaskModel>> fetchChildren(String taskId) async {
    try {
      final data = await _client
          .from('tasks')
          .select(_taskSelect)
          .eq('parent_task_id', taskId);
      return (data as List)
          .map((m) => TaskModel.fromMap(m as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Ancestor chain for [taskId], ordered root → … → immediate parent (the task
  /// itself is NOT included). Cycle-safe and depth-capped so a corrupt chain
  /// can never loop. Used for the Montage breadcrumb.
  static Future<List<TaskModel>> fetchAncestors(String taskId) async {
    final chain = <TaskModel>[];
    final seen = <String>{taskId};
    String? current = taskId;
    try {
      for (var hops = 0; hops < 12; hops++) {
        final row = await _client
            .from('tasks')
            .select('parent_task_id')
            .eq('id', current as String)
            .maybeSingle();
        final parentId = row?['parent_task_id'] as String?;
        if (parentId == null || !seen.add(parentId)) break;
        final pData = await _client
            .from('tasks')
            .select(_taskSelect)
            .eq('id', parentId)
            .maybeSingle();
        if (pData == null) break;
        chain.insert(0, TaskModel.fromMap(pData));
        current = parentId;
      }
    } catch (_) {}
    return chain;
  }

  // ── Montage links (stored in task_attachments; category = file_type) ────────

  /// Fetch a task's link rows (id, file_name, file_url, file_type).
  static Future<List<Map<String, dynamic>>> fetchTaskLinks(
    String taskId,
  ) async {
    try {
      final data = await _client
          .from('task_attachments')
          .select('id, file_name, file_url, file_type, uploaded_by, created_at')
          .eq('task_id', taskId)
          .order('created_at');
      return (data as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  /// Add a link under [category] ('material' | 'references' | 'final').
  /// [url] is a web link or a \\server\share path; [label] is optional.
  static Future<String?> addTaskLink({
    required String taskId,
    required String category,
    required String url,
    String? label,
    required String uploadedBy,
  }) async {
    try {
      await _client.from('task_attachments').insert({
        'task_id': taskId,
        'file_url': url.trim(),
        'file_name': (label == null || label.trim().isEmpty)
            ? url.trim()
            : label.trim(),
        'file_type': category,
        'uploaded_by': uploadedBy,
        'is_client_visible': true,
      });
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }

  /// Delete one link row by id.
  static Future<bool> deleteTaskLink(String id) async {
    try {
      await _client.from('task_attachments').delete().eq('id', id);
      return true;
    } catch (_) {
      return false;
    }
  }

  // ── Montage client approval (by a global admin or the Montage manager) ──────

  /// Marks a Montage task Client Approved. The status guard allows a global
  /// admin or the task's team manager, so no service-role bypass is used. Also
  /// records the decision in task_approvals (best-effort audit).
  static Future<String?> montageClientApprove(
    String taskId, {
    required String actorId,
  }) async {
    try {
      await _client
          .from('tasks')
          .update({'status': 'client_approved'})
          .eq('id', taskId);
      // Audit record (best-effort — never blocks the approval).
      try {
        final existing = await _client
            .from('task_approvals')
            .select('id')
            .eq('task_id', taskId)
            .maybeSingle();
        final payload = {
          'client_decision': 'approved',
          'client_reviewed_by': actorId,
          'client_reviewed_at': DateTime.now().toIso8601String(),
          'updated_at': DateTime.now().toIso8601String(),
        };
        if (existing == null) {
          await _client.from('task_approvals').insert({
            'task_id': taskId,
            ...payload,
          });
        } else {
          await _client
              .from('task_approvals')
              .update(payload)
              .eq('task_id', taskId);
        }
      } catch (_) {}
      return null;
    } on PostgrestException catch (e) {
      return e.message;
    } catch (e) {
      return e.toString();
    }
  }
}
