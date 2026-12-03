// lib/features/tasks/montage/montage_task_grouping.dart
//
// Montage task table: how MAIN tasks are split into sections ("Group by") and
// ordered inside each section ("Sort by"). PURE DART — no widgets, no network —
// so it is unit-tested on its own. Subtasks always stay nested under their
// parent in their manual / numbered order; only main tasks are grouped/sorted.

import '../../../core/models/task_model.dart';
import 'task_tree.dart';

/// How main tasks are split into sections.
enum MontageGroupBy {
  /// Classification: "Moved Tasks" first, then one section per status.
  classification,

  /// One section per employee (a task with 2 people shows under both), then
  /// "Unassigned".
  employee,
}

/// How main tasks are ordered inside a section.
enum MontageSortBy { manual, dueDate, priority, newest, title }

extension MontageGroupByLabel on MontageGroupBy {
  String get label => switch (this) {
    MontageGroupBy.classification => 'Classification',
    MontageGroupBy.employee => 'Employee',
  };
}

extension MontageSortByLabel on MontageSortBy {
  String get label => switch (this) {
    MontageSortBy.manual => 'Default order',
    MontageSortBy.dueDate => 'Due date',
    MontageSortBy.priority => 'Priority',
    MontageSortBy.newest => 'Newest first',
    MontageSortBy.title => 'Name (A–Z)',
  };
}

/// One section of the table.
class MontageTaskGroup {
  /// Stable key (status value, [movedKey], `emp:<profileId>` or
  /// [unassignedKey]) — also used to remember collapsed sections.
  final String key;

  /// Header text (employee name for employee sections; the table maps
  /// classification keys to their own labels).
  final String label;

  /// Employee profile id for employee sections, else null.
  final String? employeeId;
  final List<TaskTreeNode> nodes;

  const MontageTaskGroup({
    required this.key,
    required this.label,
    required this.nodes,
    this.employeeId,
  });
}

const String montageMovedGroupKey = '__moved__';
const String montageUnassignedGroupKey = '__unassigned__';

/// Status section order (ClickUp-style).
const List<String> montageStatusOrder = [
  'not_started',
  'in_progress',
  'employee_done',
  'changes_requested',
  'client_approved',
  'client_rejected',
  'completed',
  'on_hold',
];

const Map<String, int> _priorityRank = {
  'critical': 0,
  'high': 1,
  'medium': 2,
  'low': 3,
};

/// Active (not rejected) assignees of [node] and every subtask below it, so a
/// main task shows under each employee working anywhere inside it.
Map<String, String> _employeesIn(TaskTreeNode node) {
  final out = <String, String>{};
  void walk(TaskTreeNode n) {
    for (final a in n.task.assignees) {
      if (a.response == 'rejected') continue;
      out.putIfAbsent(a.profileId, () => a.fullName);
    }
    for (final c in n.children) {
      walk(c);
    }
  }

  walk(node);
  return out;
}

DateTime? _parse(String? iso) =>
    (iso == null || iso.isEmpty) ? null : DateTime.tryParse(iso);

int _compareRoots(TaskModel a, TaskModel b, MontageSortBy by) {
  switch (by) {
    case MontageSortBy.manual:
      return 0; // keep the forest's manual order (stable sort)
    case MontageSortBy.dueDate:
      final da = _parse(a.dueDate), db = _parse(b.dueDate);
      if (da == null && db == null) return 0;
      if (da == null) return 1; // no due date → last
      if (db == null) return -1;
      return da.compareTo(db);
    case MontageSortBy.priority:
      return (_priorityRank[a.priority] ?? 9).compareTo(
        _priorityRank[b.priority] ?? 9,
      );
    case MontageSortBy.newest:
      return b.createdAt.compareTo(a.createdAt);
    case MontageSortBy.title:
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
  }
}

/// Stable sort (List.sort is not guaranteed stable): ties keep input order.
List<TaskTreeNode> sortMontageRoots(
  List<TaskTreeNode> roots,
  MontageSortBy by,
) {
  if (by == MontageSortBy.manual) return List.of(roots);
  final indexed = [for (var i = 0; i < roots.length; i++) (i, roots[i])];
  indexed.sort((x, y) {
    final c = _compareRoots(x.$2.task, y.$2.task, by);
    return c != 0 ? c : x.$1.compareTo(y.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// Splits the forest's main tasks into ordered sections.
List<MontageTaskGroup> groupMontageRoots(
  List<TaskTreeNode> forest, {
  required MontageGroupBy groupBy,
  required MontageSortBy sortBy,
  required bool Function(TaskModel task) isMoved,
}) {
  final groups = <String, List<TaskTreeNode>>{};
  final names = <String, String>{};

  for (final root in forest) {
    switch (groupBy) {
      case MontageGroupBy.classification:
        final key = isMoved(root.task)
            ? montageMovedGroupKey
            : root.task.status;
        (groups[key] ??= []).add(root);
      case MontageGroupBy.employee:
        final people = _employeesIn(root);
        if (people.isEmpty) {
          (groups[montageUnassignedGroupKey] ??= []).add(root);
        }
        people.forEach((id, name) {
          final key = 'emp:$id';
          names[key] = name;
          (groups[key] ??= []).add(root);
        });
    }
  }

  final List<String> order;
  if (groupBy == MontageGroupBy.classification) {
    order = [
      if (groups.containsKey(montageMovedGroupKey)) montageMovedGroupKey,
      ...montageStatusOrder.where(groups.containsKey),
      ...groups.keys.where(
        (k) => k != montageMovedGroupKey && !montageStatusOrder.contains(k),
      ),
    ];
  } else {
    final emp = groups.keys.where((k) => k.startsWith('emp:')).toList()
      ..sort(
        (a, b) => names[a]!.toLowerCase().compareTo(names[b]!.toLowerCase()),
      );
    order = [
      ...emp,
      if (groups.containsKey(montageUnassignedGroupKey))
        montageUnassignedGroupKey,
    ];
  }

  return [
    for (final k in order)
      MontageTaskGroup(
        key: k,
        label: k == montageUnassignedGroupKey ? 'Unassigned' : (names[k] ?? k),
        employeeId: k.startsWith('emp:') ? k.substring(4) : null,
        nodes: sortMontageRoots(groups[k]!, sortBy),
      ),
  ];
}
