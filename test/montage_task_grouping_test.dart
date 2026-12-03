// Montage table "Group by" (classification / employee) and "Sort by".

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/tasks/montage/montage_task_grouping.dart';
import 'package:task_ora/features/tasks/montage/montage_task_table.dart';
import 'package:task_ora/features/tasks/montage/task_tree.dart';

TaskAssignee _a(String id, String name, {String? response}) => TaskAssignee(
  profileId: id,
  fullName: name,
  isLead: false,
  response: response,
);

TaskModel _t(
  String id, {
  String? parent,
  String status = 'not_started',
  String priority = 'medium',
  String? due,
  String created = '2026-12-01T00:00:00Z',
  List<TaskAssignee> who = const [],
  String? movedFrom,
}) => TaskModel(
  id: id,
  title: id,
  parentTaskId: parent,
  createdBy: 'u',
  status: status,
  priority: priority,
  dueDate: due,
  completionPercentage: 0,
  createdAt: created,
  assignees: who,
  handoffFromTeamId: movedFrom,
);

List<String> _ids(MontageTaskGroup g) => g.nodes.map((n) => n.id).toList();

void main() {
  final mahmoud = _a('p1', 'Mahmoud');
  final sara = _a('p2', 'Sara');

  final tasks = [
    _t(
      'A',
      who: [mahmoud],
      status: 'in_progress',
      priority: 'low',
      due: '2026-12-20',
      created: '2026-12-01T00:00:00Z',
    ),
    _t(
      'B',
      who: [sara, mahmoud],
      priority: 'critical',
      due: '2026-12-05',
      created: '2026-12-02T00:00:00Z',
    ),
    _t('C', created: '2026-12-03T00:00:00Z'), // nobody
    _t('D', movedFrom: 'mkt', created: '2026-12-04T00:00:00Z'),
    // Main task with no assignee, but its subtask belongs to Sara.
    _t('E', created: '2026-12-05T00:00:00Z'),
    _t('E1', parent: 'E', who: [sara]),
    // Rejected assignment does not count.
    _t(
      'F',
      who: [_a('p3', 'Omar', response: 'rejected')],
      created: '2026-12-06T00:00:00Z',
    ),
  ];
  final forest = buildTaskForest(tasks);
  bool moved(TaskModel t) => (t.handoffFromTeamId ?? '').isNotEmpty;

  test('classification: moved first, then status order', () {
    final g = groupMontageRoots(
      forest,
      groupBy: MontageGroupBy.classification,
      sortBy: MontageSortBy.manual,
      isMoved: moved,
    );
    expect(g.map((x) => x.key), ['__moved__', 'not_started', 'in_progress']);
    expect(_ids(g[0]), ['D']);
    expect(_ids(g[1]), ['B', 'C', 'E', 'F']);
  });

  test('employee: one section per person (A–Z), shared task in both, '
      'subtask people count, rejected ignored, Unassigned last', () {
    final g = groupMontageRoots(
      forest,
      groupBy: MontageGroupBy.employee,
      sortBy: MontageSortBy.manual,
      isMoved: moved,
    );
    expect(g.map((x) => x.label), ['Mahmoud', 'Sara', 'Unassigned']);
    expect(_ids(g[0]), ['A', 'B']);
    expect(_ids(g[1]), ['B', 'E']);
    expect(_ids(g[2]), ['C', 'D', 'F']);
    expect(g[0].employeeId, 'p1');
  });

  test('sort by due date (no date last), priority, newest, name', () {
    List<String> order(MontageSortBy s) => _ids(
      groupMontageRoots(
        forest,
        groupBy: MontageGroupBy.employee,
        sortBy: s,
        isMoved: moved,
      ).first,
    );
    expect(order(MontageSortBy.dueDate), ['B', 'A']);
    expect(order(MontageSortBy.priority), ['B', 'A']);
    expect(order(MontageSortBy.newest), ['B', 'A']);
    expect(order(MontageSortBy.title), ['A', 'B']);

    final all = sortMontageRoots(
      forest,
      MontageSortBy.dueDate,
    ).map((n) => n.id).toList();
    expect(all.take(2), ['B', 'A']); // dated first, the rest keep order
    expect(all.skip(2), ['C', 'D', 'E', 'F']);
  });

  testWidgets('table: switch Group to Employee shows employee sections', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: MontageTaskTable(tasks: tasks, onRowTap: (_) {}),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('TO DO'), findsOneWidget);

    await tester.tap(find.text('Group: Classification'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<MontageGroupBy>, 'Employee'),
    );
    await tester.pumpAndSettle();

    expect(find.text('TO DO'), findsNothing);
    expect(find.text('MAHMOUD'), findsOneWidget);
    expect(find.text('SARA'), findsOneWidget);
    expect(find.text('UNASSIGNED'), findsOneWidget);
    expect(find.text('B'), findsNWidgets(2)); // shared task under both people
  });
}
