// Task board admin sort: "Employee (A – Z)".

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/tasks/task_board_screen.dart';

TaskModel _t(
  String id,
  List<TaskAssignee> who, {
  String created = '2026-12-01',
}) => TaskModel(
  id: id,
  title: id,
  createdBy: 'u',
  status: 'not_started',
  priority: 'medium',
  completionPercentage: 0,
  createdAt: created,
  assignees: who,
);

TaskAssignee _a(String name, {bool lead = false, String? response}) =>
    TaskAssignee(
      profileId: name,
      fullName: name,
      isLead: lead,
      response: response,
    );

void main() {
  test('employee A–Z, lead first, rejected ignored, unassigned last', () {
    final tasks = [
      _t('none', []),
      _t('sara', [_a('Sara')]),
      _t('omarRejected', [_a('Omar', response: 'rejected')]),
      _t('leadAhmed', [_a('Zeyad'), _a('Ahmed', lead: true)]),
      _t('mahmoudOld', [_a('Mahmoud')], created: '2026-11-01'),
      _t('mahmoudNew', [_a('mahmoud')], created: '2026-12-10'),
    ]..sort(compareTasksByEmployee);
    final ids = tasks.map((t) => t.id).toList();
    expect(ids.take(4), ['leadAhmed', 'mahmoudNew', 'mahmoudOld', 'sara']);
    // Unassigned (incl. only-rejected) go last.
    expect(ids.skip(4).toSet(), {'none', 'omarRejected'});
  });
}
