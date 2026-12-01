// lib/features/team/employee_performance_screen.dart
// Read-only employee performance hub: overview counts, task history, and
// rejected-assignment audit history. All reads are RLS-scoped to the viewer.
// (Monthly attendance and deductions were removed with the Attendance and
// Penalties features.)

import 'package:flutter/material.dart';
import '../../core/repositories/task_repository.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_time.dart';
import 'team_performance_repository.dart';

class EmployeePerformanceScreen extends StatefulWidget {
  final TeamMember member;
  const EmployeePerformanceScreen({super.key, required this.member});

  @override
  State<EmployeePerformanceScreen> createState() => _EmployeePerformanceScreenState();
}

class _EmployeePerformanceScreenState extends State<EmployeePerformanceScreen> {
  bool _loading = true;
  // Everything loaded for this employee; the month filter is applied on top.
  List<EmployeeTaskRow> _allRows = [];
  List<AssignmentRejection> _allRejections = []; // durable history (audit log)

  static DateTime _monthOf(DateTime d) => DateTime(d.year, d.month);
  static DateTime _addMonths(DateTime m, int delta) => DateTime(m.year, m.month + delta);
  static const _monthNames = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];
  static String _monthLabel(DateTime m) => '${_monthNames[m.month - 1]} ${m.year}';

  /// Selected month (first day). null = "All time". Defaults to this month.
  DateTime? _month = _monthOf(AppTime.now());

  // Month-scoped views — every card and section below reads these.
  List<EmployeeTaskRow> get _rows => TeamPerformanceRepository.rowsInMonth(_allRows, _month);
  List<AssignmentRejection> get _rejections =>
      TeamPerformanceRepository.rejectionsInMonth(_allRejections, _month);
  EmployeeTaskSummary get _summary => TeamPerformanceRepository.summarize(_rows);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadAll());
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    final id = widget.member.id;
    final tasks = await TaskRepository.fetchTasksAssignedTo(id);
    final rejections = await TeamPerformanceRepository.fetchAssignmentRejections(id);
    final rows = TeamPerformanceRepository.rowsFor(tasks, id);
    if (!mounted) return;
    setState(() {
      _allRows = rows;
      _allRejections = rejections;
      _loading = false;
    });
  }

  /// Opens a list of months (newest first, covering every month that has data
  /// plus the last 12) with an "All time" option on top.
  Future<void> _pickMonth() async {
    final now = _monthOf(AppTime.now());
    final months = <DateTime>{
      for (var i = -1; i < 12; i++) _addMonths(now, -i),
      for (final r in _allRows)
        if (r.task.monthAnchor != null) r.task.monthAnchor!,
      for (final r in _allRejections)
        if (r.month != null) r.month!,
      ?_month,
    }.toList()
      ..sort((a, b) => b.compareTo(a));

    int countFor(DateTime m) => TeamPerformanceRepository.rowsInMonth(_allRows, m).length;

    final picked = await showModalBottomSheet<_MonthChoice>(
      context: context,
      backgroundColor: AppColors.surfaceContainerLowest,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.6),
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: const Icon(Icons.all_inclusive, size: 20),
                title: const Text('All time'),
                trailing: Text('${_allRows.length}', style: AppTextStyles.bodySm),
                selected: _month == null,
                selectedColor: AppColors.gold,
                onTap: () => Navigator.pop(ctx, const _MonthChoice(null)),
              ),
              const Divider(height: 1),
              for (final m in months)
                ListTile(
                  leading: Icon(
                    m == now ? Icons.today : Icons.calendar_month_outlined,
                    size: 20,
                  ),
                  title: Text(_monthLabel(m)),
                  trailing: Text('${countFor(m)}', style: AppTextStyles.bodySm),
                  selected: m == _month,
                  selectedColor: AppColors.gold,
                  onTap: () => Navigator.pop(ctx, _MonthChoice(m)),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) setState(() => _month = picked.month);
  }

  // ── Month selector bar ─────────────────────────────────────────────────────
  Widget _monthBar() {
    final m = _month;
    final isCurrent = m != null && m == _monthOf(AppTime.now());
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_left),
            tooltip: 'Previous month',
            onPressed: m == null ? null : () => setState(() => _month = _addMonths(m, -1)),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _pickMonth,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.calendar_month_outlined, size: 18, color: AppColors.gold),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        m == null ? 'All time' : _monthLabel(m),
                        style: AppTextStyles.labelMd,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: 6),
                      Text('· This month',
                          style: AppTextStyles.bodySm.copyWith(
                              color: AppColors.onSurfaceVariant, fontSize: 11)),
                    ],
                    const SizedBox(width: 4),
                    const Icon(Icons.arrow_drop_down, size: 20),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_right),
            tooltip: 'Next month',
            onPressed: m == null ? null : () => setState(() => _month = _addMonths(m, 1)),
          ),
        ],
      ),
    );
  }

  String get _periodSuffix => _month == null ? '' : ' in ${_monthLabel(_month!)}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(title: Text(widget.member.name)),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppColors.gold))
          : RefreshIndicator(
              color: AppColors.gold,
              onRefresh: _loadAll,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _monthBar(),
                  const SizedBox(height: 12),
                  _overview(),
                  const SizedBox(height: 20),
                  _sectionTitle('TASK HISTORY'),
                  const SizedBox(height: 8),
                  _taskHistory(),
                  const SizedBox(height: 20),
                  _sectionTitle('REJECTED ASSIGNMENTS'),
                  const SizedBox(height: 8),
                  _rejectionsSection(),
                  const SizedBox(height: 24),
                ],
              ),
            ),
    );
  }

  Widget _sectionTitle(String t) =>
      Align(alignment: Alignment.centerLeft, child: Text(t, style: AppTextStyles.labelCaps));

  // ── A. Overview ─────────────────────────────────────────────────────────────
  Widget _overview() {
    final s = _summary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.member.name, style: AppTextStyles.headlineSm),
          Text(widget.member.role,
              style: AppTextStyles.bodySm.copyWith(color: AppColors.onSurfaceVariant)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _stat('Assigned', s.assigned, AppColors.gold),
              _stat('In Progress', s.inProgress, AppColors.statusInProgress),
              _stat('Awaiting Review', s.awaitingReview, AppColors.statusMedium),
              _stat('Completed', s.completed, AppColors.statusDone),
              _stat('Changes Requested', s.changesRequested, AppColors.statusHigh),
              _stat('Awaiting Acceptance', s.awaitingAcceptance, AppColors.statusInProgress),
              // Rejections come from the durable audit log (the assignee row is
              // removed on reject), so this reflects full history, not live rows.
              _stat('Assignment Rejected', _rejections.length, AppColors.error),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stat(String label, int value, Color color) {
    return Container(
      width: 104,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('$value', style: AppTextStyles.dataLg.copyWith(color: color, fontSize: 22)),
          Text(label, style: AppTextStyles.bodySm.copyWith(fontSize: 11)),
        ],
      ),
    );
  }

  // ── B. Task history (grouped, single bucket each) ───────────────────────────
  Widget _taskHistory() {
    final rowsAll = _rows;
    if (rowsAll.isEmpty) return _empty('No tasks assigned$_periodSuffix');
    const groups = [
      ('awaiting_acceptance', 'Awaiting Acceptance'),
      ('awaiting_review', 'Awaiting Review'),
      ('in_progress', 'In Progress'),
      ('changes_requested', 'Changes Requested'),
      ('completed', 'Approved / Completed'),
      ('other', 'Other'),
    ];
    final widgets = <Widget>[];
    for (final g in groups) {
      final rows = rowsAll.where((r) => r.bucket == g.$1).toList();
      if (rows.isEmpty) continue;
      widgets.add(Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: Text('${g.$2} (${rows.length})',
            style: AppTextStyles.labelMd.copyWith(color: AppColors.onSurfaceVariant)),
      ));
      widgets.addAll(rows.map(_taskTile));
    }
    return Column(children: widgets);
  }

  Widget _taskTile(EmployeeTaskRow r) {
    final t = r.task;
    final rejected = r.response == 'rejected';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(t.title, style: AppTextStyles.labelMd)),
              TStatusChip(label: t.statusLabel, color: AppColors.secondary),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Text('Due ${t.dueDateDisplay}',
                  style: AppTextStyles.bodySm.copyWith(color: AppColors.onSurfaceVariant)),
              const Spacer(),
              // Assignment response (distinct from the review status chip above).
              if (r.response != null && r.response != 'accepted')
                Text(
                  rejected ? 'Assignment rejected' : 'Awaiting acceptance',
                  style: AppTextStyles.bodySm.copyWith(
                    color: rejected ? AppColors.error : AppColors.statusInProgress,
                    fontSize: 11,
                  ),
                ),
            ],
          ),
          if (rejected && (r.responseReason ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Reason: ${r.responseReason}',
                style: AppTextStyles.bodySm.copyWith(color: AppColors.error, fontSize: 11)),
          ],
        ],
      ),
    );
  }

  // ── B2. Rejected assignments (durable history from audit log) ───────────────
  Widget _rejectionsSection() {
    final rejections = _rejections;
    if (rejections.isEmpty) return _empty('No rejected assignments$_periodSuffix');
    return Column(
      children: rejections.map((r) => Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.error.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(r.taskTitle, style: AppTextStyles.labelMd)),
                    Text(
                      r.at.length >= 16 ? r.at.substring(0, 16).replaceFirst('T', ' ') : r.at,
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.onSurfaceVariant, fontSize: 11),
                    ),
                  ],
                ),
                if (r.reason.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text('Reason: ${r.reason}',
                      style: AppTextStyles.bodySm.copyWith(color: AppColors.error)),
                ],
              ],
            ),
          )).toList(),
    );
  }

  Widget _empty(String msg) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: Text(msg, style: AppTextStyles.bodySm.copyWith(color: AppColors.onSurfaceVariant)),
        ),
      );
}

/// Bottom-sheet result wrapper so "All time" (null month) is distinguishable
/// from the sheet being dismissed (null result).
class _MonthChoice {
  final DateTime? month;
  const _MonthChoice(this.month);
}
