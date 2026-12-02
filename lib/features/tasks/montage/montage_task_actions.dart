// lib/features/tasks/montage/montage_task_actions.dart
//
// Montage-only task create / move / delete dialogs. Reuses the existing
// TaskRepository (createTask + parent_task_id, assignEmployees, moveTaskToParent,
// deleteTask) — no parallel task system, no new schema. Depth/cycle rules come
// from the Stage 1 tree helpers. Callers already gate on the Montage workspace.

import 'package:flutter/material.dart';
import '../../../core/models/profile_model.dart';
import '../../../core/models/task_model.dart';
import '../../../core/repositories/profile_repository.dart';
import '../../../core/repositories/task_repository.dart';
import '../../../core/theme/app_theme.dart';
import 'task_tree.dart';
import 'montage_links.dart';
import 'subtask_numbering.dart';

const _priorities = ['low', 'medium', 'high', 'critical'];
const _createStatuses = ['not_started', 'in_progress', 'on_hold'];

/// Create a Main Task ([parentId] == null) or a Subtask under [parentId].
/// Returns true when a task was created. Reuses TaskRepository.createTask +
/// assignEmployees.
Future<bool> showCreateMontageTaskDialog(
  BuildContext context, {
  required String createdBy,
  String? teamId,
  String? parentId,
  String? parentTitle,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (_) => _CreateTaskDialog(
      createdBy: createdBy,
      teamId: teamId,
      parentId: parentId,
      parentTitle: parentTitle,
    ),
  );
  return result ?? false;
}

class _CreateTaskDialog extends StatefulWidget {
  const _CreateTaskDialog({
    required this.createdBy,
    this.teamId,
    this.parentId,
    this.parentTitle,
  });
  final String createdBy;
  final String? teamId;
  final String? parentId;
  final String? parentTitle;

  @override
  State<_CreateTaskDialog> createState() => _CreateTaskDialogState();
}

