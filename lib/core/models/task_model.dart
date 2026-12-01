// lib/core/models/task_model.dart
// Matches public.tasks table + joined assignees, comments, edit logs.

import '../utils/app_time.dart';

class TaskModel {
  final String id;
  final String title;
  final String? description;
  final String? clientId;
  final String? clientName;
  final String? teamId;
  final String? handoffToTeamId; // pending handoff → target dept manager
  final String? handoffFromTeamId; // source dept
  final String? parentTaskId;
  final String createdBy;
  final String
  status; // 'not_started' | 'in_progress' | 'employee_done' | 'client_approved' | 'client_rejected' | 'completed' | 'on_hold'
  /// Montage-only reel payment status: 'paid' | 'not_paid' | 'done'. Null for
  /// non-Montage tasks and legacy rows. Distinct from [status] (completion).
  final String? paymentStatus;
  final String priority; // 'low' | 'medium' | 'high' | 'critical'
  final String? dueDate;
  // Montage hierarchy columns (migration applied). Null for non-Montage / legacy.
  final String? startDate; // ClickUp start date (timestamptz ISO string)
  final int? timeEstimateMinutes; // estimate in whole minutes
  final int? sortOrder; // manual sibling order; null → order by created_at
  /// When work first started (tasks.started_at, server-stamped on the first
  /// move out of not_started). Null = never started, or the column is not yet
  /// migrated. Drives the Montage calendar task bars.
  final String? startedAt;
  final double? cost;
  final int completionPercentage;
  final String? boardId;
  final String? boardColumnId;
  final String createdAt;
  final bool isArchived;
  final String? archivedAt;
  final String? archivedBy;
  final bool hiddenFromClient;
  final List<TaskAssignee> assignees;
  final List<TaskComment> comments;
  final List<TaskEditLog> editLogs;

  const TaskModel({
    required this.id,
    required this.title,
    this.description,
    this.clientId,
    this.clientName,
    this.teamId,
    this.handoffToTeamId,
    this.handoffFromTeamId,
    this.parentTaskId,
    required this.createdBy,
    required this.status,
    this.paymentStatus,
    required this.priority,
    this.dueDate,
    this.startDate,
    this.timeEstimateMinutes,
    this.sortOrder,
    this.startedAt,
    this.cost,
    required this.completionPercentage,
    this.boardId,
    this.boardColumnId,
    required this.createdAt,
    this.isArchived = false,
    this.archivedAt,
    this.archivedBy,
    this.hiddenFromClient = false,
    this.assignees = const [],
    this.comments = const [],
    this.editLogs = const [],
  });

