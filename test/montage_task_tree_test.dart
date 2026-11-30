// test/montage_task_tree_test.dart
// Stage 1 tests for the Montage task-tree helpers. Pure Dart, no Flutter
// bindings needed.

import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/models/task_model.dart';
import 'package:task_ora/features/tasks/montage/task_tree.dart';

/// Minimal TaskModel builder for tests. `createdAt` is given as a simple
/// sortable ISO-ish string so sibling ordering is deterministic.
TaskModel t(
  String id, {
  String? parent,
  String status = 'not_started',
  int completion = 0,
  String? created,
  String? title,
  int? sortOrder,
}) {
  return TaskModel(
    id: id,
    title: title ?? id,
    parentTaskId: parent,
    createdBy: 'u1',
    status: status,
    priority: 'medium',
    completionPercentage: completion,
    createdAt: created ?? '2026-01-01T00:00:00.000Z',
    sortOrder: sortOrder,
  );
}

void main() {
  group('buildTaskForest', () {
    test('nests children under parents and keeps roots at depth 0', () {
      final forest = buildTaskForest([
        t('root', created: '2026-01-01T00:00:01Z'),
        t('a', parent: 'root', created: '2026-01-01T00:00:02Z'),
        t('b', parent: 'root', created: '2026-01-01T00:00:03Z'),
        t('a1', parent: 'a', created: '2026-01-01T00:00:04Z'),
      ]);

      expect(forest.length, 1);
      final rootNode = forest.single;
      expect(rootNode.depth, 0);
      expect(rootNode.children.map((c) => c.id), ['a', 'b']);
      final aNode = rootNode.children.first;
      expect(aNode.depth, 1);
      expect(aNode.children.single.id, 'a1');
      expect(aNode.children.single.depth, 2);
      expect(rootNode.descendantCount, 3);
    });

    test('orphan (missing parent) surfaces as a root, never hidden', () {
      final forest = buildTaskForest([
        t('orphan', parent: 'not-in-list'),
      ]);
      expect(forest.length, 1);
      expect(forest.single.id, 'orphan');
      expect(forest.single.depth, 0);
    });

    test('self-parent is treated as a root', () {
      final forest = buildTaskForest([t('self', parent: 'self')]);
      expect(forest.length, 1);
      expect(forest.single.id, 'self');
    });

    test('two-node cycle (a<->b) terminates and shows every task once', () {
      final forest = buildTaskForest([
        t('a', parent: 'b'),
        t('b', parent: 'a'),
      ]);
      // No infinite recursion; both tasks appear exactly once across the forest.
      final ids = <String>[];
      void collect(TaskTreeNode n) {
        ids.add(n.id);
        n.children.forEach(collect);
      }

      forest.forEach(collect);
      expect(ids.toSet(), {'a', 'b'});
      expect(ids.length, 2); // each exactly once
    });

    test('empty input returns empty forest', () {
      expect(buildTaskForest(const []), isEmpty);
    });

    test('siblings order by sort_order, nulls last then created_at', () {
      final forest = buildTaskForest([
        t('root'),
        t('b', parent: 'root', sortOrder: 2, created: '2026-01-01T00:00:01Z'),
        t('a', parent: 'root', sortOrder: 1, created: '2026-01-01T00:00:09Z'),
        t('z', parent: 'root', created: '2026-01-01T00:00:02Z'), // no sortOrder
      ]);
      // a(1), b(2) first by sort_order; z (null) last.
      expect(forest.single.children.map((c) => c.id), ['a', 'b', 'z']);
    });
  });

  group('depth cap (6 levels)', () {
    test('canNestUnder blocks creating past depth 5', () {
      expect(canNestUnder(0), isTrue);
      expect(canNestUnder(4), isTrue); // depth 4 -> child at depth 5 ok
      expect(canNestUnder(5), isFalse); // depth 5 -> child at depth 6 blocked
      expect(kMaxTaskDepth, 6);
    });
  });

  group('flattenVisible & expand helpers', () {
    final tasks = [
      t('root'),
      t('a', parent: 'root'),
      t('a1', parent: 'a'),
      t('b', parent: 'root'),
    ];

    test('collapsed shows only roots', () {
      final forest = buildTaskForest(tasks);
      final rows = flattenVisible(forest, <String>{});
      expect(rows.map((r) => r.id), ['root']);
    });

    test('expanding a node reveals its direct children only', () {
      final forest = buildTaskForest(tasks);
      final rows = flattenVisible(forest, {'root'});
      expect(rows.map((r) => r.id), ['root', 'a', 'b']);
    });

    test('expand all reveals the whole tree', () {
      final forest = buildTaskForest(tasks);
      final rows = flattenVisible(forest, allExpandableIds(forest));
      expect(rows.map((r) => r.id), ['root', 'a', 'a1', 'b']);
    });

    test('allExpandableIds excludes leaves', () {
      final forest = buildTaskForest(tasks);
      expect(allExpandableIds(forest), {'root', 'a'});
    });
  });

  group('breadcrumbPath', () {
    test('returns root..task in order', () {
      final tasks = [
        t('root'),
        t('mid', parent: 'root'),
        t('leaf', parent: 'mid'),
      ];
      expect(breadcrumbPath(tasks, 'leaf').map((e) => e.id), [
        'root',
        'mid',
        'leaf',
      ]);
    });

    test('unknown id returns empty', () {
      expect(breadcrumbPath([t('x')], 'nope'), isEmpty);
    });

    test('cycle does not loop forever', () {
      final path = breadcrumbPath([t('a', parent: 'b'), t('b', parent: 'a')], 'a');
      expect(path.length, lessThanOrEqualTo(2));
    });
  });

  group('progress rollups', () {
    test('leaf: done status = 100, else own completion %', () {
      final forest = buildTaskForest([
        t('p'),
        t('done', parent: 'p', status: 'completed'),
        t('approved', parent: 'p', status: 'client_approved'),
        t('half', parent: 'p', completion: 40),
      ]);
      final p = forest.single;
      final done = p.children.firstWhere((c) => c.id == 'done');
      final half = p.children.firstWhere((c) => c.id == 'half');
      expect(nestedProgress(done), 100);
      expect(nestedProgress(half), 40);
    });

    test('direct-child progress = fraction of direct children done', () {
      final forest = buildTaskForest([
        t('p'),
        t('c1', parent: 'p', status: 'completed'),
        t('c2', parent: 'p', status: 'in_progress'),
      ]);
      // 1 of 2 direct children done => 50%
      expect(directChildProgress(forest.single), 50);
    });

    test('nested progress averages recursively, no double counting', () {
      // p -> a(done), b -> b1(done), b2(not)
      // b nested = avg(100, 0) = 50 ; p nested = avg(a=100, b=50) = 75
      final forest = buildTaskForest([
        t('p'),
        t('a', parent: 'p', status: 'completed'),
        t('b', parent: 'p'),
        t('b1', parent: 'b', status: 'completed'),
        t('b2', parent: 'b', status: 'not_started'),
      ]);
      expect(nestedProgress(forest.single), 75);
    });
  });
}
