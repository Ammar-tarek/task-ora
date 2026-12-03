// "Moved task" labels for tasks transferred between departments.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/tasks/moved_task_label.dart';

const _mkt = 'team-marketing';
const _mon = 'team-montage';

String _name(String? id) =>
    {_mkt: 'Marketing', _mon: 'Montage'}[id] ?? 'another department';

TaskModel _t({String? from, String team = _mon}) => TaskModel(
  id: 'x',
  title: 'Reel',
  createdBy: 'u',
  status: 'not_started',
  priority: 'medium',
  completionPercentage: 0,
  createdAt: '2026-12-03T10:00:00Z',
  teamId: team,
  handoffFromTeamId: from,
);

void main() {
  test('not moved → no label', () {
    expect(MovedTaskLabel.forViewer(_t(), _mkt, _name), isNull);
    expect(MovedTaskLabel.isMoved(_t()), isFalse);
  });

  test('sending department sees "Moved to <receiver>"', () {
    final t = _t(from: _mkt);
    expect(MovedTaskLabel.forViewer(t, _mkt, _name), 'Moved to Montage');
    expect(MovedTaskLabel.movedAwayFrom(t, _mkt), isTrue);
  });

  test('receiving department sees "From <sender>"', () {
    final t = _t(from: _mkt);
    expect(MovedTaskLabel.forViewer(t, _mon, _name), 'From Marketing');
    expect(MovedTaskLabel.movedAwayFrom(t, _mon), isFalse);
  });

  test('admin (no team) sees both ends', () {
    expect(
      MovedTaskLabel.forViewer(_t(from: _mkt), null, _name),
      'Marketing → Montage',
    );
  });
}
