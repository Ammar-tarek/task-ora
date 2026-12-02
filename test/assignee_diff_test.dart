// Saving assignees as a diff (keeps accept/submit state of unchanged people).

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/utils/assignee_diff.dart';

void main() {
  test('re-saving the same list changes nothing (no reset, no re-notify)', () {
    final d = AssigneeDiff.compute({'a': true, 'b': false}, ['a', 'b']);
    expect(d.added, isEmpty);
    expect(d.removed, isEmpty);
    expect(d.leadChanged, isFalse);
    expect(d.isEmpty, isTrue);
  });

  test('adds new people and removes deselected ones only', () {
    final d = AssigneeDiff.compute({'a': true, 'b': false}, ['a', 'c']);
    expect(d.added, ['c']);
    expect(d.removed, ['b']);
    expect(d.leadChanged, isFalse);
  });

  test('first selected person becomes lead; flags a lead change', () {
    final d = AssigneeDiff.compute({'a': true, 'b': false}, ['b', 'a']);
    expect(d.added, isEmpty);
    expect(d.lead, 'b');
    expect(d.leadChanged, isTrue);
  });

  test('empty task gets everyone, first is lead', () {
    final d = AssigneeDiff.compute({}, ['x', 'y']);
    expect(d.added, ['x', 'y']);
    expect(d.lead, 'x');
    expect(d.leadChanged, isTrue);
  });

  test('clearing the list removes everyone', () {
    final d = AssigneeDiff.compute({'a': true}, []);
    expect(d.removed, ['a']);
    expect(d.lead, isNull);
    expect(d.leadChanged, isFalse);
  });

  test('duplicates and blanks in the selection are ignored', () {
    final d = AssigneeDiff.compute({}, ['x', '', 'x', 'y']);
    expect(d.added, ['x', 'y']);
  });
}
