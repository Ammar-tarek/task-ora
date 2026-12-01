// Pure task-summary bucket logic for the Team performance hub.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/team/team_performance_repository.dart';

const _emp = 'emp-1';

TaskModel _task(String status, {String? response, String? reason}) => TaskModel(
      id: '$status-${response ?? "legacy"}',
      title: 'T',
      createdBy: 'mgr',
      status: status,
      priority: 'medium',
      completionPercentage: 0,
      createdAt: '2026-10-01T00:00:00Z',
      assignees: [
        TaskAssignee(
          profileId: _emp,
          fullName: 'Emp',
          isLead: true,
          response: response,
          responseReason: reason,
        ),
      ],
    );

void main() {
  group('EmployeeTaskSummary (single bucket, no double count)', () {
    test('buckets map to the right counts', () {
      final tasks = [
        _task('not_started', response: 'pending'),       // awaiting acceptance
        _task('in_progress', response: 'accepted'),       // in progress
        _task('employee_done', response: 'accepted'),     // awaiting review
        _task('completed', response: 'accepted'),         // completed
        _task('client_approved', response: null),         // completed (legacy)
        _task('changes_requested', response: 'accepted'), // changes requested
        _task('not_started', response: 'rejected', reason: 'busy'), // assignment rejected
      ];
      final rows = TeamPerformanceRepository.rowsFor(tasks, _emp);
      final s = TeamPerformanceRepository.summarize(rows);

      expect(s.assigned, 7);
      expect(s.awaitingAcceptance, 1);
      expect(s.inProgress, 1);
      expect(s.awaitingReview, 1);
      expect(s.completed, 2);
      expect(s.changesRequested, 1);
      expect(s.assignmentRejected, 1);
    });

    test('pending acceptance wins over status (not counted as in_progress)', () {
      final rows = TeamPerformanceRepository.rowsFor(
        [_task('in_progress', response: 'pending')],
        _emp,
      );
      final s = TeamPerformanceRepository.summarize(rows);
      expect(s.awaitingAcceptance, 1);
      expect(s.inProgress, 0);
    });

    test('assignment rejection is distinct from management changes-requested', () {
      final rows = TeamPerformanceRepository.rowsFor(
        [_task('not_started', response: 'rejected', reason: 'no')],
        _emp,
      );
      final s = TeamPerformanceRepository.summarize(rows);
      expect(s.assignmentRejected, 1);
      expect(s.changesRequested, 0);
    });
  });

  group('Month filter (same anchor as the task board)', () {
    TaskModel dated(String id, {String? due, String created = '2026-10-01T00:00:00Z'}) =>
        TaskModel(
          id: id,
          title: id,
          createdBy: 'mgr',
          status: 'in_progress',
          priority: 'medium',
          completionPercentage: 0,
          createdAt: created,
          dueDate: due,
          assignees: const [
            TaskAssignee(profileId: _emp, fullName: 'Emp', isLead: true, response: 'accepted'),
          ],
        );

    final rows = TeamPerformanceRepository.rowsFor([
      dated('nov-due', due: '2026-11-15T10:00:00Z'),
      dated('oct-created-no-due', created: '2026-10-20T10:00:00Z'),
      // 23:30 UTC on Oct 31 is already Nov 1 in Cairo → November.
      dated('boundary', due: '2026-10-31T23:30:00Z'),
      // Due date wins over created date.
      dated('created-oct-due-dec', created: '2026-10-05T10:00:00Z', due: '2026-12-02T10:00:00Z'),
    ], _emp);

    test('filters by due month, falling back to created month', () {
      ids(DateTime m) =>
          TeamPerformanceRepository.rowsInMonth(rows, m).map((r) => r.task.id).toSet();
      expect(ids(DateTime(2026, 11)), {'nov-due', 'boundary'});
      expect(ids(DateTime(2026, 10)), {'oct-created-no-due'});
      expect(ids(DateTime(2026, 12)), {'created-oct-due-dec'});
      expect(ids(DateTime(2026, 9)), isEmpty);
    });

    test('null month = all time; summary counts only the month', () {
      expect(TeamPerformanceRepository.rowsInMonth(rows, null).length, 4);
      final s = TeamPerformanceRepository.summarize(
          TeamPerformanceRepository.rowsInMonth(rows, DateTime(2026, 11)));
      expect(s.assigned, 2);
      expect(s.inProgress, 2);
    });

    test('rejections filter by the month they happened (Cairo time)', () {
      const rej = [
        AssignmentRejection(taskTitle: 'a', reason: '', at: '2026-11-30T15:42:00Z'),
        AssignmentRejection(taskTitle: 'b', reason: '', at: '2026-10-31T23:30:00Z'), // Nov 1 Cairo
        AssignmentRejection(taskTitle: 'c', reason: '', at: '2026-10-10T09:00:00Z'),
        AssignmentRejection(taskTitle: 'd', reason: '', at: 'garbage'),
      ];
      titles(DateTime? m) => TeamPerformanceRepository.rejectionsInMonth(rej, m)
          .map((r) => r.taskTitle)
          .toList();
      expect(titles(DateTime(2026, 11)), ['a', 'b']);
      expect(titles(DateTime(2026, 10)), ['c']);
      expect(titles(null).length, 4);
    });
  });
}