class _CreateTaskDialogState extends State<_CreateTaskDialog> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  String _priority = 'medium';
  String _status = 'not_started';
  DateTime? _due;
  DateTime? _start;
  final _estimate = TextEditingController(); // minutes
  final Set<String> _assignees = {};
  // Subtask: parent's employees pre-selected → profile id → main task the
  // assignment comes from (so removing them there also removes them here).
  Map<String, String> _inheritable = const {};
  final List<PendingMontageLink> _links = [];
  List<ProfileModel> _members = [];
  bool _loadingMembers = true;
  bool _saving = false;
  String? _error;

  // ── Subtask auto-numbering ("<Parent> R<n>") ──────────────────────────────
  // On by default for subtasks: the name is filled in as the next free reel
  // number under the parent, and several can be created at once.
  bool _autoNumber = true;
  int _nextNumber = 1;
  int _count = 1;
  bool _numberLoading = false;
  static const _maxCount = 20;

  bool get _isSub => widget.parentId != null;
  bool get _auto => _isSub && _autoNumber;
  String get _base => (widget.parentTitle ?? '').trim();

  @override
  void initState() {
    super.initState();
    _loadMembers();
    if (_isSub && _base.isNotEmpty) {
      _loadNextNumber();
    } else {
      _autoNumber = false; // no parent name to number from
    }
  }

  /// Next free number among the parent's existing subtasks.
  Future<int> _fetchNextNumber() async {
    final siblings = await TaskRepository.fetchChildren(widget.parentId!);
    return SubtaskNumbering.next(siblings.map((t) => t.title));
  }

  Future<void> _loadNextNumber() async {
    setState(() => _numberLoading = true);
    final n = await _fetchNextNumber();
    if (!mounted) return;
    setState(() {
      _nextNumber = n;
      _numberLoading = false;
      if (_autoNumber) _title.text = SubtaskNumbering.title(_base, n);
    });
  }

  void _setAutoNumber(bool v) {
    setState(() {
      _autoNumber = v;
      if (v) {
        _title.text = SubtaskNumbering.title(_base, _nextNumber);
      } else {
        _count = 1;
      }
    });
  }

  Future<void> _loadMembers() async {
    try {
      final list = widget.teamId != null
          ? await ProfileRepository.fetchByTeam(widget.teamId!)
          : <ProfileModel>[];
      // New subtask: start with the main task's employees ticked.
      final inherit = widget.parentId == null
          ? const <String, String>{}
          : await TaskRepository.fetchInheritableAssignees(widget.parentId!);
      if (mounted) {
        setState(() {
          _members = list;
          final memberIds = list.map((m) => m.id).toSet();
          _inheritable = {
            for (final e in inherit.entries)
              if (memberIds.contains(e.key)) e.key: e.value,
          };
          _assignees.addAll(_inheritable.keys);
        });
      }
    } catch (_) {
      // leave members empty; assignment is optional
    } finally {
      if (mounted) setState(() => _loadingMembers = false);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _estimate.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final typed = _title.text.trim();
    if (!_auto && typed.isEmpty) {
      setState(() => _error = 'Task name is required');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      // Auto-number: re-read the siblings right before creating so two people
      // adding reels at the same time can't both take the same number.
      final titles = _auto
          ? SubtaskNumbering.titles(_base, await _fetchNextNumber(), _count)
          : [typed];
      var created = 0;
      for (final title in titles) {
        final ok = await _createOne(title, withLinks: titles.length == 1);
        if (!ok) {
          setState(() {
            _error = created == 0
                ? 'Could not create the task'
                : 'Created $created of ${titles.length}; "$title" failed';
            _saving = false;
          });
          return;
        }
        created++;
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Error: $e';
          _saving = false;
        });
      }
    }
  }

  /// Create one task with the form's settings. Links are only attached when a
  /// single task is created (they are usually different for every reel).
  Future<bool> _createOne(String title, {required bool withLinks}) async {
    final id = await TaskRepository.createTask(
      title: title,
      createdBy: widget.createdBy,
      teamId: widget.teamId,
      description: _desc.text.trim().isEmpty ? null : _desc.text.trim(),
      priority: _priority,
      status: _status,
      dueDate: _due?.toIso8601String(),
      parentTaskId: widget.parentId,
      startDate: _start?.toIso8601String(),
      timeEstimateMinutes: int.tryParse(_estimate.text.trim()),
    );
    if (id == null) return false;
    if (_assignees.isNotEmpty) {
      await TaskRepository.assignEmployees(
        taskId: id,
        profileIds: _assignees.toList(),
        assignedBy: widget.createdBy,
        // Still-ticked parent employees stay linked to the main task.
        inheritedFrom: {
          for (final pid in _assignees)
            if (_inheritable[pid] != null) pid: _inheritable[pid]!,
        },
      );
    }
    // Material / References / Final links entered on the form.
    if (withLinks) {
      for (final l in _links) {
        await TaskRepository.addTaskLink(
          taskId: id,
          category: l.category,
          url: l.url,
          label: l.label,
          uploadedBy: widget.createdBy,
        );
      }
    }
    return true;
  }

  /// Auto-number switch + "how many" stepper (subtasks only).
  Widget _autoNumberControls() {
    final last = _nextNumber + _count - 1;
    final preview = _count == 1
        ? SubtaskNumbering.title(_base, _nextNumber)
        : '${SubtaskNumbering.title(_base, _nextNumber)}  →  R$last';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 4, 4, 6),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.format_list_numbered,
                size: 18,
                color: AppColors.gold,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Auto-number (R1, R2, …)',
                  style: AppTextStyles.labelMd,
                ),
              ),
              Switch(
                value: _autoNumber,
                activeThumbColor: AppColors.gold,
                onChanged: _saving ? null : _setAutoNumber,
              ),
            ],
          ),
          if (_autoNumber) ...[
            Row(
              children: [
                Expanded(
                  child: _numberLoading
                      ? Text(
                          'Finding the next number…',
                          style: AppTextStyles.bodySm.copyWith(
                            color: AppColors.onSurfaceVariant,
                          ),
                        )
                      : Text(
                          preview,
                          style: AppTextStyles.bodySm.copyWith(
                            color: AppColors.gold,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                ),
                Text('How many', style: AppTextStyles.bodySm),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.remove_circle_outline, size: 20),
                  onPressed: (_saving || _count <= 1)
                      ? null
                      : () => setState(() => _count--),
                ),
                SizedBox(
                  width: 22,
                  child: Text(
                    '$_count',
                    textAlign: TextAlign.center,
                    style: AppTextStyles.labelMd,
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.add_circle_outline, size: 20),
                  onPressed: (_saving || _count >= _maxCount)
                      ? null
                      : () => setState(() => _count++),
                ),
              ],
            ),
            if (_count > 1)
              Text(
                'Creates $_count subtasks with the same settings and assignees. '
                'Links are added per reel afterwards.',
                style: AppTextStyles.bodySm.copyWith(
                  color: AppColors.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isSub = widget.parentId != null;
    return AlertDialog(
      backgroundColor: AppColors.surfaceContainerLowest,
      title: Text(
        isSub ? 'Create Subtask' : 'Create Task',
        style: AppTextStyles.headlineSm,
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isSub && widget.parentTitle != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'Under: ${widget.parentTitle}',
                    style: AppTextStyles.bodySm.copyWith(color: AppColors.gold),
                  ),
                ),
              if (_isSub && _base.isNotEmpty) _autoNumberControls(),
              TextField(
                controller: _title,
                autofocus: !_auto,
                readOnly: _auto,
                decoration: InputDecoration(
                  labelText: 'Task Name *',
                  helperText: _auto
                      ? 'Set automatically. Turn Auto-number off to type a name.'
                      : null,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _desc,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Description'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _priority,
                      decoration: const InputDecoration(labelText: 'Priority'),
                      items: [
                        for (final p in _priorities)
                          DropdownMenuItem(value: p, child: Text(_cap(p))),
                      ],
                      onChanged: (v) =>
                          setState(() => _priority = v ?? 'medium'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _status,
                      decoration: const InputDecoration(labelText: 'Status'),
                      items: [
                        for (final s in _createStatuses)
                          DropdownMenuItem(
                            value: s,
                            child: Text(_statusLabel(s)),
                          ),
                      ],
                      onChanged: (v) =>
                          setState(() => _status = v ?? 'not_started'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // Due date
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _due == null
                          ? 'No due date'
                          : 'Due: ${_due!.toLocal().toString().split(' ').first}',
                      style: AppTextStyles.bodySm,
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.calendar_today_outlined, size: 16),
                    label: const Text('Pick'),
                    onPressed: () async {
                      final now = DateTime.now();
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _due ?? now,
                        firstDate: DateTime(now.year - 1),
                        lastDate: DateTime(now.year + 3),
                      );
                      if (picked != null) setState(() => _due = picked);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Start Date (migration applied → enabled).
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _start == null
                          ? 'No start date'
                          : 'Start: ${_start!.toLocal().toString().split(' ').first}',
                      style: AppTextStyles.bodySm,
                    ),
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.event_available_outlined, size: 16),
                    label: const Text('Pick'),
                    onPressed: () async {
                      final now = DateTime.now();
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _start ?? now,
                        firstDate: DateTime(now.year - 1),
                        lastDate: DateTime(now.year + 3),
                      );
                      if (picked != null) setState(() => _start = picked);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 4),
              // Time estimate in minutes (migration applied → enabled).
              TextField(
                controller: _estimate,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Time estimate (minutes)',
                  hintText: 'e.g. 90',
                ),
              ),
              const SizedBox(height: 12),
              Text('Assignees', style: AppTextStyles.labelMd),
              if (_inheritable.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    'Main task\'s employees are pre-selected.',
                    style: AppTextStyles.bodySm.copyWith(
                      color: AppColors.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              if (_loadingMembers)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (_members.isEmpty)
                Text(
                  'No team members found',
                  style: AppTextStyles.bodySm.copyWith(
                    color: AppColors.onSurfaceVariant,
                  ),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _members)
                      FilterChip(
                        label: Text(m.fullName),
                        selected: _assignees.contains(m.id),
                        onSelected: (sel) => setState(() {
                          if (sel) {
                            _assignees.add(m.id);
                          } else {
                            _assignees.remove(m.id);
                          }
                        }),
                      ),
                  ],
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Text('Links', style: AppTextStyles.labelMd),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () async {
                      final l = await showAddMontageLinkDialog(context);
                      if (l != null) setState(() => _links.add(l));
                    },
                    icon: const Icon(Icons.add_link, size: 16),
                    label: const Text('Add link'),
                  ),
                ],
              ),
              if (_auto && _count > 1 && _links.isNotEmpty)
                Text(
                  'Links are skipped when creating several subtasks.',
                  style: AppTextStyles.bodySm.copyWith(
                    color: AppColors.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              for (var i = 0; i < _links.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    children: [
                      Text(
                        montageCategoryLabel(_links[i].category).toUpperCase(),
                        style: AppTextStyles.dataSm.copyWith(
                          color: AppColors.gold,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _links[i].label ?? _links[i].url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySm,
                        ),
                      ),
                      InkWell(
                        onTap: () => setState(() => _links.removeAt(i)),
                        child: Icon(
                          Icons.close,
                          size: 14,
                          color: AppColors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: AppTextStyles.bodySm.copyWith(color: AppColors.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  height: 16,
                  width: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  !isSub
                      ? 'Create Task'
                      : (_auto && _count > 1)
                      ? 'Create $_count Subtasks'
                      : 'Create Subtask',
                ),
        ),
      ],
    );
  }
}

/// Move [task] under another parent, or convert it to a Main Task. Returns true
/// when the parent changed. Validates cycle + depth with the tree helpers.
Future<bool> showMoveToParentDialog(
  BuildContext context, {
  required TaskModel task,
  required List<TaskModel> allMontageTasks,
  required String editedBy,
}) async {
  final forest = buildTaskForest(allMontageTasks);
  final candidates = <TaskTreeNode>[];
  void collect(TaskTreeNode n) {
    if (canMoveUnder(forest: forest, movedId: task.id, newParent: n)) {
      candidates.add(n);
    }
    n.children.forEach(collect);
  }

  forest.forEach(collect);

  if (!context.mounted) return false;
  final chosen = await showDialog<_MoveChoice>(
    context: context,
    builder: (_) => SimpleDialog(
      backgroundColor: AppColors.surfaceContainerLowest,
      title: const Text('Move to Parent'),
      children: [
        if (task.parentTaskId != null)
          SimpleDialogOption(
            onPressed: () =>
                Navigator.of(context).pop(const _MoveChoice.makeMain()),
            child: Row(
              children: [
                Icon(Icons.north_west, size: 16, color: AppColors.gold),
                const SizedBox(width: 8),
                const Text('Make it a Main Task (no parent)'),
              ],
            ),
          ),
        if (candidates.isEmpty && task.parentTaskId == null)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No valid parent available.'),
          ),
        for (final n in candidates)
          SimpleDialogOption(
            onPressed: () => Navigator.of(context).pop(_MoveChoice.under(n.id)),
            child: Padding(
              padding: EdgeInsets.only(left: 8.0 + n.depth * 14),
              child: Text(
                n.task.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
      ],
    ),
  );

  if (chosen == null) return false;
  try {
    return await TaskRepository.moveTaskToParent(
      taskId: task.id,
      newParentId: chosen.makeMain ? null : chosen.parentId,
      editedBy: editedBy,
    );
  } catch (_) {
    return false;
  }
}

class _MoveChoice {
  final bool makeMain;
  final String? parentId;
  const _MoveChoice.makeMain() : makeMain = true, parentId = null;
  const _MoveChoice.under(this.parentId) : makeMain = false;
}

/// Confirm deletion. Warns about the ON DELETE CASCADE when the task has
/// descendants. Returns true when the task was deleted.
Future<bool> confirmDeleteMontageTask(
  BuildContext context, {
  required TaskModel task,
  required int descendantCount,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => AlertDialog(
      backgroundColor: AppColors.surfaceContainerLowest,
      title: const Text('Delete task?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('"${task.title}"', style: AppTextStyles.labelMd),
          const SizedBox(height: 8),
          if (descendantCount > 0)
            Text(
              'This task has $descendantCount subtask(s). Deleting it will ALSO '
              'delete every subtask under it (database cascade). This cannot be '
              'undone.',
              style: AppTextStyles.bodySm.copyWith(color: AppColors.error),
            )
          else
            Text(
              'This will permanently delete this task. Its parent and other '
              'tasks are not affected.',
              style: AppTextStyles.bodySm,
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(descendantCount > 0 ? 'Delete all' : 'Delete'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  try {
    return await TaskRepository.deleteTask(task.id);
  } catch (_) {
    return false;
  }
}

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String _statusLabel(String s) {
  switch (s) {
    case 'not_started':
      return 'To Do';
    case 'in_progress':
      return 'In Progress';
    case 'on_hold':
      return 'On Hold';
    default:
      return _cap(s);
  }
}
