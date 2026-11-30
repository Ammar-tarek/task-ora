// lib/features/tasks/montage/task_tree.dart
//
// Montage-only ClickUp-style task hierarchy helpers. PURE DART — no database,
// no network, no provider. Everything here is unit-testable and side-effect
// free, so it is safe to reuse from the Montage table/detail UI without any
// risk to other teams' flat task views.
//
// Stage 1 scope: build a parent→child tree from the existing FLAT task list
// (tasks already carry `parentTaskId`), enforce the agreed depth cap, stay
// cycle-safe, and compute progress rollups for display. No task behavior for
// any team changes — these functions only transform a list the caller already
// fetched.

import '../../../core/models/task_model.dart';

/// Agreed maximum nesting: 6 levels (depth indices 0..5). A task at depth 5 is
/// the deepest that may be created; the UI/create path uses [canNestUnder] to
/// enforce this. Display never drops deeper rows that somehow already exist —
/// it only prevents creating past the cap — so no data is ever hidden.
const int kMaxTaskDepth = 6;

/// True when a child may be created under a parent sitting at [parentDepth]
/// (0-based). Depth 5 is the last level, so its children (depth 6) are blocked.
bool canNestUnder(int parentDepth) => parentDepth + 1 < kMaxTaskDepth;

/// One node in the Montage task tree: the task, its 0-based [depth], and its
/// ordered [children]. Immutable.
class TaskTreeNode {
  final TaskModel task;
  final int depth;
  final List<TaskTreeNode> children;

  const TaskTreeNode({
    required this.task,
    required this.depth,
    this.children = const [],
  });

  String get id => task.id;
  bool get hasChildren => children.isNotEmpty;

  /// Total number of descendants (children, grandchildren, …), excluding self.
  int get descendantCount =>
      children.fold(0, (sum, c) => sum + 1 + c.descendantCount);
}

/// Stable ordering for sibling tasks. `sort_order` wins when set (manual order);
/// rows without one sort after those with one, then by creation time, then title,
/// then id — deterministic and stable.
int _compareSiblings(TaskModel a, TaskModel b) {
  final sa = a.sortOrder;
  final sb = b.sortOrder;
  if (sa != null || sb != null) {
    if (sa == null) return 1; // nulls last
    if (sb == null) return -1;
    final bySort = sa.compareTo(sb);
    if (bySort != 0) return bySort;
  }
  final byCreated = a.createdAt.compareTo(b.createdAt);
  if (byCreated != 0) return byCreated;
  final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
  if (byTitle != 0) return byTitle;
  return a.id.compareTo(b.id);
}

/// Builds a forest (list of root nodes) from a FLAT list of tasks using
/// `parentTaskId`. Cycle-safe: a task is never placed under one of its own
/// ancestors, so a corrupt parent chain can never cause infinite recursion.
///
/// A task is treated as a ROOT when it has no `parentTaskId`, OR when its
/// parent is not present in [tasks] (an "orphan" — e.g. the parent is on
/// another page or filtered out). Orphans surface as roots instead of
/// vanishing, so the table can never silently drop rows.
List<TaskTreeNode> buildTaskForest(List<TaskModel> tasks) {
  if (tasks.isEmpty) return const [];

  final byId = <String, TaskModel>{for (final t in tasks) t.id: t};
  final childrenByParent = <String, List<TaskModel>>{};
  final roots = <TaskModel>[];

  for (final t in tasks) {
    final pid = t.parentTaskId;
    if (pid == null || pid == t.id || !byId.containsKey(pid)) {
      roots.add(t);
    } else {
      (childrenByParent[pid] ??= <TaskModel>[]).add(t);
    }
  }

  roots.sort(_compareSiblings);

  final visited = <String>{};
  TaskTreeNode build(TaskModel t, int depth, Set<String> ancestors) {
    visited.add(t.id);
    final rawKids = childrenByParent[t.id] ?? const <TaskModel>[];
    // Drop any child already on the ancestor path (cycle guard).
    final kids = rawKids.where((c) => !ancestors.contains(c.id)).toList()
      ..sort(_compareSiblings);
    final nextAncestors = {...ancestors, t.id};
    return TaskTreeNode(
      task: t,
      depth: depth,
      children: [
        for (final k in kids) build(k, depth + 1, nextAncestors),
      ],
    );
  }

  final forest = [for (final r in roots) build(r, 0, const <String>{})];

  // Safety net: any task NOT reached above is stuck in a parent cycle
  // (e.g. a↔b with no true root). Surface each such task as a root so no row
  // is ever hidden. A real DB-level cycle guard ships with the later migration.
  for (final t in tasks) {
    if (!visited.contains(t.id)) {
      forest.add(build(t, 0, const <String>{}));
    }
  }

  return forest;
}

/// Flattens a forest into the visible, in-order row list given a set of
/// expanded node ids. A node's children are included only when the node id is
/// in [expandedIds]. Used to drive the table's expand/collapse rendering
/// without rebuilding the tree. Order is depth-first, matching the visual tree.
List<TaskTreeNode> flattenVisible(
  List<TaskTreeNode> forest,
  Set<String> expandedIds,
) {
  final out = <TaskTreeNode>[];
  void walk(TaskTreeNode node) {
    out.add(node);
    if (node.hasChildren && expandedIds.contains(node.id)) {
      for (final c in node.children) {
        walk(c);
      }
    }
  }

  for (final n in forest) {
    walk(n);
  }
  return out;
}

