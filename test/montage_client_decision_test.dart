// Montage client decision: Client Approve only after the admin approved;
// Client Request Changes at any stage that has work to send back.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/features/tasks/task_detail_sheet.dart';

void main() {
  test('Client Approve opens only after admin approval (completed)', () {
    expect(montageClientDecisionOpen('completed'), isTrue);
    for (final s in [
      'not_started',
      'in_progress',
      'employee_done',
      'changes_requested',
      'on_hold',
      'client_approved',
    ]) {
      expect(montageClientDecisionOpen(s), isFalse, reason: s);
    }
  });

  test('Client Request Changes: any stage with work to send back', () {
    for (final s in [
      'in_progress',
      'on_hold',
      'employee_done',
      'completed',
      'client_approved',
    ]) {
      expect(montageClientChangesOpen(s), isTrue, reason: s);
    }
    // Nothing to send back yet / already sent back.
    expect(montageClientChangesOpen('not_started'), isFalse);
    expect(montageClientChangesOpen('changes_requested'), isFalse);
  });

  test('client change requests are tagged in the review reason', () {
    expect(kClientChangesPrefix, startsWith('Client requested changes'));
  });
}
