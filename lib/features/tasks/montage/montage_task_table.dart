// lib/features/tasks/montage/montage_task_table.dart
//
// Montage-only ClickUp-style hierarchical List/Table view. Rendered ONLY when
// the active workspace is the Montage team (the caller gates on
// scope.isMontageTeam(...)). Every other team keeps the existing NotionTable.
//
// Uses the Stage 1 tree helpers (task_tree.dart) for all hierarchy logic —
// no tree building is duplicated here. No database access; it only renders the
// task list the caller already fetched.

import 'package:flutter/material.dart';
import '../../../core/models/task_model.dart';
import '../../../core/theme/app_theme.dart';
import 'task_tree.dart';
import 'montage_task_grouping.dart';
import '../moved_task_label.dart';
import '../../calendar/montage_task_spans.dart' show EmployeeColors;

/// Fixed column widths (logical px). Fixed (not flex) so every row lines up
/// under the header and the whole table scrolls horizontally as one unit —
/// stable rendering, no per-row reflow on long names.
class _Col {
  final String key;
  final String label;
  final double width;
  const _Col(this.key, this.label, this.width);
}

const List<_Col> _columns = [
  _Col('title', 'Task Name', 300),
  _Col('status', 'Status', 130),
  _Col('assignee', 'Assignee', 150),
  _Col('priority', 'Priority', 110),
  _Col('start', 'Start Date', 110),
  _Col('due', 'Due Date', 120),
  _Col('estimate', 'Estimate', 90),
  _Col('progress', 'Progress', 130),
  _Col('actions', 'Actions', 72),
];

/// Horizontal row padding (12 left + 12 right) around the cells.
const double _kRowPadding = 24;

double get _tableWidth =>
    _columns.fold(0.0, (sum, c) => sum + c.width) + _kRowPadding;

/// Column widths for a table [available] px wide. At or below the natural
/// width the fixed widths are kept (the table scrolls sideways on phones).
/// When there is MORE room (e.g. a full-screen Windows window) the extra width
/// is shared by every column except Actions, in proportion to its natural
/// width, so the table fills the screen instead of leaving a blank strip.
@visibleForTesting
Map<String, double> montageColumnWidths(double available) {
  final natural = {for (final c in _columns) c.key: c.width};
  if (!available.isFinite || available <= _tableWidth) return natural;
  // Floor to whole px and keep 1 px slack so rounding can never overflow.
  final extra = (available - _tableWidth - 1).floorToDouble();
  if (extra <= 0) return natural;
  final stretchable = _columns.where((c) => c.key != 'actions');
  final base = stretchable.fold(0.0, (sum, c) => sum + c.width);
  return {
    for (final c in _columns)
      c.key: c.key == 'actions'
          ? c.width
          : (c.width + extra * c.width / base).floorToDouble(),
  };
}

class MontageTaskTable extends StatefulWidget {
  const MontageTaskTable({
    super.key,
    required this.tasks,
    required this.onRowTap,
    this.onCreateMain,
    this.onCreateSubtask,
    this.onMove,
    this.onDelete,
    this.movedLabelFor,
    this.groupBy,
  });

  /// Section choice pushed from outside (e.g. the board's admin "Sort:
  /// Employee"). When it changes, the table switches to it; the toolbar's own
  /// Group button still works.
  final MontageGroupBy? groupBy;

  /// "Moved to …" / "From …" label for tasks transferred between departments
  /// (null = not moved). Moved main tasks get their own "Moved tasks" group.
  final String? Function(TaskModel task)? movedLabelFor;

  /// The already-filtered, already-fetched task list for the Montage workspace.
  final List<TaskModel> tasks;

  /// Open the detail sheet for a task id.
  final void Function(String taskId) onRowTap;

  /// Create a new Main Task (toolbar button).
  final VoidCallback? onCreateMain;

  /// Create a subtask under [parent] (its depth is 0-based).
  final void Function(TaskModel parent, int parentDepth)? onCreateSubtask;

  /// Move / convert [task] (opens the parent picker).
  final void Function(TaskModel task)? onMove;

  /// Delete [task]; [descendantCount] drives the cascade warning.
  final void Function(TaskModel task, int descendantCount)? onDelete;

  @override
  State<MontageTaskTable> createState() => _MontageTaskTableState();
}

class _MontageTaskTableState extends State<MontageTaskTable> {
  /// Ids of expanded (open) parent nodes. Individual expand/collapse toggles
  /// this; Expand All / Collapse All replace it wholesale.
  final Set<String> _expanded = {};

