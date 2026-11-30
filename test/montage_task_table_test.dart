// test/montage_task_table_test.dart
// Stage 2 widget tests: expand/collapse, Expand All / Collapse All, individual
// expansion at multiple levels, and orphan handling.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/tasks/montage/montage_task_table.dart';

TaskModel t(
  String id, {
  String? parent,
  String status = 'not_started',
  int completion = 0,
  String? created,
}) {
  return TaskModel(
    id: id,
    title: id,
    parentTaskId: parent,
    createdBy: 'u1',
    status: status,
    priority: 'medium',
    completionPercentage: completion,
    createdAt: created ?? '2026-01-01T00:00:00.000Z',
  );
}

Future<void> _pump(WidgetTester tester, List<TaskModel> tasks) async {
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
}

void main() {
  final sample = [
    t('Root', created: '2026-01-01T00:00:01Z'),
    t('Pre', parent: 'Root', created: '2026-01-01T00:00:02Z'),
    t('Script', parent: 'Pre', created: '2026-01-01T00:00:03Z'),
    t('Post', parent: 'Root', created: '2026-01-01T00:00:04Z'),
  ];

  testWidgets('expanded by default shows the whole tree', (tester) async {
    await _pump(tester, sample);
    // The table auto-expands on first load so nesting is visible immediately.
    expect(find.text('Root'), findsOneWidget);
    expect(find.text('Pre'), findsOneWidget);
    expect(find.text('Script'), findsOneWidget);
    expect(find.text('Post'), findsOneWidget);
  });

  testWidgets('Collapse all then only roots show', (tester) async {
    await _pump(tester, sample);
    await tester.tap(find.text('Collapse all'));
    await tester.pumpAndSettle();
    expect(find.text('Root'), findsOneWidget);
    expect(find.text('Pre'), findsNothing);
    expect(find.text('Script'), findsNothing);
  });

  testWidgets('Expand all reveals every level', (tester) async {
    await _pump(tester, sample);
    await tester.tap(find.text('Expand all'));
    await tester.pumpAndSettle();
    expect(find.text('Root'), findsOneWidget);
    expect(find.text('Pre'), findsOneWidget);
    expect(find.text('Script'), findsOneWidget); // nested 2 levels deep
    expect(find.text('Post'), findsOneWidget);
  });

  testWidgets('Collapse all hides children again', (tester) async {
    await _pump(tester, sample);
    await tester.tap(find.text('Expand all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Collapse all'));
    await tester.pumpAndSettle();
    expect(find.text('Pre'), findsNothing);
    expect(find.text('Script'), findsNothing);
  });

  testWidgets('individual chevron expands one parent only', (tester) async {
    await _pump(tester, sample);
    await tester.tap(find.text('Collapse all')); // start from collapsed
    await tester.pumpAndSettle();
    // Chevrons now: [0]=status group header, [1]=Root. Tap Root's chevron.
    await tester.tap(find.byIcon(Icons.chevron_right).at(1));
    await tester.pumpAndSettle();
    expect(find.text('Pre'), findsOneWidget); // root's children shown
    expect(find.text('Post'), findsOneWidget);
    expect(find.text('Script'), findsNothing); // 'Pre' still collapsed
  });

  testWidgets('nested individual expansion works at multiple levels',
      (tester) async {
    await _pump(tester, sample);
    await tester.tap(find.text('Collapse all')); // start from collapsed
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.chevron_right).at(1)); // open Root
    await tester.pumpAndSettle();
    // Chevrons now: [0]=group header, [1]=Root(open), [2]=Pre(closed).
    await tester.tap(find.byIcon(Icons.chevron_right).at(2));
    await tester.pumpAndSettle();
    expect(find.text('Script'), findsOneWidget);
  });

  testWidgets('status group header shows and collapses its tasks',
      (tester) async {
    await _pump(tester, sample); // all sample tasks are status not_started
    expect(find.text('TO DO'), findsOneWidget); // section header
    expect(find.text('Root'), findsOneWidget);
    await tester.tap(find.text('TO DO')); // collapse the whole group
    await tester.pumpAndSettle();
    expect(find.text('Root'), findsNothing);
  });

  testWidgets('orphan (missing parent) renders as a root', (tester) async {
    await _pump(tester, [t('Lonely', parent: 'ghost')]);
    expect(find.text('Lonely'), findsOneWidget);
  });

  testWidgets('empty list shows empty state', (tester) async {
    await _pump(tester, const []);
    expect(find.text('No tasks yet'), findsOneWidget);
  });
}
