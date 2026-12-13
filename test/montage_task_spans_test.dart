// Montage calendar task bars: span rules, employee colours, lane packing.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/core/models/task_work_session.dart';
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
  String? due,
  String? startDate,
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
  dueDate: due,
  startDate: startDate,
  assignees: assignees,
);

// "Today" for the tests: Dec 1 2026, noon Cairo.
final _now = DateTime(2026, 12, 1, 12);

void main() {
  group('MontageTaskSpan.fromTasks', () {
    test(
      'new task (not started) → black "not started" bar created → today',
      () {
        final s = MontageTaskSpan.fromTasks([
          _t('a', status: 'not_started', assignees: [_a('e1')]),
        ], now: _now).single;
        expect(s.notStarted, isTrue);
        expect(s.employeeId, 'e1');
        expect(s.startDay, DateTime(2026, 11, 1));
        expect(s.endDay, DateTime(2026, 12, 1));
        expect(s.isOpen, isTrue);
      },
    );

    test('not-started bar runs start date → due date; unassigned gets one', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'not_started',
          startDate: '2026-12-03T08:00:00Z',
          due: '2026-12-06',
        ),
      ], now: _now).single;
      expect(s.notStarted, isTrue);
      expect(s.employeeId, '');
      expect(s.employeeName, 'Unassigned');
      expect(s.startDay, DateTime(2026, 12, 3));
      expect(s.endDay, DateTime(2026, 12, 6));
      expect(s.isOpen, isFalse);
    });

    test('once started the bar is a normal coloured work bar', () {
      final s = MontageTaskSpan.fromTasks([
        _t(
          'a',
          status: 'in_progress',
          started: '2026-11-30T09:00:00Z',
          assignees: [_a('e1')],
        ),
      ], now: _now).single;
      expect(s.notStarted, isFalse);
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

    test('one bar per active employee; rejected gets none (pending counts — '
        'Montage has no accept step)', () {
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
      expect(spans.map((s) => s.employeeId).toSet(), {'e1', 'e2', 'e4', 'e5'});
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

  group('montageSpansFromRounds (hold = gap, resume = new bar)', () {
    // Times at 08:00 UTC = 10:00 Cairo, so the Cairo day equals the UTC day.
    DateTime d(int day, [int h = 8]) => DateTime.utc(2026, 12, day, h);

    test('worked day 1-2, held day 3, resumed day 4 → two bars', () {
      final task = _t(
        'reel',
        status: 'in_progress',
        started: '2026-12-01T08:00:00Z',
        assignees: [_a('e1', assigned: '2026-12-01T07:00:00Z')],
      );
      final rounds = {
        'reel': [
          TaskWorkSession(
            round: 1,
            startedAt: d(1),
            endedAt: d(3),
            endReason: 'on_hold',
          ),
          TaskWorkSession(round: 2, startedAt: d(4)),
        ],
      };
      final spans = montageSpansFromRounds(
        [task],
        rounds,
        now: DateTime(2026, 12, 6, 12),
      );
      expect(spans.length, 2);
      final first = spans.firstWhere((s) => s.round == 1);
      final second = spans.firstWhere((s) => s.round == 2);
      expect(first.startDay, DateTime(2026, 12, 1));
      expect(first.endDay, DateTime(2026, 12, 3));
      expect(first.isOpen, isFalse);
      expect(first.endedOnHold, isTrue);
      expect(second.startDay, DateTime(2026, 12, 4));
      expect(second.endDay, DateTime(2026, 12, 6)); // running → today
      expect(second.isOpen, isTrue);
      expect(first.id, isNot(second.id)); // distinct calendar items
    });

    test('change request → Start Work Again CONTINUES the same bar '
        '(start unchanged); a later hold still splits', () {
      final task = _t(
        'reel',
        status: 'in_progress',
        started: '2026-12-01T08:00:00Z',
        assignees: [_a('e1', assigned: '2026-12-01T07:00:00Z')],
      );
      final rounds = {
        'reel': [
          // Submitted day 2 → changes requested → restarted day 4.
          TaskWorkSession(
            round: 1,
            startedAt: d(1),
            endedAt: d(2),
            endReason: 'submitted',
          ),
          TaskWorkSession(
            round: 2,
            startedAt: d(4),
            endedAt: d(5),
            endReason: 'on_hold',
          ),
          TaskWorkSession(round: 3, startedAt: d(7)),
        ],
      };
      final spans = montageSpansFromRounds(
        [task],
        rounds,
        now: DateTime(2026, 12, 8, 12),
      )..sort((a, b) => a.startDay.compareTo(b.startDay));
      expect(spans.length, 2);
      // Rounds 1+2 = one continuous bar from the ORIGINAL start.
      expect(spans[0].startDay, DateTime(2026, 12, 1));
      expect(spans[0].endDay, DateTime(2026, 12, 5));
      expect(spans[0].round, 1);
      expect(spans[0].endedOnHold, isTrue);
      // Resumed after the hold → new bar.
      expect(spans[1].startDay, DateTime(2026, 12, 7));
      expect(spans[1].isOpen, isTrue);
    });

    test('tasks without rounds fall back to the single-bar rule', () {
      final task = _t(
        'old',
        status: 'in_progress',
        started: '2026-12-02T08:00:00Z',
        assignees: [_a('e1')],
      );
      final spans = montageSpansFromRounds(
        [task],
        const {},
        now: DateTime(2026, 12, 4, 12),
      );
      expect(spans.single.round, isNull);
      expect(spans.single.startDay, DateTime(2026, 12, 2));
    });

    test('employee added later gets no bar for rounds before they joined', () {
      final task = _t(
        'reel',
        status: 'in_progress',
        started: '2026-12-01T08:00:00Z',
        assignees: [_a('late', assigned: '2026-12-05T08:00:00Z')],
      );
      final rounds = {
        'reel': [
          TaskWorkSession(round: 1, startedAt: d(1), endedAt: d(2)),
          TaskWorkSession(round: 2, startedAt: d(4)),
        ],
      };
      final spans = montageSpansFromRounds(
        [task],
        rounds,
        now: DateTime(2026, 12, 6, 12),
      );
      expect(spans.map((s) => s.round), [2]);
      expect(spans.single.startDay, DateTime(2026, 12, 5));
    });
  });

  test('admin-corrected start is not cut back to the assignment date', () {
    // Real case "test": created + assigned Dec 3, admin moved start to Dec 1.
    final task = _t(
      'test',
      status: 'on_hold',
      started: '2026-12-03T13:38:00Z',
      assignees: [_a('nadia', assigned: '2026-12-03T13:37:00Z')],
    );
    final rounds = {
      'test': [
        TaskWorkSession(
          round: 1,
          startedAt: DateTime.utc(2026, 12, 1, 13, 38),
          endedAt: DateTime.utc(2026, 12, 3, 13, 40),
          endReason: 'on_hold',
          editedAt: DateTime.utc(2026, 12, 3, 13, 40),
        ),
      ],
    };
    final span = montageSpansFromRounds(
      [task],
      rounds,
      now: DateTime(2026, 12, 3, 18),
    ).single;
    expect(span.startDay, DateTime(2026, 12, 1));
    expect(span.endDay, DateTime(2026, 12, 3));
  });
}