  factory TaskModel.fromMap(Map<String, dynamic> m) {
    final rawAssignees = m['task_assignees'] as List<dynamic>? ?? [];
    final rawComments = m['task_comments'] as List<dynamic>? ?? [];
    final rawEditLogs = m['task_edit_logs'] as List<dynamic>? ?? [];
    return TaskModel(
      id: m['id'] as String,
      title: m['title'] as String? ?? '',
      description: m['description'] as String?,
      clientId: m['client_id'] as String?,
      clientName:
          (m['client'] as Map<String, dynamic>?)?['company_name'] as String?,
      teamId: m['team_id'] as String?,
      handoffToTeamId: m['handoff_to_team_id'] as String?,
      handoffFromTeamId: m['handoff_from_team_id'] as String?,
      parentTaskId: m['parent_task_id'] as String?,
      createdBy: m['created_by'] as String? ?? '',
      status: m['status'] as String? ?? 'not_started',
      paymentStatus: m['payment_status'] as String?,
      priority: m['priority'] as String? ?? 'medium',
      dueDate: m['due_date'] as String?,
      startDate: m['start_date'] as String?,
      timeEstimateMinutes: (m['time_estimate_minutes'] as num?)?.toInt(),
      sortOrder: (m['sort_order'] as num?)?.toInt(),
      startedAt: m['started_at'] as String?,
      cost: (m['cost'] as num?)?.toDouble(),
      completionPercentage: m['completion_percentage'] as int? ?? 0,
      boardId: m['board_id'] as String?,
      boardColumnId: m['board_column_id'] as String?,
      createdAt: m['created_at'] as String? ?? '',
      isArchived: m['is_archived'] as bool? ?? false,
      archivedAt: m['archived_at'] as String?,
      archivedBy: m['archived_by'] as String?,
      hiddenFromClient: m['hidden_from_client'] as bool? ?? false,
      assignees: rawAssignees
          .map((a) => TaskAssignee.fromMap(a as Map<String, dynamic>))
          .toList(),
      comments: rawComments
          .map((c) => TaskComment.fromMap(c as Map<String, dynamic>))
          .toList(),
      editLogs: rawEditLogs
          .map((e) => TaskEditLog.fromMap(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// Montage: human time estimate. '—' when unset. e.g. 90 → '1h 30m'.
  String get timeEstimateLabel {
    final m = timeEstimateMinutes;
    if (m == null) return '—';
    if (m < 60) return '${m}m';
    final h = m ~/ 60;
    final mm = m % 60;
    return mm == 0 ? '${h}h' : '${h}h ${mm}m';
  }

  String get statusLabel {
    switch (status) {
      case 'not_started':
        return 'To Do';
      case 'in_progress':
        return 'In Progress';
      case 'employee_done':
        return 'Pending Review';
      case 'changes_requested':
        return 'Changes Requested';
      case 'client_approved':
        return 'Client Approved';
      case 'client_rejected':
        return 'Client Rejected';
      case 'completed':
        return 'Completed';
      case 'on_hold':
        return 'On Hold';
      default:
        return status;
    }
  }

  /// True while the task is submitted and waiting for a manager/admin review.
  bool get isPendingReview => status == 'employee_done';

  /// True when a reviewer sent the task back to the employee for changes.
  bool get needsChanges => status == 'changes_requested';

  /// Montage reel payment selector label. '—' when unset. Payment is only
  /// Paid / Not Paid — it is NOT task completion ('done' is a task status).
  String get paymentStatusLabel {
    switch (paymentStatus) {
      case 'paid':
        return 'Paid';
      case 'not_paid':
        return 'Not Paid';
      default:
        return '—';
    }
  }

  /// The Montage payment options, in display order: (value, label).
  static const List<(String, String)> montagePaymentOptions = [
    ('paid', 'Paid'),
    ('not_paid', 'Not Paid'),
  ];

  String get priorityLabel {
    switch (priority) {
      case 'low':
        return 'Low';
      case 'medium':
        return 'Medium';
      case 'high':
        return 'High';
      case 'critical':
        return 'Critical';
      default:
        return priority;
    }
  }

  String get dueDateDisplay {
    if (dueDate == null) return '—';
    try {
      final dt = AppTime.cairo(DateTime.parse(dueDate!));
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      return '${months[dt.month - 1]} ${dt.day}, ${AppTime.hm(dt)}';
    } catch (_) {
      return dueDate!;
    }
  }

  /// First day of the month this task belongs to in the monthly workspace.
  /// Prefers the explicit due date; falls back to the creation date so legacy
  /// tasks with no due date still land in a month. Returns null only when the
  /// task has no usable date at all (handled safely by callers — never crashes).
  /// This is a pure read of existing fields: it never mutates task data.
  DateTime? get monthAnchor {
    final raw = (dueDate != null && dueDate!.trim().isNotEmpty)
        ? dueDate!
        : createdAt;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    // Both due_date and created_at are UTC instants; shift to Egypt time so the
    // month bucket matches the date the user sees.
    final local = AppTime.cairo(parsed);
    return DateTime(local.year, local.month);
  }

  /// Display name of the current assignee, IGNORING rejected rows (a rejected
  /// assignee is kept in the data only to flag the task red). So a task whose
  /// only assignee rejected it reads as unassigned ('—').
  String get leadAssigneeName {
    final active = assignees.where((a) => a.response != 'rejected');
    return active.isEmpty ? '—' : active.first.fullName;
  }

  /// Who assigned this task to the viewer. Employees see only their own
  /// assignee row, so first() is theirs. '—' when unknown.
  String get assignedByName =>
      assignees.isEmpty ? '—' : (assignees.first.assignerName ?? '—');

  /// A task an employee REJECTED that is now awaiting reassignment: it has a
  /// rejected assignee and no active (pending/accepted/legacy) one. Shown RED
  /// to managers/admins until it is reassigned to someone else.
  bool get needsReassignment =>
      assignees.any((a) => a.response == 'rejected') &&
      !assignees.any((a) => a.response != 'rejected');

  /// This profile's assignment row, or null if they are not an assignee.
  TaskAssignee? assigneeFor(String profileId) {
    for (final a in assignees) {
      if (a.profileId == profileId) return a;
    }
    return null;
  }

  /// True when [profileId] is an assignee of this task AND their assignment
  /// response is still pending (awaiting Accept/Reject). A null/accepted/
  /// rejected response is NOT pending. Lets a task awaiting the current user's
  /// response stay visible regardless of its due-date month.
  bool isPendingAssignmentFor(String? profileId) {
    if (profileId == null) return false;
    final a = assigneeFor(profileId);
    return a != null && a.isPendingResponse;
  }

  TaskModel copyWith({
    String? status,
    String? paymentStatus,
    int? completionPercentage,
    bool? hiddenFromClient,
    List<TaskComment>? comments,
    List<TaskEditLog>? editLogs,
  }) {
    return TaskModel(
      id: id,
      title: title,
      description: description,
      clientId: clientId,
      clientName: clientName,
      teamId: teamId,
      handoffToTeamId: handoffToTeamId,
      handoffFromTeamId: handoffFromTeamId,
      parentTaskId: parentTaskId,
      createdBy: createdBy,
      status: status ?? this.status,
      paymentStatus: paymentStatus ?? this.paymentStatus,
      priority: priority,
      dueDate: dueDate,
      startDate: startDate,
      timeEstimateMinutes: timeEstimateMinutes,
      sortOrder: sortOrder,
      startedAt: startedAt,
      cost: cost,
      completionPercentage: completionPercentage ?? this.completionPercentage,
      boardId: boardId,
      boardColumnId: boardColumnId,
      createdAt: createdAt,
      isArchived: isArchived,
      archivedAt: archivedAt,
      archivedBy: archivedBy,
      hiddenFromClient: hiddenFromClient ?? this.hiddenFromClient,
      assignees: assignees,
      comments: comments ?? this.comments,
      editLogs: editLogs ?? this.editLogs,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────

class TaskAssignee {
  final String profileId;
  final String fullName;
  final bool isLead;

  /// Assignment response: 'pending' | 'accepted' | 'rejected'. Null = legacy
  /// row (treated as accepted). Distinct from the task's review status.
  final String? response;
  final String? respondedAt;
  final String? responseReason;

  /// When this assignee submitted THEIR part for review (task_assignees
  /// .submitted_at). Null = not yet submitted. The task only reaches review
  /// once every active assignee has this set.
  final String? submittedAt;

  /// When this employee was assigned (task_assignees.assigned_at).
  final String? assignedAt;

  /// This employee's LAST submit time (task_assignees.finished_at). Unlike
  /// [submittedAt] it survives the approve / changes-requested reset.
  final String? finishedAt;

  /// Name of whoever assigned this row (task_assignees.assigned_by → profile).
  final String? assignerName;

  const TaskAssignee({
    required this.profileId,
    required this.fullName,
    required this.isLead,
    this.response,
    this.respondedAt,
    this.responseReason,
    this.submittedAt,
    this.assignedAt,
    this.finishedAt,
    this.assignerName,
  });

  /// True when this assignee has not yet accepted/rejected (and is not legacy).
  bool get isPendingResponse => response == 'pending';
  bool get hasRejectedAssignment => response == 'rejected';

  /// True when this assignee already submitted their part for review.
  bool get hasSubmitted => submittedAt != null;

  factory TaskAssignee.fromMap(Map<String, dynamic> m) {
    final profile = m['profile'] as Map<String, dynamic>?;
    final assigner = m['assigner'] as Map<String, dynamic>?;
    return TaskAssignee(
      profileId: m['profile_id'] as String? ?? '',
      fullName: profile?['full_name'] as String? ?? 'Unknown',
      isLead: m['is_lead'] as bool? ?? false,
      response: m['response'] as String?,
      respondedAt: m['responded_at'] as String?,
      responseReason: m['response_reason'] as String?,
      submittedAt: m['submitted_at'] as String?,
      assignedAt: m['assigned_at'] as String?,
      finishedAt: m['finished_at'] as String?,
      assignerName: assigner?['full_name'] as String?,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────

class TaskComment {
  final String id;
  final String content;
  final bool isInternal;
  final String createdAt;
  final String authorName;

  const TaskComment({
    required this.id,
    required this.content,
    required this.isInternal,
    required this.createdAt,
    required this.authorName,
  });

  factory TaskComment.fromMap(Map<String, dynamic> m) {
    final author = m['author'] as Map<String, dynamic>?;
    return TaskComment(
      id: m['id'] as String? ?? '',
      content: m['content'] as String? ?? '',
      isInternal: m['is_internal'] as bool? ?? true,
      createdAt: m['created_at'] as String? ?? '',
      authorName: author?['full_name'] as String? ?? 'Unknown',
    );
  }

  String get timeDisplay {
    try {
      final dt = AppTime.cairo(DateTime.parse(createdAt));
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      return '${months[dt.month - 1]} ${dt.day}, '
          '${AppTime.hm(dt)}';
    } catch (_) {
      return createdAt;
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────

class TaskEditLog {
  final String id;
  final String editorName;
  final String editedAt;
  final String? summary;

  const TaskEditLog({
    required this.id,
    required this.editorName,
    required this.editedAt,
    this.summary,
  });

  factory TaskEditLog.fromMap(Map<String, dynamic> m) {
    // Supports both legacy task_edit_logs and current task_audit_log schemas.
    final editor = (m['editor'] ?? m['actor']) as Map<String, dynamic>?;
    return TaskEditLog(
      id: m['id'] as String? ?? '',
      editorName:
          editor?['full_name'] as String? ??
          m['editor_name'] as String? ??
          'Unknown',
      editedAt: m['edited_at'] as String? ?? m['created_at'] as String? ?? '',
      summary:
          m['summary'] as String? ??
          m['notes'] as String? ??
          m['action'] as String?,
    );
  }

  String get timeDisplay {
    try {
      final dt = AppTime.cairo(DateTime.parse(editedAt));
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      return '${months[dt.month - 1]} ${dt.day}, '
          '${AppTime.hm(dt)}';
    } catch (_) {
      return editedAt;
    }
  }
}
