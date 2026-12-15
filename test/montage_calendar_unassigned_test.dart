import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/features/calendar/calendar_screen.dart';

CalEvent _e(String id, String employeeId) => CalEvent(
  id: id,
  title: id,
  start: DateTime(2026, 12, 1),
  end: DateTime(2026, 12, 2),
  color: Colors.black,
  employeeId: employeeId,
);

void main() {
  final events = [_e('a', 'e1'), _e('b', ''), _e('c', 'e2')];
  List<String> ids(List<CalEvent> l) => l.map((e) => e.id).toList();

  test('everything shows by default', () {
    expect(ids(montageVisibleEvents(events)), ['a', 'b', 'c']);
  });

  test('hide unassigned removes only tasks with nobody assigned', () {
    expect(ids(montageVisibleEvents(events, hideUnassigned: true)), ['a', 'c']);
  });

  test('works together with the employee filter', () {
    expect(
      ids(montageVisibleEvents(events, employeeId: 'e2', hideUnassigned: true)),
      ['c'],
    );
    expect(ids(montageVisibleEvents(events, employeeId: '')), ['b']);
  });
}
