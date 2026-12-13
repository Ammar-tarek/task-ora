// WORK TIME panel: live stopwatch ticks while working, stops when held.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_work_session.dart';
import 'package:task_ora/features/tasks/work_time_panel.dart';

Widget _wrap(Widget w) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: w)),
);

void main() {
  testWidgets('working → live clock ticks every second', (tester) async {
    final start = DateTime.utc(2026, 12, 3, 8);
    var now = start.add(const Duration(seconds: 5));
    await tester.pumpWidget(
      _wrap(
        WorkTimePanel(
          status: 'in_progress',
          rounds: [TaskWorkSession(round: 1, startedAt: start)],
          clock: () => now,
        ),
      ),
    );
    expect(find.text('Working now'), findsOneWidget);
    expect(find.text('0:00:05'), findsOneWidget);
    now = now.add(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 1)); // ticker rebuilds
    expect(find.text('0:00:07'), findsOneWidget);
    // Stop the ticker before the test ends.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after a change request the clock CONTINUES and Start stays '
      'the original start', (tester) async {
    final day1 = DateTime.utc(2026, 12, 3, 8);
    var now = DateTime.utc(2026, 12, 4, 8, 10); // 10 min into round 2
    await tester.pumpWidget(
      _wrap(
        WorkTimePanel(
          status: 'in_progress',
          rounds: [
            TaskWorkSession(
              round: 1,
              startedAt: day1,
              endedAt: day1.add(const Duration(hours: 1)),
              endReason: 'submitted',
            ),
            TaskWorkSession(round: 2, startedAt: DateTime.utc(2026, 12, 4, 8)),
          ],
          clock: () => now,
        ),
      ),
    );
    // 1h (round 1) + 10 min (round 2), not restarted at 0.
    expect(find.text('1:10:00'), findsOneWidget);
    expect(
      find.textContaining(TaskWorkSession.formatMoment(day1)),
      findsWidgets,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on hold → shows held round + previous rounds', (tester) async {
    await tester.pumpWidget(
      _wrap(
        WorkTimePanel(
          status: 'on_hold',
          rounds: [
            TaskWorkSession(
              round: 1,
              startedAt: DateTime.utc(2026, 12, 3, 8),
              endedAt: DateTime.utc(2026, 12, 3, 9),
              endReason: 'submitted',
            ),
            TaskWorkSession(
              round: 2,
              startedAt: DateTime.utc(2026, 12, 3, 10),
              endedAt: DateTime.utc(2026, 12, 3, 10, 45),
              endReason: 'on_hold',
              endedByName: 'Ammar',
            ),
          ],
        ),
      ),
    );
    expect(find.text('On hold'), findsOneWidget);
    expect(find.text('Held'), findsOneWidget);
    expect(find.text('PREVIOUS ROUNDS'), findsOneWidget);
    expect(find.text('Submitted'), findsOneWidget);
    expect(find.textContaining('Total 1h 45m'), findsOneWidget);
  });

  testWidgets('changes requested → prompts Start Work Again', (tester) async {
    await tester.pumpWidget(
      _wrap(
        WorkTimePanel(
          status: 'changes_requested',
          rounds: [
            TaskWorkSession(
              round: 1,
              startedAt: DateTime.utc(2026, 12, 3, 8),
              endedAt: DateTime.utc(2026, 12, 3, 9),
              endReason: 'submitted',
            ),
          ],
        ),
      ),
    );
    expect(find.textContaining('Start Work Again'), findsOneWidget);
  });

  testWidgets('edit pencil only when onEditRound is given (admin)', (
    tester,
  ) async {
    final round = TaskWorkSession(
      id: 'r1',
      round: 1,
      startedAt: DateTime.utc(2026, 12, 3, 8),
      endedAt: DateTime.utc(2026, 12, 3, 9),
      endReason: 'submitted',
    );
    await tester.pumpWidget(
      _wrap(WorkTimePanel(status: 'employee_done', rounds: [round])),
    );
    expect(find.byIcon(Icons.edit_calendar_outlined), findsNothing);

    TaskWorkSession? tapped;
    await tester.pumpWidget(
      _wrap(
        WorkTimePanel(
          status: 'employee_done',
          rounds: [round],
          onEditRound: (r) => tapped = r,
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.edit_calendar_outlined));
    expect(tapped?.id, 'r1');
  });
}