  /// Expand everything the first time tasks arrive, so the nesting is visible
  /// immediately instead of a flat list of main tasks only.
  bool _initedExpand = false;

  /// Collapsed status-group headers (by status key). Default: all open.
  final Set<String> _collapsedGroups = {};
  // Current column widths (natural, or stretched to the available width).
  Map<String, double> _widths = montageColumnWidths(0);

  /// Toolbar choices: sections (classification / employee) and their order.
  late MontageGroupBy _groupBy =
      widget.groupBy ?? MontageGroupBy.classification;
  MontageSortBy _sortBy = MontageSortBy.manual;

  /// Group key for main tasks transferred in from / out to another department.
  static const String movedGroupKey = montageMovedGroupKey;

  String _statusLabel(String s) {
    switch (s) {
      case movedGroupKey:
        return 'Moved Tasks';
      case 'not_started':
        return 'To Do';
      case 'in_progress':
        return 'In Progress';
      case 'employee_done':
        return 'Pending Review';
      case 'changes_requested':
        return 'Changes Requested';
      case 'client_approved':
        return 'Client Approved';
      case 'client_rejected':
        return 'Client Rejected';
      case 'completed':
        return 'Completed';
      case 'on_hold':
        return 'On Hold';
      default:
        return s;
    }
  }

  @override
  void didUpdateWidget(covariant MontageTaskTable old) {
    super.didUpdateWidget(old);
    if (widget.groupBy != null && widget.groupBy != old.groupBy) {
      _groupBy = widget.groupBy!;
      _collapsedGroups.clear();
    }
    // Drop expanded ids for tasks that no longer exist, so a reload can't leave
    // stale ids behind. Keeps the user's open/closed choices otherwise.
    final ids = widget.tasks.map((t) => t.id).toSet();
    _expanded.removeWhere((id) => !ids.contains(id));
  }

