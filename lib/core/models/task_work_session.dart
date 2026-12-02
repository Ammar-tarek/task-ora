// lib/core/models/task_work_session.dart
// One work round of a task: "Start work" → "Submit for review".
// Rows live in public.task_work_sessions and are written ONLY by the DB trigger
// trg_task_work_sessions (see PROPOSED_task_work_sessions.sql). A new round
// starts when work starts again after "changes requested"; earlier rounds stay
// as history.

import '../utils/app_time.dart';

class TaskWorkSession {
  final int round;
  final DateTime startedAt; // UTC
  final DateTime? endedAt; // UTC; null = still working
  final String? startedByName;
  final String? endedByName;
  final String? endReason; // 'submitted' | 'completed' | null
  final bool startIsEstimated; // backfilled from history (no exact start)

  const TaskWorkSession({
    required this.round,
    required this.startedAt,
    this.endedAt,
    this.startedByName,
    this.endedByName,
    this.endReason,
    this.startIsEstimated = false,
  });

  factory TaskWorkSession.fromMap(Map<String, dynamic> m) => TaskWorkSession(
    round: (m['round'] as num?)?.toInt() ?? 1,
    startedAt: DateTime.parse(m['started_at'] as String).toUtc(),
    endedAt: m['ended_at'] == null
        ? null
        : DateTime.parse(m['ended_at'] as String).toUtc(),
    startedByName:
        (m['starter'] as Map<String, dynamic>?)?['full_name'] as String?,
    endedByName: (m['ender'] as Map<String, dynamic>?)?['full_name'] as String?,
    endReason: m['end_reason'] as String?,
    startIsEstimated: m['start_is_estimated'] as bool? ?? false,
  );

  bool get isOpen => endedAt == null;

  /// Length of the round; an open round counts up to [nowUtc].
  Duration durationAt(DateTime nowUtc) {
    final end = endedAt ?? nowUtc;
    final d = end.difference(startedAt);
    return d.isNegative ? Duration.zero : d;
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
