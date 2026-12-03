// lib/core/models/task_work_session.dart
// One work round of a task: "Start work" → "Submit for review" (or a hold).
// Rows live in public.task_work_sessions and are written ONLY by the DB trigger
// trg_task_work_sessions. A new round starts when work starts again after
// "changes requested" or when a held task is resumed; earlier rounds stay as
// history.

import '../utils/app_time.dart';

/// Where a task stands on the work clock (drives the WORK TIME header).
enum WorkClockState { notStarted, working, onHold, submitted, completed }

class TaskWorkSession {
  final String? id; // task_work_sessions.id (needed to edit a round)
  final String? taskId;
  final int round;
  final DateTime startedAt; // UTC
  final DateTime? endedAt; // UTC; null = still working
  final String? startedById;
  final String? startedByName;
  final String? endedById;
  final String? endedByName;
  final String? endReason; // 'submitted' | 'completed' | 'on_hold' | null
  final bool startIsEstimated; // backfilled from history (no exact start)
  final DateTime? editedAt; // set when an admin corrected the times

  const TaskWorkSession({
    this.id,
    this.taskId,
    required this.round,
    required this.startedAt,
    this.endedAt,
    this.startedById,
    this.startedByName,
    this.endedById,
    this.endedByName,
    this.endReason,
    this.startIsEstimated = false,
    this.editedAt,
  });

  factory TaskWorkSession.fromMap(Map<String, dynamic> m) => TaskWorkSession(
    id: m['id'] as String?,
    taskId: m['task_id'] as String?,
    round: (m['round'] as num?)?.toInt() ?? 1,
    startedAt: DateTime.parse(m['started_at'] as String).toUtc(),
    endedAt: m['ended_at'] == null
        ? null
        : DateTime.parse(m['ended_at'] as String).toUtc(),
    startedById: m['started_by'] as String?,
    startedByName:
        (m['starter'] as Map<String, dynamic>?)?['full_name'] as String?,
    endedById: m['ended_by'] as String?,
    endedByName: (m['ender'] as Map<String, dynamic>?)?['full_name'] as String?,
    endReason: m['end_reason'] as String?,
    startIsEstimated: m['start_is_estimated'] as bool? ?? false,
    editedAt: m['edited_at'] == null
        ? null
        : DateTime.tryParse(m['edited_at'] as String)?.toUtc(),
  );

  bool get isOpen => endedAt == null;
  bool get endedOnHold => endReason == 'on_hold';

  /// Short label for how the round ended.
  String get endLabel {
    if (isOpen) return 'Working';
    switch (endReason) {
      case 'submitted':
        return 'Submitted';
      case 'completed':
        return 'Completed';
      case 'on_hold':
        return 'On hold';
      default:
        return 'Ended';
    }
  }

  /// Length of the round; an open round counts up to [nowUtc].
  Duration durationAt(DateTime nowUtc) {
    final end = endedAt ?? nowUtc;
    final d = end.difference(startedAt);
    return d.isNegative ? Duration.zero : d;
  }

  /// Total worked time across [rounds] (open rounds count up to [nowUtc]).
  static Duration totalAt(Iterable<TaskWorkSession> rounds, DateTime nowUtc) =>
      rounds.fold(Duration.zero, (sum, r) => sum + r.durationAt(nowUtc));

  /// Clock state of a task from its [status] and its rounds.
  static WorkClockState stateFor(String status, List<TaskWorkSession> rounds) {
    if (rounds.any((r) => r.isOpen)) return WorkClockState.working;
    switch (status) {
      case 'on_hold':
        return WorkClockState.onHold;
      case 'employee_done':
        return WorkClockState.submitted;
      case 'completed':
      case 'client_approved':
        return WorkClockState.completed;
      default:
        return WorkClockState
            .notStarted; // incl. changes_requested: start again
    }
  }

  /// True when the task is on hold because SOMEONE ELSE (admin/manager) held
  /// it — the employee [viewerId] must wait for them to resume. A hold the
  /// viewer set themselves (or a legacy hold with no round) is not "by other".
  static bool heldByOther(
    String status,
    List<TaskWorkSession> rounds,
    String viewerId,
  ) {
    if (status != 'on_hold') return false;
    final latest = newestFirst(rounds);
    if (latest.isEmpty || !latest.first.endedOnHold) return false;
    final by = latest.first.endedById;
    return by != null && by != viewerId;
  }

  /// "3h 40m", "45m", "2d 4h".
  static String formatDuration(Duration d) {
    final mins = d.inMinutes;
    if (mins < 60) return '${mins}m';
    final days = d.inDays;
    final hours = d.inHours % 24;
    if (days > 0) return hours == 0 ? '${days}d' : '${days}d ${hours}h';
    final m = mins % 60;
    return m == 0 ? '${d.inHours}h' : '${d.inHours}h ${m}m';
  }

  /// Live stopwatch text: "0:04:09", "12:30:00", "2d 3:05:00".
  static String formatClock(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final days = d.inDays;
    final h = d.inHours % 24;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    final hms = '$h:${two(m)}:${two(s)}';
    return days > 0 ? '${days}d $hms' : hms;
  }

  static const _months = [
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

  /// "Dec 1, 10:30" in Egypt time.
  static String formatMoment(DateTime utc) {
    final c = AppTime.cairo(utc);
    return '${_months[c.month - 1]} ${c.day}, ${AppTime.hm(c)}';
  }

  /// Rounds newest first: [0] is the current / latest round, the rest history.
  static List<TaskWorkSession> newestFirst(List<TaskWorkSession> rounds) =>
      [...rounds]..sort((a, b) => b.round.compareTo(a.round));
}
