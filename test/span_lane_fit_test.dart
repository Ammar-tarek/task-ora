// Month grid: how many task-bar lanes fit a row, and "+N more" never silent.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/features/calendar/calendar_screen.dart';

void main() {
  // Same geometry as the calendar: bars start 32 px down, 15 px per lane.
  SpanLaneFit fit(int lanes, double rowHeight) => SpanLaneFit.compute(
    totalLanes: lanes,
    rowHeight: rowHeight,
    top: 32,
    laneHeight: 15,
  );

  test('everything fits → all bars, no "+N more"', () {
    final f = fit(2, 80);
    expect(f.visibleLanes, 2);
    expect(f.hasHidden, isFalse);
  });

  test('screenshot case: room for 2, 4 bars → 1 bar + "+N more" slot', () {
    // 70 px row: (70 − 32 − 2) / 15 = 2 slots.
    final f = fit(4, 70);
    expect(f.hasHidden, isTrue);
    expect(f.visibleLanes, 1);
    expect(f.reservedLanes, 2); // nothing drawn outside the row
  });

  test('tiny row → only the "+N more" indicator', () {
    final f = fit(3, 50);
    expect(f.visibleLanes, 0);
    expect(f.hasHidden, isTrue);
  });

  test('no bars → nothing reserved', () {
    expect(fit(0, 100).reservedLanes, 0);
  });

  test('show-all (unbounded height) → every bar', () {
    final f = fit(9, double.infinity);
    expect(f.visibleLanes, 9);
    expect(f.hasHidden, isFalse);
  });
}
