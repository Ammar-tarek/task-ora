// Montage calendar task bars: span rules, employee colours, lane packing.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/calendar/montage_task_spans.dart';

TaskAssignee _a(
  String id, {
  String? response = 'accepted',
  String? assigned,
  String? submitted,
  String? finished,
}) => TaskAssignee(
  profileId: id,
  fullName: 'Emp $id',
  isLead: true,
  response: response,
  assignedAt: assigned,
  submittedAt: submitted,
  finishedAt: finished,
);

TaskModel _t(
  String id, {
  required String status,
  String? started,
  List<TaskAssignee> assignees = const [],
}) => TaskModel(
  id: id,
  title: id,
  createdBy: 'mgr',
  status: status,
  priority: 'medium',
  completionPercentage: 0,
  createdAt: '2026-11-01T08:00:00Z',
  startedAt: started,
  assignees: assignees,
);

// "Today" for the tests: Dec 1 2026, noon Cairo.
final _now = DateTime(2026, 12, 1, 12);

void main() {
  group('MontageTaskSpan.fromTasks', () {
    test('never-started task has no bar', () {
      final spans = MontageTaskSpan.fromTasks([
        _t('a', status: 'not_started', assignees: [_a('e1')]),
      ], now: _now);
      expect(spans, isEmpty);
    });

    test('in progress, not submitted → open bar from start to today', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'in_progress',
          started: '2026-11-25T09:00:00Z',
          assignees: [_a('e1')],
        ),
      ], now: _now).single;
      expect(s.startDay, DateTime(2026, 11, 25));
      expect(s.endDay, DateTime(2026, 12, 1));
      expect(s.isOpen, isTrue);
    });

    test('submitted → closed bar ends on the submit day', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'employee_done',
          started: '2026-11-20T09:00:00Z',
          assignees: [
            _a(
              'e1',
              submitted: '2026-11-23T15:00:00Z',
              finished: '2026-11-23T15:00:00Z',
            ),
          ],
        ),
      ], now: _now).single;
      expect(s.startDay, DateTime(2026, 11, 20));
      expect(s.endDay, DateTime(2026, 11, 23));
      expect(s.isOpen, isFalse);
    });

    test('approved (submitted_at reset) → ends on recorded finished_at', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'completed',
          started: '2026-11-10T09:00:00Z',
          assignees: [_a('e1', finished: '2026-11-12T10:00:00Z')],
        ),
      ], now: _now).single;
      expect(s.endDay, DateTime(2026, 11, 12));
      expect(s.isOpen, isFalse);
    });

    test('changes requested → work reopened → open to today', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'changes_requested',
          started: '2026-11-10T09:00:00Z',
          assignees: [_a('e1', finished: '2026-11-12T10:00:00Z')],
        ),
      ], now: _now).single;
      expect(s.endDay, DateTime(2026, 12, 1));
      expect(s.isOpen, isTrue);
    });

    test('one bar per active employee; rejected / pending get none', () {
      final spans = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'in_progress',
          started: '2026-11-25T09:00:00Z',
          assignees: [
            _a('e1', submitted: '2026-11-27T09:00:00Z'),
            _a('e2'),
            _a('e3', response: 'rejected'),
            _a('e4', response: 'pending'),
            _a('e5', response: null), // legacy row = accepted
          ],
        ),
      ], now: _now);
      expect(spans.map((s) => s.employeeId).toSet(), {'e1', 'e2', 'e5'});
      final e1 = spans.firstWhere((s) => s.employeeId == 'e1');
      expect(e1.endDay, DateTime(2026, 11, 27));
      expect(e1.isOpen, isFalse);
      expect(spans.firstWhere((s) => s.employeeId == 'e2').isOpen, isTrue);
    });

    test('late assignee starts on their assignment day', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'in_progress',
          started: '2026-11-20T09:00:00Z',
          assignees: [_a('e1', assigned: '2026-11-26T09:00:00Z')],
        ),
      ], now: _now).single;
      expect(s.startDay, DateTime(2026, 11, 26));
    });

    test('days are Cairo dates (23:30 UTC rolls to the next day)', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'employee_done',
          started: '2026-11-24T23:30:00Z',
          assignees: [_a('e1', submitted: '2026-11-25T23:30:00Z')],
        ),
      ], now: _now).single;
      expect(s.startDay, DateTime(2026, 11, 25));
      expect(s.endDay, DateTime(2026, 11, 26));
    });
  });

  group('EmployeeColors', () {
    test('stable for the same id', () {
      expect(EmployeeColors.of('abc'), EmployeeColors.of('abc'));
    });

    test('distinct within a set and independent of input order', () {
      final ids = List.generate(12, (i) => 'emp-$i');
      final a = EmployeeColors.assign(ids);
      final b = EmployeeColors.assign(ids.reversed);
      expect(a.values.toSet().length, ids.length);
      expect(a, b);
    });
  });

  group('SpanLanes.layout', () {
    // Week of Mon Nov 23 – Sun Nov 29 2026.
    final ws = DateTime(2026, 11, 23);
    List<SpanPlacement<(DateTime, DateTime)>> lay(
      List<(DateTime, DateTime)> items,
    ) => SpanLanes.layout<(DateTime, DateTime)>(
      weekStart: ws,
      items: items,
      startOf: (i) => i.$1,
      endOf: (i) => i.$2,
    );

    test('non-overlapping bars share a lane; overlapping ones stack', () {
      final p = lay([
        (DateTime(2026, 11, 23), DateTime(2026, 11, 24)), // Mon–Tue
        (DateTime(2026, 11, 26), DateTime(2026, 11, 27)), // Thu–Fri
        (DateTime(2026, 11, 24), DateTime(2026, 11, 26)), // Tue–Thu
      ]);
      final lanes = {for (final x in p) x.startCol: x.lane};
      expect(lanes[0], 0); // Mon–Tue
      expect(lanes[1], 1); // Tue–Thu overlaps → lane 1
      expect(lanes[3], 0); // Thu–Fri fits back in lane 0
    });

    test('bars crossing week edges clip to the row and flag continuation', () {
      final p = lay([(DateTime(2026, 11, 20), DateTime(2026, 12, 2))]).single;
      expect(p.startCol, 0);
      expect(p.endCol, 6);
      expect(p.continuesLeft, isTrue);
      expect(p.continuesRight, isTrue);
    });

    test('bars outside the week are ignored', () {
      expect(lay([(DateTime(2026, 11, 1), DateTime(2026, 11, 22))]), isEmpty);
    });
  });
}
