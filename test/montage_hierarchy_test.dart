// test/montage_hierarchy_test.dart
// Stage 3 tests for the move/convert validation helpers (cycle + depth-6).

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/tasks/montage/task_tree.dart';

TaskModel t(String id, {String? parent, String? created}) => TaskModel(
      id: id,
      title: id,
      parentTaskId: parent,
      createdBy: 'u1',
      status: 'not_started',
      priority: 'medium',
      completionPercentage: 0,
      createdAt: created ?? '2026-01-01T00:00:00.000Z',
    );

void main() {
  group('findNode / subtreeHeight / descendantIds', () {
    final forest = buildTaskForest([
      t('root'),
      t('a', parent: 'root'),
      t('a1', parent: 'a'),
      t('b', parent: 'root'),
    ]);

    test('findNode locates nested nodes', () {
      expect(findNode(forest, 'a1')?.id, 'a1');
      expect(findNode(forest, 'nope'), isNull);
    });

    test('subtreeHeight counts levels below', () {
      expect(subtreeHeight(findNode(forest, 'root')!), 2); // root->a->a1
      expect(subtreeHeight(findNode(forest, 'a')!), 1);
      expect(subtreeHeight(findNode(forest, 'a1')!), 0); // leaf
    });

    test('descendantIds excludes self', () {
      expect(descendantIds(findNode(forest, 'root')!), {'a', 'a1', 'b'});
      expect(descendantIds(findNode(forest, 'a1')!), isEmpty);
    });
  });

  group('canMoveUnder', () {
    final forest = buildTaskForest([
      t('root'),
      t('a', parent: 'root'),
      t('a1', parent: 'a'),
      t('b', parent: 'root'),
    ]);

    test('null parent (make main task) is always allowed', () {
      expect(
        canMoveUnder(forest: forest, movedId: 'a', newParent: null),
        isTrue,
      );
    });

    test('cannot move under itself', () {
      final a = findNode(forest, 'a')!;
      expect(canMoveUnder(forest: forest, movedId: 'a', newParent: a), isFalse);
    });

    test('cannot move under its own descendant (cycle)', () {
      final a1 = findNode(forest, 'a1')!;
      expect(
        canMoveUnder(forest: forest, movedId: 'root', newParent: a1),
        isFalse,
      );
    });

    test('valid move under a sibling branch is allowed', () {
      final b = findNode(forest, 'b')!;
      expect(canMoveUnder(forest: forest, movedId: 'a', newParent: b), isTrue);
    });

    test('rejects moves that exceed the depth-6 cap', () {
      // Chain l0->l1->l2->l3->l4 (depths 0..4) plus a 2-level subtree x->x1.
      final deep = buildTaskForest([
        t('l0'),
        t('l1', parent: 'l0'),
        t('l2', parent: 'l1'),
        t('l3', parent: 'l2'),
        t('l4', parent: 'l3'),
        t('x'),
        t('x1', parent: 'x'),
      ]);
      final l4 = findNode(deep, 'l4')!; // depth 4
      // Moving leaf-only would be (4+1)+1+0 = 6 levels → allowed.
      // Moving x (height 1) → (4+1)+1+1 = 7 levels → rejected.
      expect(canMoveUnder(forest: deep, movedId: 'x', newParent: l4), isFalse);
    });

    test('allows a move that lands exactly on the 6-level cap', () {
      final deep = buildTaskForest([
        t('l0'),
        t('l1', parent: 'l0'),
        t('l2', parent: 'l1'),
        t('l3', parent: 'l2'),
        t('l4', parent: 'l3'),
        t('leaf'),
      ]);
      final l4 = findNode(deep, 'l4')!; // depth 4 → child at level 6
      expect(
        canMoveUnder(forest: deep, movedId: 'leaf', newParent: l4),
        isTrue,
      );
    });
  });
}
