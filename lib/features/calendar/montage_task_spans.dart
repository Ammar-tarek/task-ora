// lib/features/calendar/montage_task_spans.dart
// Montage-only calendar: each STARTED task is drawn as a bar per assigned
// employee, from the day work started ("Start work") to the day that employee
// submitted for review — or to today while the work is still open. A new task
// nobody started yet is a BLACK bar until work starts.
//
// Pure logic only (no Flutter widgets / Supabase) so it is unit-testable:
//   • MontageTaskSpan.fromTasks  → spans from TaskModel rows
//   • EmployeeColors.assign      → stable, collision-free colour per employee
//   • SpanLanes.layout           → lane placement of spans inside one week row
//
// Data comes from tasks.started_at + task_assignees.finished_at (see
// PROPOSED_montage_calendar_task_spans.sql). Until that migration is applied the
// columns are absent, startedAt is null for every task and no bars are drawn.

import 'dart:ui' show Color;

import '../../core/models/task_model.dart';
import '../../core/models/task_work_session.dart';
import '../../core/utils/app_time.dart';

/// Task statuses where the work has been handed in (review / done), so an
/// assignee without a live submitted_at uses their recorded finish time.
const Set<String> kClosedTaskStatuses = {
  'employee_done',
  'completed',
  'client_approved',
};

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime? _cairoDate(String? iso) {
  if (iso == null || iso.trim().isEmpty) return null;
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return null;
  return _dateOnly(AppTime.cairo(parsed));
}

/// One employee's work on one task, as whole calendar days (Egypt time).
class MontageTaskSpan {
  final String taskId;
  final String title;
  final String status; // task status
  final String employeeId;
  final String employeeName;
  final DateTime startDay; // inclusive, date-only
  final DateTime endDay; // inclusive, date-only (>= startDay)
  /// True while the work is still open (bar runs to today).
  final bool isOpen;

  /// Work round this bar shows (null = legacy single bar without rounds).
  final int? round;

  /// The round ended because the task was put on hold.
  final bool endedOnHold;

  /// New task nobody has started yet: drawn as a BLACK bar (start/created day
  /// → due date, or → today when there is no due date). It turns into the
  /// employee's colour the moment they press Start Work.
  final bool notStarted;

  const MontageTaskSpan({
    required this.taskId,
    required this.title,
    required this.status,
    required this.employeeId,
    required this.employeeName,
    required this.startDay,
    required this.endDay,
    required this.isOpen,
    this.round,
    this.endedOnHold = false,
    this.notStarted = false,
  });

  /// Stable id for one (task, employee, round) bar.
  String get id =>
      round == null ? '$taskId:$employeeId' : '$taskId:$employeeId:$round';

  bool coversDay(DateTime day) {
    final d = _dateOnly(day);
    return !d.isBefore(startDay) && !d.isAfter(endDay);
  }

  bool overlaps(DateTime from, DateTime to) =>
      !endDay.isBefore(_dateOnly(from)) && !startDay.isAfter(_dateOnly(to));

  /// Build every bar for [tasks]. [now] is injectable for tests.
  ///
  /// Rules:
  ///  • a never-started task (not_started, no started_at) gets a BLACK
  ///    "not started" bar per assignee (or one "Unassigned" bar), see
  ///    [notStarted];
  ///  • one bar per assignee who has not rejected the task;
  ///  • start = the later of the task start and when this employee was assigned;
  ///  • end   = this employee's live submitted_at; else, if the task is in review
  ///            or done, their recorded finished_at; else the work is open → today.
  static List<MontageTaskSpan> fromTasks(
    List<TaskModel> tasks, {
    DateTime? now,
  }) {
    final today = _dateOnly(now ?? AppTime.now());
    final out = <MontageTaskSpan>[];
    for (final t in tasks) {
      if (t.isArchived) continue;
      final taskStart = _cairoDate(t.startedAt);
      if (taskStart == null) {
        if (t.status == 'not_started') out.addAll(_notStartedBars(t, today));
        continue;
      }
      final closed = kClosedTaskStatuses.contains(t.status);
      for (final a in t.assignees) {
        if (a.response == 'rejected') continue;
        if (a.profileId.isEmpty) continue;

        final assigned = _cairoDate(a.assignedAt);
        var start = (assigned != null && assigned.isAfter(taskStart))
            ? assigned
            : taskStart;

        DateTime end;
        bool open;
        final submitted = _cairoDate(a.submittedAt);
        if (submitted != null) {
          end = submitted;
          open = false;
        } else if (closed) {
          end = _cairoDate(a.finishedAt) ?? start;
          open = false;
        } else {
          end = today;
          open = true;
        }
        if (end.isBefore(start)) {
          // Clock skew / a start after "today": never draw an inverted bar.
          if (open) {
            end = start;
          } else {
            start = end;
          }
        }
        out.add(
          MontageTaskSpan(
            taskId: t.id,
            title: t.title,
            status: t.status,
            employeeId: a.profileId,
            employeeName: a.fullName,
            startDay: start,
            endDay: end,
            isOpen: open,
          ),
        );
      }
    }
    out.sort((a, b) {
      final c = a.startDay.compareTo(b.startDay);
      return c != 0 ? c : a.title.compareTo(b.title);
    });
    return out;
  }
}