/// All node ids in the forest that have children — i.e. everything that
/// "Expand All" should open. Leaf ids are excluded so the expanded set stays
/// minimal and stable.
Set<String> allExpandableIds(List<TaskTreeNode> forest) {
  final ids = <String>{};
  void walk(TaskTreeNode node) {
    if (node.hasChildren) {
      ids.add(node.id);
      for (final c in node.children) {
        walk(c);
      }
    }
  }

  for (final n in forest) {
    walk(n);
  }
  return ids;
}

/// The breadcrumb path (root → … → task) for [taskId], as an ordered list of
/// tasks. Returns an empty list when the id is not found. Cycle-safe.
List<TaskModel> breadcrumbPath(List<TaskModel> tasks, String taskId) {
  final byId = <String, TaskModel>{for (final t in tasks) t.id: t};
  final path = <TaskModel>[];
  final seen = <String>{};
  var current = byId[taskId];
  while (current != null && seen.add(current.id)) {
    path.insert(0, current);
    final pid = current.parentTaskId;
    current = (pid != null && pid != current.id) ? byId[pid] : null;
  }
  return path;
}

/// Finds the node with [id] anywhere in the forest, or null.
TaskTreeNode? findNode(List<TaskTreeNode> forest, String id) {
  for (final n in forest) {
    if (n.id == id) return n;
    final hit = findNode(n.children, id);
    if (hit != null) return hit;
  }
  return null;
}

/// Height of a subtree: 0 for a leaf, 1 if it has children, etc. (the number of
/// levels BELOW [node]). Used to check a move keeps the tree within the depth
/// cap.
int subtreeHeight(TaskTreeNode node) {
  if (node.children.isEmpty) return 0;
  var max = 0;
  for (final c in node.children) {
    final h = subtreeHeight(c);
    if (h > max) max = h;
  }
  return max + 1;
}

/// All descendant ids of [node] (children, grandchildren, …), excluding [node].
Set<String> descendantIds(TaskTreeNode node) {
  final ids = <String>{};
  void walk(TaskTreeNode n) {
    for (final c in n.children) {
      ids.add(c.id);
      walk(c);
    }
  }

  walk(node);
  return ids;
}

/// Whether [movedId] may be re-parented under [newParent] without breaking the
/// rules: not itself, not one of its own descendants (cycle), and the resulting
/// depth stays within [kMaxTaskDepth]. [newParent] == null means "make a Main
/// Task" (always allowed depth-wise). [forest] is the current tree.
bool canMoveUnder({
  required List<TaskTreeNode> forest,
  required String movedId,
  required TaskTreeNode? newParent,
}) {
  final moved = findNode(forest, movedId);
  if (moved == null) return false;
  if (newParent == null) return true; // convert to main task
  if (newParent.id == movedId) return false; // not itself
  if (descendantIds(moved).contains(newParent.id)) return false; // cycle
  // Depth: new parent level (0-based) + 1 for the moved node + its own subtree
  // height must stay within the cap (levels are 1-based = depth index + 1).
  final resultingLevels = (newParent.depth + 1) + 1 + subtreeHeight(moved);
  return resultingLevels <= kMaxTaskDepth;
}

// ── Progress (Montage display only) ─────────────────────────────────────────
// These compute progress for the Montage UI from the already-fetched tree.
// They do NOT write to the database and do NOT touch the global
// `sync_task_progress()` trigger, so progress for every other team is
// completely unchanged. A durable nested DB rollup, if wanted later, ships as a
// separate, separately-approved Montage-only migration.

const Set<String> _doneStatuses = {'client_approved', 'completed'};

/// A leaf's progress: 100 when its status is done, otherwise its own stored
/// `completion_percentage` (so a manually-set value is never overwritten).
double _leafProgress(TaskModel t) {
  if (_doneStatuses.contains(t.status)) return 100;
  return t.completionPercentage.toDouble().clamp(0, 100);
}

/// Overall NESTED completion for a node: the equal-weight average of its
/// children's nested progress (recursive). Each descendant is counted exactly
/// once within its own parent, so nothing is double-counted. A leaf returns its
/// own [_leafProgress].
double nestedProgress(TaskTreeNode node) {
  if (node.children.isEmpty) return _leafProgress(node.task);
  final sum = node.children.fold<double>(0, (a, c) => a + nestedProgress(c));
  return sum / node.children.length;
}

/// DIRECT-child completion: the percentage of a node's immediate children whose
/// status is done. A leaf returns its own [_leafProgress]. This is the same
/// rule the existing global trigger uses, exposed for the UI to show alongside
/// the nested figure when useful.
double directChildProgress(TaskTreeNode node) {
  if (node.children.isEmpty) return _leafProgress(node.task);
  final done =
      node.children.where((c) => _doneStatuses.contains(c.task.status)).length;
  return done / node.children.length * 100;
}
