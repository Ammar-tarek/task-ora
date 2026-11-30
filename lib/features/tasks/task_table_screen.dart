// lib/features/tasks/task_table_screen.dart
// Role-aware Notion-style database table.
// Shown columns and available actions depend on admin / manager / employee / client.

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/utils/load_token.dart';
import 'package:provider/provider.dart';
import '../../core/auth/auth_notifier.dart';
import '../../core/providers/team_filter_notifier.dart';
import '../../core/providers/workspace_scope_notifier.dart';
import '../../core/repositories/task_repository.dart';
import '../../core/models/task_model.dart';
import '../../core/utils/task_permissions.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/notion_table.dart';
import '../../core/constants/departments.dart';
import '../../core/widgets/team_filter_chip.dart';
import 'task_detail_sheet.dart';
import 'montage/montage_task_table.dart';
import 'montage/montage_task_actions.dart';

class TaskTableScreen extends StatefulWidget {
  const TaskTableScreen({super.key});
  @override
  State<TaskTableScreen> createState() => _TaskTableScreenState();
}

class _TaskTableScreenState extends State<TaskTableScreen>
    with SingleTickerProviderStateMixin {
  List<TaskModel> _tasks = [];
  // Discards a load's result if the workspace/department changed meanwhile.
  final _loadTok = LoadToken();
  bool _loading = true;
  String? _error;
  String _filter = 'All';

  // Column visibility ("Manage Columns"). Built ONCE into _columns so toggles
  // stick (the old getter rebuilt fresh columns each build → toggles reset).
  // Hidden column keys are saved per device and apply across all teams.
  List<NotionColumn>? _columns;
  Set<String> _hiddenCols = {};
  static const _colPrefsKey = 'task_table_hidden_cols';

  TaskPermissions? _perms;
  TeamFilterNotifier? _teamFilter;
  WorkspaceScopeNotifier? _scope;


  late AnimationController _pageAnim;
  late Animation<double> _pageFade;
  late Animation<Offset> _pageSlide;

  static const _statusFilters = [
    'All',
    'To Do',
    'In Progress',
    'Pending Review',
    'Changes Requested',
    'Client Approved',
    'Client Rejected',
    'Completed',
    'On Hold',
  ];
  static const _statusMap = <String, String>{
    'To Do': 'not_started',
    'In Progress': 'in_progress',
    'Pending Review': 'employee_done',
    'Changes Requested': 'changes_requested',
    'Client Approved': 'client_approved',
    'Client Rejected': 'client_rejected',
    'Completed': 'completed',
    'On Hold': 'on_hold',
  };

  @override
  void initState() {
    super.initState();
    _pageAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _pageFade = CurvedAnimation(parent: _pageAnim, curve: Curves.easeOut);
    _pageSlide = Tween<Offset>(
      begin: const Offset(0, 0.03),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _pageAnim, curve: Curves.easeOut));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _scope = context.read<WorkspaceScopeNotifier>()..addListener(_onTeamChange);
      _teamFilter = context.read<TeamFilterNotifier>()
        ..loadTeams()
        ..addListener(_onTeamChange);
      await _loadHiddenCols();
      _load();
    });
  }

  @override
  void dispose() {
    _scope?.removeListener(_onTeamChange);
    _teamFilter?.removeListener(_onTeamChange);
    _pageAnim.dispose();
    super.dispose();
  }

  void _onTeamChange() {
    if (mounted) _load(animate: false);
  }

  List<TaskModel> get _filtered {
    if (_filter == 'All') return _tasks;
    final key = _statusMap[_filter] ?? '';
    return _tasks.where((t) => t.status == key).toList();
  }

  // ── Role-based columns ────────────────────────────────────────────────────

  Future<void> _loadHiddenCols() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_colPrefsKey);
      if (saved != null) _hiddenCols = saved.toSet();
    } catch (_) {}
  }

  Future<void> _persistColumns() async {
    final cols = _columns;
    if (cols == null) return;
    // Source of truth = which keys the user turned OFF. 'title' always stays on.
    _hiddenCols = cols
        .where((c) => !c.visible && c.key != 'title')
        .map((c) => c.key)
        .toSet();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_colPrefsKey, _hiddenCols.toList());
    } catch (_) {}
  }

  /// Force each column's visibility to match [_hiddenCols]. Applied on every
  /// build so the saved choice is authoritative and never reset by a rebuild.
  List<NotionColumn> _applyHidden(List<NotionColumn> cols) {
    for (final c in cols) {
      c.visible = c.key == 'title' || !_hiddenCols.contains(c.key);
    }
    return cols;
  }

  List<NotionColumn> _buildColumns() {
    final p = _perms;
    // Marketing workspace hides Priority / Progress / Cost columns (team request).
    final isMarketing =
        _scope?.effectiveDepartment == Department.marketing;
    // Employees see "Assigned By" (who assigned) instead of "Assignee".
    final isEmployee = p?.profile.isEmployee ?? false;
    final cols = <NotionColumn>[
      NotionColumn(
        key: 'title',
        label: 'Task',
        icon: Icons.text_fields,
        flex: 3,
      ),
      NotionColumn(
        key: 'status',
        label: 'Status',
        icon: Icons.circle_outlined,
        flex: 2,
      ),
      if (!isMarketing && p?.canSeePriority != false)
        NotionColumn(
          key: 'priority',
          label: 'Priority',
          icon: Icons.flag_outlined,
          flex: 2,
        ),
      // Employees: Deadline first, then "Assigned By" (who assigned it to them).
      // Managers/admins keep the normal Assignee then Due order.
      if (isEmployee) ...[
        NotionColumn(
          key: 'due',
          label: 'Deadline',
          icon: Icons.calendar_today_outlined,
          flex: 2,
        ),
        NotionColumn(
          key: 'assigned_by',
          label: 'Assigned By',
          icon: Icons.person_pin_outlined,
          flex: 2,
        ),
      ] else ...[
        if (p?.canSeeAssignees != false)
          NotionColumn(
            key: 'assignee',
            label: 'Assignee',
            icon: Icons.person_outline,
            flex: 2,
          ),
        NotionColumn(
          key: 'due',
          label: 'Due',
          icon: Icons.calendar_today_outlined,
          flex: 2,
        ),
      ],
      if (!isMarketing && p?.canSeeProgress != false)
        NotionColumn(
          key: 'progress',
          label: 'Progress',
          icon: Icons.trending_up,
          flex: 2,
        ),
      if (!isMarketing && p?.canSeeCost == true)
        NotionColumn(
          key: 'cost',
          label: 'Cost / Price',
          icon: Icons.monetization_on_outlined,
          flex: 2,
        ),
      if (p?.canSeeComments == true)
        NotionColumn(
          key: 'comments',
          label: 'Comments',
          icon: Icons.comment_outlined,
          flex: 1,
        ),
      if (p?.canSeeEditHistory == true)
        NotionColumn(
          key: 'edited',
          label: 'Last Edited',
          icon: Icons.edit_outlined,
          flex: 2,
        ),
    ];
    // Apply saved hidden-column choices. 'title' always stays visible.
    for (final c in cols) {
      c.visible = c.key == 'title' || !_hiddenCols.contains(c.key);
    }
    return cols;
  }

  // ── Load ─────────────────────────────────────────────────────────────────

  Future<void> _load({bool animate = true}) async {
    final tok = _loadTok.begin();
    if (animate) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final profile = context.read<AuthNotifier>().profile;
      _perms = profile != null ? TaskPermissions(profile) : null;
      // Rebuild the column SET each load so it reacts to the workspace/role
      // (e.g. Marketing hides Priority/Progress/Cost once the scope resolves).
      // The user's show/hide TOGGLES still persist — they live in _hiddenCols
      // and are re-applied by _applyHidden, not in the column objects.
      _columns = _buildColumns();

      // Authoritative workspace scope (see task_board_screen): an active
      // department never maps to null ("show all"); unresolved → sentinel → none.
      final scope = context.read<WorkspaceScopeNotifier>();
      String? overrideTeamId;
      if (profile?.isAdmin == true) {
        overrideTeamId = scope.taskScopeTeamId;
      }

      final data = profile != null
          ? await TaskRepository.fetchTasksForProfile(
              profile,
              overrideTeamId: overrideTeamId,
            )
          : <TaskModel>[];
      if (mounted && !_loadTok.isStale(tok)) {
        setState(() {
          _tasks = data;
          _loading = false;
        });
        if (animate) _pageAnim.forward(from: 0);
      }
    } catch (e) {
      if (mounted && !_loadTok.isStale(tok)) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  // ── Row builder ───────────────────────────────────────────────────────────

  List<NotionRow> _buildRows() {
    final isMobile = MediaQuery.of(context).size.width < 600;
    final titleStyle = isMobile
        ? AppTextStyles.labelMd.copyWith(fontSize: 11)
        : AppTextStyles.labelMd;
    final dataStyle = isMobile
        ? AppTextStyles.dataSm.copyWith(fontSize: 10)
        : AppTextStyles.dataSm;
    final bodyStyle = isMobile
        ? AppTextStyles.bodySm.copyWith(fontSize: 10)
        : AppTextStyles.bodySm;
    final avatarSize = isMobile ? 16.0 : 20.0;

    return _filtered.map((t) {
      final Map<String, Widget> cells = {
        'title': Text(
          t.title,
          style: titleStyle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        'status': TStatusChip(
          label: t.statusLabel,
          color: _statusColor(t.status),
        ),
        if (_perms?.canSeePriority != false)
          'priority': TPriorityBadge(priority: t.priorityLabel),
        if (_perms?.canSeeAssignees != false)
          'assignee': Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TAvatar(name: t.leadAssigneeName, size: avatarSize),
              SizedBox(width: isMobile ? 3 : 5),
              Flexible(
                child: Text(
                  t.leadAssigneeName,
                  style: bodyStyle,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        'due': Text(t.dueDateDisplay, style: dataStyle),
        if (_perms?.profile.isEmployee == true)
          'assigned_by': Text(
            t.assignedByName,
            style: bodyStyle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        if (_perms?.canSeeProgress != false)
          'progress': Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: isMobile ? 24 : 36,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: t.completionPercentage / 100,
                    minHeight: isMobile ? 3 : 4,
                    backgroundColor: AppColors.outlineVariant,
                    color: AppColors.gold,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '${t.completionPercentage}%',
                style: dataStyle.copyWith(fontSize: isMobile ? 9 : 10),
              ),
            ],
          ),
        if (_perms?.canSeeCost == true)
          'cost': Text(
            t.cost != null ? 'EGP ${t.cost!.toStringAsFixed(2)}' : '—',
            style: dataStyle.copyWith(color: AppColors.gold),
          ),
        if (_perms?.canSeeComments == true)
          'comments': _CommentsCountBadge(count: t.comments.length),
        if (_perms?.canSeeEditHistory == true)
          'edited': Text(
            t.editLogs.isNotEmpty ? t.editLogs.first.editorName : '—',
            style: dataStyle,
            overflow: TextOverflow.ellipsis,
          ),
      };
      // A rejected task awaiting reassignment is shown RED to managers/admins.
      final flagRed =
          (_perms?.profile.isAdminOrManager ?? false) && t.needsReassignment;
      return NotionRow(
        id: t.id,
        cells: cells,
        accentColor: flagRed ? AppColors.error.withValues(alpha: 0.12) : null,
      );
    }).toList();
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'in_progress':
        return AppColors.statusInProgress;
      case 'employee_done':
        return AppColors.statusMedium;
      case 'changes_requested':
        return AppColors.statusHigh;
      case 'client_approved':
        return AppColors.statusDone;
      case 'client_rejected':
        return AppColors.error;
      case 'completed':
        return AppColors.statusDone;
      case 'on_hold':
        return AppColors.outline;
      default:
        return AppColors.statusTodo;
    }
  }

  // ── BUILD ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Authoritative, LIVE Montage detection: the active workspace department.
    // Computed in build (via watch) — not cached in _load — so it is correct
    // regardless of load timing or the shell keeping this screen alive. No
    // team-filter chip needed; entering the Montage workspace is enough.
    final isMontage = context
            .watch<WorkspaceScopeNotifier>()
            .effectiveDepartment ==
        Department.montage;
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Task Table'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          const TeamFilterChip(),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: AppColors.gold),
                  )
                : _error != null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.error_outline,
                          size: 40,
                          color: AppColors.outlineVariant,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Error loading tasks',
                          style: AppTextStyles.labelMd,
                        ),
                        const SizedBox(height: 8),
                        ElevatedButton(
                          onPressed: _load,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  )
                : FadeTransition(
                    opacity: _pageFade,
                    child: SlideTransition(
                      position: _pageSlide,
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            // Filter chips
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Row(
                                  children: _statusFilters
                                      .map(
                                        (f) => Padding(
                                          padding: const EdgeInsets.only(
                                            right: 6,
                                          ),
                                          child: ChoiceChip(
                                            label: Text(f),
                                            selected: _filter == f,
                                            onSelected: (_) =>
                                                setState(() => _filter = f),
                                            selectedColor: AppColors.primary,
                                            backgroundColor: AppColors
                                                .surfaceContainerLowest,
                                            labelStyle: AppTextStyles.bodySm
                                                .copyWith(
                                                  color: _filter == f
                                                      ? Colors.white
                                                      : AppColors.onSurface,
                                                  fontWeight: _filter == f
                                                      ? FontWeight.w600
                                                      : FontWeight.w400,
                                                ),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                              side: BorderSide(
                                                color: _filter == f
                                                    ? AppColors.primary
                                                    : AppColors.outlineVariant,
                                              ),
                                            ),
                                          ),
                                        ),
                                      )
                                      .toList(),
                                ),
                              ),
                            ),
                            // Table — Montage gets the ClickUp hierarchical
                            // table; every other team keeps NotionTable.
                            if (isMontage)
                              MontageTaskTable(
                                tasks: _filtered,
                                onRowTap: (id) =>
                                    _showDetailSheet(context, id),
                                onCreateMain: _montageCreateMain,
                                onCreateSubtask: _montageCreateSubtask,
                                onMove: _montageMove,
                                onDelete: _montageDelete,
                              )
                            else
                              NotionTable(
                              columns: _applyHidden(_columns ??= _buildColumns()),
                              onColumnsChanged: _persistColumns,
                              rows: _buildRows(),
                              onRowTap: (id) => _showDetailSheet(context, id),
                              onRowReorder: _perms?.canReorderTasks == true
                                  ? (orderedIds) {
                                      final reordered = <TaskModel>[];
                                      for (final id in orderedIds) {
                                        final match = _tasks.where(
                                          (t) => t.id == id,
                                        );
                                        if (match.isNotEmpty) {
                                          reordered.add(match.first);
                                        }
                                      }
                                      setState(() => _tasks = reordered);
                                    }
                                  : null,
                              emptyMessage: _filter == 'All'
                                  ? 'No tasks yet'
                                  : 'No $_filter tasks',
                              emptyIcon: Icons.task_outlined,
                            ),
                            const SizedBox(height: 40),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  void _showDetailSheet(BuildContext context, String id) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) =>
          TaskDetailSheet(taskId: id, onUpdated: () => _load(animate: false)),
    );
  }

  // ── Montage hierarchy actions (Montage workspace only) ─────────────────────
  // The Montage team id for the active workspace: admin → the selected
  // department team; scoped Montage user → their own team. No hardcoded id.
  String? get _montageTeamId {
    final scope = context.read<WorkspaceScopeNotifier>();
    final profile = context.read<AuthNotifier>().profile;
    return scope.activeDepartmentTeamId ?? profile?.teamId;
  }

  Future<void> _montageCreateMain() async {
    final profile = context.read<AuthNotifier>().profile;
    if (profile == null) return;
    final ok = await showCreateMontageTaskDialog(
      context,
      createdBy: profile.id,
      teamId: _montageTeamId,
    );
    if (ok) _load(animate: false);
  }

  Future<void> _montageCreateSubtask(TaskModel parent, int depth) async {
    final profile = context.read<AuthNotifier>().profile;
    if (profile == null) return;
    final ok = await showCreateMontageTaskDialog(
      context,
      createdBy: profile.id,
      teamId: parent.teamId ?? _montageTeamId,
      parentId: parent.id,
      parentTitle: parent.title,
    );
    if (ok) _load(animate: false);
  }

  Future<void> _montageMove(TaskModel task) async {
    final profile = context.read<AuthNotifier>().profile;
    if (profile == null) return;
    final changed = await showMoveToParentDialog(
      context,
      task: task,
      allMontageTasks: _tasks,
      editedBy: profile.id,
    );
    if (changed) _load(animate: false);
  }

  Future<void> _montageDelete(TaskModel task, int descendantCount) async {
    final deleted = await confirmDeleteMontageTask(
      context,
      task: task,
      descendantCount: descendantCount,
    );
    if (deleted) _load(animate: false);
  }
}

// ─────────────────────────────────────────────────────────────────────────────

class _CommentsCountBadge extends StatelessWidget {
  final int count;
  const _CommentsCountBadge({required this.count});

  @override
  Widget build(BuildContext context) {
    if (count == 0) return Text('—', style: AppTextStyles.bodySm);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.comment_outlined,
          size: 13,
          color: AppColors.onSurfaceVariant,
        ),
        const SizedBox(width: 3),
        Text('$count', style: AppTextStyles.dataSm),
      ],
    );
  }
}