/// BLACK bars for a task nobody started yet: from its start date (or the day
/// it was created) to its due date — or to today when it has none.
List<MontageTaskSpan> _notStartedBars(TaskModel t, DateTime today) {
  final start = _cairoDate(t.startDate) ?? _cairoDate(t.createdAt) ?? today;
  final due = _cairoDate(t.dueDate);
  var end = due ?? today;
  if (end.isBefore(start)) end = start;
  final people = [
    for (final a in t.assignees)
      if (a.response != 'rejected' && a.profileId.isNotEmpty)
        (a.profileId, a.fullName),
  ];
  if (people.isEmpty) people.add(('', 'Unassigned'));
  return [
    for (final (id, name) in people)
      MontageTaskSpan(
        taskId: t.id,
        title: t.title,
        status: t.status,
        employeeId: id,
        employeeName: name,
        startDay: start,
        endDay: end,
        isOpen: due == null,
        notStarted: true,
      ),
  ];
}

/// One employee's round bars (ascending) → calendar bars. A change request
/// (admin or client) CONTINUES the same work: the next round extends the bar
/// from its original start. Only a HOLD splits it (held bar stays, resume
/// starts a new bar).
List<MontageTaskSpan> mergeContinuedRounds(List<MontageTaskSpan> bars) {
  final out = <MontageTaskSpan>[];
  for (final b in bars) {
    final prev = out.isEmpty ? null : out.last;
    if (prev == null || prev.endedOnHold) {
      out.add(b);
      continue;
    }
    out[out.length - 1] = MontageTaskSpan(
      taskId: prev.taskId,
      title: prev.title,
      status: prev.status,
      employeeId: prev.employeeId,
      employeeName: prev.employeeName,
      startDay: b.startDay.isBefore(prev.startDay) ? b.startDay : prev.startDay,
      endDay: b.endDay.isAfter(prev.endDay) ? b.endDay : prev.endDay,
      isOpen: b.isOpen,
      round: prev.round, // keeps the bar id stable
      endedOnHold: b.endedOnHold,
    );
  }
  return out;
}

/// Bars from the task's WORK ROUNDS (task_work_sessions): one bar per round per
/// active assignee, so a hold shows as a gap — e.g. day 1–2 worked, held on
/// day 3, resumed day 4 → two bars (day 1–3 and day 4 → today). Tasks with no
/// rounds in [roundsByTask] fall back to the single-bar [MontageTaskSpan
/// .fromTasks] rule.
List<MontageTaskSpan> montageSpansFromRounds(
  List<TaskModel> tasks,
  Map<String, List<TaskWorkSession>> roundsByTask, {
  DateTime? now,
}) {
  final today = _dateOnly(now ?? AppTime.now());
  final out = <MontageTaskSpan>[];
  final legacy = <TaskModel>[];
  for (final t in tasks) {
    if (t.isArchived) continue;
    final rounds = roundsByTask[t.id];
    if (rounds == null || rounds.isEmpty) {
      legacy.add(t);
      continue;
    }
    for (final a in t.assignees) {
      if (a.response == 'rejected') continue;
      if (a.profileId.isEmpty) continue;
      final assigned = _cairoDate(a.assignedAt);
      final mine = <MontageTaskSpan>[];
      final ordered = [...rounds]..sort((x, y) => x.round.compareTo(y.round));
      for (final r in ordered) {
        final roundStart = _dateOnly(AppTime.cairo(r.startedAt));
        final roundEnd = r.endedAt == null
            ? today
            : _dateOnly(AppTime.cairo(r.endedAt!));
        // An employee added later only gets bars from the day they joined —
        // EXCEPT when an admin corrected this round: the admin's start/end are
        // authoritative (e.g. task assigned on Dec 3, work really began Dec 1).
        final clip = r.editedAt == null ? assigned : null;
        if (clip != null && clip.isAfter(roundEnd)) continue;
        var start = (clip != null && clip.isAfter(roundStart))
            ? clip
            : roundStart;
        var end = roundEnd;
        if (end.isBefore(start)) end = start;
        mine.add(
          MontageTaskSpan(
            taskId: t.id,
            title: t.title,
            status: t.status,
            employeeId: a.profileId,
            employeeName: a.fullName,
            startDay: start,
            endDay: end,
            isOpen: r.isOpen,
            round: r.round,
            endedOnHold: r.endedOnHold,
          ),
        );
      }
      out.addAll(mergeContinuedRounds(mine));
    }
  }
  out.addAll(MontageTaskSpan.fromTasks(legacy, now: now));
  out.sort((a, b) {
    final c = a.startDay.compareTo(b.startDay);
    return c != 0 ? c : a.title.compareTo(b.title);
  });
  return out;
}

