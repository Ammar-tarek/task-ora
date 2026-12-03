// Task work rounds (Start work → Submit for review) — model helpers.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_work_session.dart';

void main() {
  test('fromMap reads a closed round with names', () {
    final s = TaskWorkSession.fromMap({
      'round': 2,
      'started_at': '2026-12-01T08:00:00Z',
      'ended_at': '2026-12-01T11:40:00Z',
      'end_reason': 'submitted',
      'start_is_estimated': false,
      'starter': {'full_name': 'Menna'},
      'ender': {'full_name': 'Menna'},
    });
    expect(s.round, 2);
    expect(s.isOpen, isFalse);
    expect(s.startedByName, 'Menna');
    expect(
      s.durationAt(DateTime.utc(2026, 12, 2)),
      const Duration(hours: 3, minutes: 40),
    );
  });

  test('an open round counts up to now', () {
    final s = TaskWorkSession.fromMap({
      'round': 1,
      'started_at': '2026-12-01T08:00:00Z',
      'ended_at': null,
    });
    expect(s.isOpen, isTrue);
    expect(
      s.durationAt(DateTime.utc(2026, 12, 1, 9, 15)),
      const Duration(hours: 1, minutes: 15),
    );
  });

  test('formatDuration', () {
    expect(TaskWorkSession.formatDuration(const Duration(minutes: 45)), '45m');
    expect(
      TaskWorkSession.formatDuration(const Duration(hours: 3, minutes: 40)),
      '3h 40m',
    );
    expect(TaskWorkSession.formatDuration(const Duration(hours: 2)), '2h');
    expect(
      TaskWorkSession.formatDuration(const Duration(days: 2, hours: 4)),
      '2d 4h',
    );
  });

  test('formatMoment shows Egypt time', () {
    // 08:00 UTC on Dec 1 is 10:00 in Cairo (UTC+2).
    expect(
      TaskWorkSession.formatMoment(DateTime.utc(2026, 12, 1, 8)),
      contains('Dec 1'),
    );
  });

  test('newestFirst puts the latest round on top', () {
    final rounds = [1, 3, 2]
        .map(
          (r) =>
              TaskWorkSession(round: r, startedAt: DateTime.utc(2026, 12, r)),
        )
        .toList();
    expect(TaskWorkSession.newestFirst(rounds).map((r) => r.round), [3, 2, 1]);
  });

  group('hold / resume / start-again rules', () {
    TaskWorkSession r(int n, {bool open = false, String? reason, String? by}) =>
        TaskWorkSession(
          round: n,
          startedAt: DateTime.utc(2026, 12, 3, 8),
          endedAt: open ? null : DateTime.utc(2026, 12, 3, 9),
          endReason: reason,
          endedById: by,
        );

    test('stateFor', () {
      expect(
        TaskWorkSession.stateFor('in_progress', [r(1, open: true)]),
        WorkClockState.working,
      );
      expect(
        TaskWorkSession.stateFor('on_hold', [r(1, reason: 'on_hold')]),
        WorkClockState.onHold,
      );
      expect(
        TaskWorkSession.stateFor('employee_done', [r(1, reason: 'submitted')]),
        WorkClockState.submitted,
      );
      // After changes are requested the employee must start again.
      expect(
        TaskWorkSession.stateFor('changes_requested', [
          r(1, reason: 'submitted'),
        ]),
        WorkClockState.notStarted,
      );
      expect(
        TaskWorkSession.stateFor('not_started', const []),
        WorkClockState.notStarted,
      );
    });

    test('heldByOther: admin hold blocks the employee, own hold does not', () {
      final adminHold = [r(1, reason: 'on_hold', by: 'admin-1')];
      expect(
        TaskWorkSession.heldByOther('on_hold', adminHold, 'emp-1'),
        isTrue,
      );
      final selfHold = [r(1, reason: 'on_hold', by: 'emp-1')];
      expect(
        TaskWorkSession.heldByOther('on_hold', selfHold, 'emp-1'),
        isFalse,
      );
      expect(
        TaskWorkSession.heldByOther('in_progress', adminHold, 'emp-1'),
        isFalse,
      );
      // Legacy hold with no round → employee may resume.
      expect(
        TaskWorkSession.heldByOther('on_hold', const [], 'emp-1'),
        isFalse,
      );
    });

    test('totalAt sums rounds, hold gaps excluded', () {
      // Round 1: 8:00–9:00 (held). Round 2 resumed at 10:00, open; now 10:30.
      final rounds = [
        r(1, reason: 'on_hold', by: 'admin-1'),
        TaskWorkSession(round: 2, startedAt: DateTime.utc(2026, 12, 3, 10)),
      ];
      expect(
        TaskWorkSession.totalAt(rounds, DateTime.utc(2026, 12, 3, 10, 30)),
        const Duration(hours: 1, minutes: 30),
      );
    });

    test('formatClock', () {
      expect(
        TaskWorkSession.formatClock(const Duration(minutes: 4, seconds: 9)),
        '0:04:09',
      );
      expect(
        TaskWorkSession.formatClock(
          const Duration(days: 2, hours: 3, minutes: 5),
        ),
        '2d 3:05:00',
      );
    });
  });
}