  @override
  Widget build(BuildContext context) {
    final forest = buildTaskForest(widget.tasks);
    final expandable = allExpandableIds(forest);
    // First render with data → open everything so subtasks are visible.
    if (!_initedExpand && expandable.isNotEmpty) {
      _initedExpand = true;
      _expanded.addAll(expandable);
    }

    // Split MAIN tasks into sections — by classification ("Moved Tasks" first,
    // then one per status) or by employee — and order them inside each section.
    // Subtasks stay nested under their parent inside the parent's section.
    final groups = groupMontageRoots(
      forest,
      groupBy: _groupBy,
      sortBy: _sortBy,
      isMoved: MovedTaskLabel.isMoved,
    );
    final empColors = EmployeeColors.assign(
      groups.map((g) => g.employeeId).whereType<String>(),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _toolbar(expandable),
        if (widget.tasks.isEmpty)
          _empty()
        else
          LayoutBuilder(
            builder: (context, box) {
              _widths = montageColumnWidths(box.maxWidth);
              final width =
                  _widths.values.fold(0.0, (a, b) => a + b) + _kRowPadding;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: width,
                  child: Column(
                    children: [
                      _headerRow(),
                      for (final g in groups) ...[
                        _groupHeader(
                          g.key,
                          g.employeeId != null ||
                                  g.key == montageUnassignedGroupKey
                              ? g.label
                              : _statusLabel(g.key),
                          g.employeeId != null
                              ? empColors[g.employeeId]!
                              : g.key == montageUnassignedGroupKey
                              ? AppColors.outline
                              : _statusColor(g.key),
                          g.nodes.length,
                        ),
                        if (!_collapsedGroups.contains(g.key))
                          for (final node in flattenVisible(g.nodes, _expanded))
                            _dataRow(node),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  /// Collapsible section header (e.g. "IN PROGRESS · 3" / "MAHMOUD · 5").
  Widget _groupHeader(String status, String label, Color color, int count) {
    final collapsed = _collapsedGroups.contains(status);
    return InkWell(
      onTap: () => setState(() {
        if (collapsed) {
          _collapsedGroups.remove(status);
        } else {
          _collapsedGroups.add(status);
        }
      }),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          border: Border(
            bottom: BorderSide(color: AppColors.outlineVariant),
            left: BorderSide(color: color, width: 3),
          ),
        ),
        child: Row(
          children: [
            AnimatedRotation(
              turns: collapsed ? 0.0 : 0.25,
              duration: const Duration(milliseconds: 150),
              child: Icon(Icons.chevron_right, size: 18, color: color),
            ),
            const SizedBox(width: 6),
            Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              label.toUpperCase(),
              style: AppTextStyles.labelMd.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: 0.4,
                color: color,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$count',
                style: AppTextStyles.dataSm.copyWith(
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Toolbar: the three display modes ──────────────────────────────────────
  // Expand All, Collapse All, and (via per-row chevrons) individual control.
  Widget _toolbar(Set<String> expandable) {
    final allOpen = expandable.isNotEmpty && _expanded.containsAll(expandable);
    final allClosed = _expanded.isEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (widget.onCreateMain != null) ...[
            ElevatedButton.icon(
              onPressed: widget.onCreateMain,
              icon: const Icon(Icons.add, size: 16),
              label: const Text('New Task'),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                minimumSize: const Size(0, 32),
              ),
            ),
          ],
          _modeButton(
            icon: Icons.unfold_more,
            label: 'Expand all',
            active: allOpen && !allClosed,
            onTap: expandable.isEmpty
                ? null
                : () => setState(() {
                    _expanded
                      ..clear()
                      ..addAll(expandable);
                  }),
          ),
          _modeButton(
            icon: Icons.unfold_less,
            label: 'Collapse all',
            active: allClosed,
            onTap: allClosed ? null : () => setState(_expanded.clear),
          ),
          _choiceButton<MontageGroupBy>(
            icon: Icons.view_agenda_outlined,
            prefix: 'Group',
            value: _groupBy,
            values: MontageGroupBy.values,
            labelOf: (v) => v.label,
            onSelected: (v) => setState(() {
              _groupBy = v;
              _collapsedGroups.clear();
            }),
          ),
          _choiceButton<MontageSortBy>(
            icon: Icons.sort,
            prefix: 'Sort',
            value: _sortBy,
            values: MontageSortBy.values,
            labelOf: (v) => v.label,
            onSelected: (v) => setState(() => _sortBy = v),
          ),
          Text(
            '${widget.tasks.length} tasks',
            style: AppTextStyles.bodySm.copyWith(
              color: AppColors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  /// Small dropdown button: "Group: Employee ▾".
  Widget _choiceButton<T>({
    required IconData icon,
    required String prefix,
    required T value,
    required List<T> values,
    required String Function(T) labelOf,
    required ValueChanged<T> onSelected,
  }) {
    return PopupMenuButton<T>(
      tooltip: '$prefix by',
      initialValue: value,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final v in values)
          CheckedPopupMenuItem<T>(
            value: v,
            checked: v == value,
            child: Text(labelOf(v)),
          ),
      ],
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: AppColors.primary),
            const SizedBox(width: 6),
            Text(
              '$prefix: ${labelOf(value)}',
              style: AppTextStyles.bodySm.copyWith(color: AppColors.primary),
            ),
            Icon(Icons.arrow_drop_down, size: 18, color: AppColors.primary),
          ],
        ),
      ),
    );
  }

  Widget _modeButton({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback? onTap,
  }) {
    final color = active ? AppColors.primary : AppColors.onSurfaceVariant;
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 16, color: color),
      label: Text(label, style: AppTextStyles.bodySm.copyWith(color: color)),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: const Size(0, 32),
        side: BorderSide(
          color: active ? AppColors.primary : AppColors.outlineVariant,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  // ── Header ────────────────────────────────────────────────────────────────
  Widget _headerRow() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        border: Border(
          bottom: BorderSide(color: AppColors.outlineVariant, width: 1),
        ),
      ),
      child: Row(
        children: [
          for (final c in _columns)
            SizedBox(
              width: _widths[c.key] ?? c.width,
              child: Text(
                c.label,
                style: AppTextStyles.bodySm.copyWith(
                  color: AppColors.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Data row ──────────────────────────────────────────────────────────────
  Widget _dataRow(TaskTreeNode node) {
    final t = node.task;
    final isOpen = _expanded.contains(node.id);
    return InkWell(
      onTap: () => widget.onRowTap(t.id),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          // Subtask rows get a faint tint, deeper = a touch stronger, so the
          // nesting reads at a glance even before you look at the indent.
          color: node.depth == 0
              ? null
              : AppColors.gold.withValues(
                  alpha: (0.04 + node.depth * 0.015).clamp(0.0, 0.12),
                ),
          border: Border(
            bottom: BorderSide(
              color: AppColors.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _cell('title', _titleCell(node, isOpen), fill: true),
            _cell(
              'status',
              FittedBox(
                alignment: Alignment.centerLeft,
                fit: BoxFit.scaleDown,
                child: TStatusChip(
                  label: t.statusLabel,
                  color: _statusColor(t.status),
                ),
              ),
            ),
            _cell('assignee', _assigneeCell(t)),
            _cell(
              'priority',
              FittedBox(
                alignment: Alignment.centerLeft,
                fit: BoxFit.scaleDown,
                child: TPriorityBadge(priority: t.priorityLabel),
              ),
            ),
            // Start Date + Estimate are live (migration applied).
            _cell(
              'start',
              t.startDate == null
                  ? _muted('—')
                  : Text(_dateShort(t.startDate!), style: AppTextStyles.dataSm),
            ),
            _cell('due', Text(t.dueDateDisplay, style: AppTextStyles.dataSm)),
            _cell(
              'estimate',
              t.timeEstimateMinutes == null
                  ? _muted('—')
                  : Text(t.timeEstimateLabel, style: AppTextStyles.dataSm),
            ),
            _cell('progress', _progressCell(node)),
            _cell('actions', _actionsCell(node)),
          ],
        ),
      ),
    );
  }

  Widget _cell(String key, Widget child, {bool fill = false}) {
    final col = _columns.firstWhere((c) => c.key == key);
    return SizedBox(
      width: _widths[key] ?? col.width,
      // fill = tight width so an inner Row's Flexible can shrink (title cell).
      child: fill
          ? child
          : Align(alignment: Alignment.centerLeft, child: child),
    );
  }

  /// The ClickUp-style name cell: per-level indent guides + an elbow connector
  /// for children, a "SUBTASK" badge, a chevron for parents, and a visibly
  /// stronger look for main tasks.
  static const double _indentStep = 22.0;
  static const double _rowH = 34.0;

  Widget _titleCell(TaskTreeNode node, bool isOpen) {
    final isMain = node.depth == 0;
    final guideColor = AppColors.outlineVariant.withValues(alpha: 0.8);

    return Row(
      children: [
        // Indent guides: a vertical trunk per ancestor level; the last level
        // also draws a horizontal branch into this row (the connector).
        for (var i = 0; i < node.depth; i++)
          SizedBox(
            width: _indentStep,
            height: _rowH,
            child: CustomPaint(
              painter: _GuidePainter(
                color: guideColor,
                branch: i == node.depth - 1,
              ),
            ),
          ),
        // Expand/collapse chevron (parents only); leaves keep the slot aligned.
        if (node.hasChildren)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() {
              if (isOpen) {
                _expanded.remove(node.id);
              } else {
                _expanded.add(node.id);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.only(right: 2),
              child: AnimatedRotation(
                turns: isOpen ? 0.25 : 0.0,
                duration: const Duration(milliseconds: 150),
                child: Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: isMain
                      ? AppColors.onSurface
                      : AppColors.onSurfaceVariant,
                ),
              ),
            ),
          )
        else
          const SizedBox(width: 20),
        // Main task: gold accent dot → reads as a primary row.
        if (isMain) ...[
          Container(
            width: 7,
            height: 7,
            decoration: const BoxDecoration(
              color: AppColors.gold,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
        ],
        // "SUBTASK" badge, always visible before the title.
        if (!isMain) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: AppColors.gold.withValues(alpha: 0.4)),
            ),
            child: Text(
              'SUBTASK',
              style: AppTextStyles.dataSm.copyWith(
                fontSize: 9,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
                color: AppColors.gold,
              ),
            ),
          ),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(
            node.task.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: isMain
                ? AppTextStyles.labelMd.copyWith(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.onSurface,
                  )
                : AppTextStyles.bodySm.copyWith(
                    fontWeight: FontWeight.w500,
                    color: AppColors.onSurfaceVariant,
                  ),
          ),
        ),
        if (widget.movedLabelFor?.call(node.task) case final moved?) ...[
          const SizedBox(width: 6),
          Flexible(child: MovedTaskBadge(label: moved)),
        ],
        // Subtask count + branch indicator beside a parent's name.
        if (node.hasChildren) ...[
          const SizedBox(width: 6),
          Icon(
            Icons.account_tree_outlined,
            size: 12,
            color: AppColors.onSurfaceVariant,
          ),
          const SizedBox(width: 2),
          Text(
            '${node.children.length}',
            style: AppTextStyles.dataSm.copyWith(
              fontWeight: FontWeight.w700,
              color: AppColors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  /// Every active (not rejected) assignee, lead first: "Mahmoud +1" with
  /// overlapping avatars; hover/long-press lists everyone. Previously only the FIRST row's name was shown, so a person added
  /// later (e.g. cascaded from the main task) never appeared in the table.
  Widget _assigneeCell(TaskModel t) {
    final active = t.assignees.where((a) => a.response != 'rejected').toList()
      ..sort((a, b) => (b.isLead ? 1 : 0) - (a.isLead ? 1 : 0));
    if (active.isEmpty) {
      return Text('—', style: AppTextStyles.bodySm);
    }
    final first = active.first.fullName;
    final label = active.length == 1 ? first : '$first +${active.length - 1}';
    final shown = active.take(3).toList();
    return Tooltip(
      // Montage has no accept/reject step, so nobody is shown as "pending".
      message: active.map((a) => a.fullName).join('\n'),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 20.0 + (shown.length - 1) * 12,
            height: 20,
            child: Stack(
              children: [
                for (var i = 0; i < shown.length; i++)
                  Positioned(
                    left: i * 12.0,
                    child: TAvatar(name: shown[i].fullName, size: 20),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySm,
            ),
          ),
        ],
      ),
    );
  }

  /// Parent rows show NESTED rollup (children-based); leaves show their own
  /// progress. Display only — no DB write, global trigger untouched.
  Widget _progressCell(TaskTreeNode node) {
    final pct =
        (node.hasChildren
                ? nestedProgress(node)
                : node.task.completionPercentage.toDouble())
            .round();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 44,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: (pct / 100).clamp(0.0, 1.0),
              minHeight: 4,
              backgroundColor: AppColors.outlineVariant,
              color: AppColors.gold,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Text('$pct%', style: AppTextStyles.dataSm),
      ],
    );
  }

  Widget _actionsCell(TaskTreeNode node) {
    final t = node.task;
    final canAddChild = canNestUnder(node.depth);
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_horiz, size: 18, color: AppColors.onSurfaceVariant),
      padding: EdgeInsets.zero,
      onSelected: (v) {
        switch (v) {
          case 'open':
            widget.onRowTap(t.id);
          case 'subtask':
            // Optimistically open the parent so the new child is visible after
            // the reload.
            setState(() => _expanded.add(node.id));
            widget.onCreateSubtask?.call(t, node.depth);
          case 'move':
            widget.onMove?.call(t);
          case 'delete':
            widget.onDelete?.call(t, node.descendantCount);
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'open', child: Text('Open details')),
        if (widget.onCreateSubtask != null)
          PopupMenuItem(
            value: 'subtask',
            enabled: canAddChild,
            child: Text(
              canAddChild
                  ? 'Create subtask'
                  : 'Create subtask (max depth $kMaxTaskDepth)',
            ),
          ),
        if (widget.onMove != null)
          PopupMenuItem(
            value: 'move',
            child: Text(
              t.parentTaskId == null
                  ? 'Move under a parent'
                  : 'Move / make main task',
            ),
          ),
        if (widget.onDelete != null)
          const PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
    );
  }

  Widget _muted(String s) =>
      Text(s, style: AppTextStyles.dataSm.copyWith(color: AppColors.outline));

  String _dateShort(String iso) {
    final d = DateTime.tryParse(iso);
    return d == null ? '—' : d.toLocal().toString().split(' ').first;
  }

  Widget _empty() {
    return Padding(
      padding: const EdgeInsets.all(48),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_tree_outlined,
              size: 40,
              color: AppColors.outlineVariant,
            ),
            const SizedBox(height: 12),
            Text('No tasks yet', style: AppTextStyles.labelMd),
          ],
        ),
      ),
    );
  }

  Color _statusColor(String status) {
    switch (status) {
      case movedGroupKey:
        return AppColors.statusInProgress;
      case 'in_progress':
        return AppColors.statusInProgress;
      case 'employee_done':
        return AppColors.statusMedium;
      case 'changes_requested':
        return AppColors.statusHigh;
      case 'client_approved':
      case 'completed':
        return AppColors.statusDone;
      case 'client_rejected':
        return AppColors.error;
      case 'on_hold':
        return AppColors.outline;
      default:
        return AppColors.statusTodo;
    }
  }
}

/// Draws the hierarchy guide for one indent cell: a vertical trunk the full
/// height, and — on the node's own level ([branch] = true) — a horizontal
/// connector into the row. Stacked rows line their trunks up into a continuous
/// vertical line, ClickUp-style.
class _GuidePainter extends CustomPainter {
  _GuidePainter({required this.color, required this.branch});
  final Color color;
  final bool branch;

  static const double _x = 9.0; // trunk x inside the 22px indent cell

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    final midY = size.height / 2;
    canvas.drawLine(const Offset(_x, 0), Offset(_x, size.height), p);
    if (branch) {
      canvas.drawLine(Offset(_x, midY), Offset(size.width, midY), p);
    }
  }

  @override
  bool shouldRepaint(covariant _GuidePainter old) =>
      old.color != color || old.branch != branch;
}