/// A distinct colour per employee, the same everywhere it is used.
///
/// Each id hashes to a preferred palette slot (stable across sessions and
/// devices); collisions inside the given set are resolved deterministically by
/// probing the next free slot in sorted-id order, so two employees shown
/// together never share a colour (until the palette is exhausted).
class EmployeeColors {
  EmployeeColors._();

  static const List<Color> palette = [
    Color(0xFF1E88E5), // blue
    Color(0xFFE53935), // red
    Color(0xFF43A047), // green
    Color(0xFF8E24AA), // purple
    Color(0xFFF57C00), // orange
    Color(0xFF00897B), // teal
    Color(0xFFD81B60), // pink
    Color(0xFF5E35B1), // deep purple
    Color(0xFF6D4C41), // brown
    Color(0xFF00ACC1), // cyan
    Color(0xFFC0A000), // mustard
    Color(0xFF3949AB), // indigo
    Color(0xFF7CB342), // light green
    Color(0xFF546E7A), // blue grey
    Color(0xFFF4511E), // deep orange
    Color(0xFF8D6E63), // taupe
  ];

  /// Deterministic string hash (FNV-1a, 32-bit) — independent of Dart's
  /// per-run String.hashCode.
  static int _hash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h ^= c;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  /// Preferred colour for a single employee (no collision handling).
  static Color of(String employeeId) =>
      palette[_hash(employeeId) % palette.length];

  /// Colours for a set of employees, collision-free within the set.
  static Map<String, Color> assign(Iterable<String> employeeIds) {
    final ids = employeeIds.toSet().toList()..sort();
    final used = <int>{};
    final out = <String, Color>{};
    for (final id in ids) {
      var slot = _hash(id) % palette.length;
      if (used.length < palette.length) {
        while (used.contains(slot)) {
          slot = (slot + 1) % palette.length;
        }
      }
      used.add(slot);
      out[id] = palette[slot];
    }
    return out;
  }
}

/// One bar segment inside a single week row.
class SpanPlacement<T> {
  final T item;
  final int lane; // 0 = top
  final int startCol; // 0..6 (Mon..Sun)
  final int endCol; // inclusive
  final bool continuesLeft; // bar started before this week
  final bool continuesRight; // bar continues after this week
  const SpanPlacement({
    required this.item,
    required this.lane,
    required this.startCol,
    required this.endCol,
    required this.continuesLeft,
    required this.continuesRight,
  });
}

/// Greedy lane packing of day-spans into a 7-column week row.
class SpanLanes {
  SpanLanes._();

  /// Places every span that overlaps the week starting at [weekStart] (a
  /// Monday). Longer / earlier spans take the upper lanes so bars stay stable.
  static List<SpanPlacement<T>> layout<T>({
    required DateTime weekStart,
    required List<T> items,
    required DateTime Function(T) startOf,
    required DateTime Function(T) endOf,
  }) {
    final ws = _dateOnly(weekStart);
    final we = ws.add(const Duration(days: 6));
    final inWeek =
        items.where((i) {
          final s = _dateOnly(startOf(i));
          final e = _dateOnly(endOf(i));
          return !e.isBefore(ws) && !s.isAfter(we);
        }).toList()..sort((a, b) {
          final c = _dateOnly(startOf(a)).compareTo(_dateOnly(startOf(b)));
          if (c != 0) return c;
          // Longer first on the same start day.
          return _dateOnly(endOf(b)).compareTo(_dateOnly(endOf(a)));
        });

    // laneEnds[lane] = last occupied column in that lane.
    final laneEnds = <int>[];
    final out = <SpanPlacement<T>>[];
    for (final i in inWeek) {
      final s = _dateOnly(startOf(i));
      final e = _dateOnly(endOf(i));
      final startCol = s.isBefore(ws) ? 0 : s.difference(ws).inDays;
      final endCol = e.isAfter(we) ? 6 : e.difference(ws).inDays;
      var lane = laneEnds.indexWhere((last) => last < startCol);
      if (lane == -1) {
        lane = laneEnds.length;
        laneEnds.add(endCol);
      } else {
        laneEnds[lane] = endCol;
      }
      out.add(
        SpanPlacement(
          item: i,
          lane: lane,
          startCol: startCol,
          endCol: endCol,
          continuesLeft: s.isBefore(ws),
          continuesRight: e.isAfter(we),
        ),
      );
    }
    return out;
  }
}
