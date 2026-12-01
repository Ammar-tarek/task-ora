// Montage subtask auto-numbering ("<Parent> R<n>").

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/features/tasks/montage/subtask_numbering.dart';

void main() {
  group('SubtaskNumbering.numberOf', () {
    test('reads the trailing reel number in the forms the team uses', () {
      expect(SubtaskNumbering.numberOf('TK R5'), 5);
      expect(SubtaskNumbering.numberOf('Youssef Mahamed R 1'), 1);
      expect(SubtaskNumbering.numberOf('Mr. zainb r12'), 12);
      expect(SubtaskNumbering.numberOf('R3'), 3);
    });

    test('ignores titles without a trailing R-number', () {
      expect(SubtaskNumbering.numberOf('Dorris'), isNull);
      expect(SubtaskNumbering.numberOf('Story line'), isNull);
      expect(SubtaskNumbering.numberOf('PR8 teaser'), isNull);
      expect(SubtaskNumbering.numberOf('BAR2'), isNull);
    });
  });

  group('SubtaskNumbering.next', () {
    test('first subtask is R1', () {
      expect(SubtaskNumbering.next(const []), 1);
      expect(SubtaskNumbering.next(['Intro', 'Notes']), 1);
    });

    test('continues after the highest number, even with gaps', () {
      expect(SubtaskNumbering.next(['TK R1', 'TK R2', 'TK R5']), 6);
      expect(
        SubtaskNumbering.next(['Youssef Mahamed R 1', 'Youssef Mahamed R4']),
        5,
      );
    });
  });

  test('titles builds consecutive names from the parent title', () {
    expect(SubtaskNumbering.titles(' TK ', 6, 3), ['TK R6', 'TK R7', 'TK R8']);
    expect(SubtaskNumbering.title('Dorris', 8), 'Dorris R8');
  });
}
