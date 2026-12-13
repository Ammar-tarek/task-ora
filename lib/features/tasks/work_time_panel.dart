// lib/features/tasks/work_time_panel.dart
// WORK TIME in task details: when work started / ended, a LIVE stopwatch while
// the employee is working, and every earlier round (before "changes
// requested", or before a hold) as history.
//
// Its own StatefulWidget so only this panel ticks every second — the rest of
// the task sheet (and any text field being edited) never rebuilds for it.

import 'dart:async';
import 'package:flutter/material.dart';

import '../../core/models/task_work_session.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/app_time.dart';

class WorkTimePanel extends StatefulWidget {
  const WorkTimePanel({
    super.key,
    required this.rounds,
    required this.status,
    this.clock,
    this.onEditRound,
  });

  /// ADMIN only: when set, each round gets a pencil to correct its start /
  /// end. Null for everyone else (no edit UI at all).
  final void Function(TaskWorkSession round)? onEditRound;

  /// All rounds of the task (any order).
  final List<TaskWorkSession> rounds;

  /// The task status (to tell on hold / submitted / waiting to start apart).
  final String status;

  /// Current UTC time; injectable for tests. Defaults to the real clock.
  final DateTime Function()? clock;

  @override
  State<WorkTimePanel> createState() => _WorkTimePanelState();
}

class _WorkTimePanelState extends State<WorkTimePanel> {
  Timer? _ticker;

  bool get _running => widget.rounds.any((r) => r.isOpen);

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant WorkTimePanel old) {
    super.didUpdateWidget(old);
    _syncTicker();
  }

  void _syncTicker() {
    if (_running && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!_running) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  ({String label, IconData icon, Color color}) _stateStyle(WorkClockState s) {
    switch (s) {
      case WorkClockState.working:
        return (
          label: 'Working now',
          icon: Icons.timer_outlined,
          color: AppColors.statusInProgress,
        );
      case WorkClockState.onHold:
        return (
          label: 'On hold',
          icon: Icons.pause_circle_outline,
          color: AppColors.statusMedium,
        );
      case WorkClockState.submitted:
        return (
          label: 'Submitted — waiting for review',
          icon: Icons.outbox_outlined,
          color: AppColors.statusDone,
        );
      case WorkClockState.completed:
        return (
          label: 'Completed',
          icon: Icons.verified_outlined,
          color: AppColors.statusDone,
        );
      case WorkClockState.notStarted:
        return (
          label: widget.status == 'changes_requested'
              ? 'Changes requested — press Start Work Again'
              : 'Not started — press Start Work',
          icon: Icons.play_circle_outline,
          color: AppColors.onSurfaceVariant,
        );
    }
  }

  Color _reasonColor(TaskWorkSession r) {
    if (r.isOpen) return AppColors.statusInProgress;
    switch (r.endReason) {
      case 'on_hold':
        return AppColors.statusMedium;
      case 'completed':
      case 'submitted':
        return AppColors.statusDone;
      default:
        return AppColors.onSurfaceVariant;
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = (widget.clock ?? DateTime.now)().toUtc();
    final rounds = TaskWorkSession.newestFirst(widget.rounds);
    final state = TaskWorkSession.stateFor(widget.status, widget.rounds);
    final st = _stateStyle(state);
    final current = rounds.isEmpty ? null : rounds.first;
    final history = rounds.length > 1
        ? rounds.sublist(1)
        : const <TaskWorkSession>[];
    final total = TaskWorkSession.totalAt(widget.rounds, now);
    // The task's ORIGINAL start: a change request continues the same work,
    // so "Start" never moves to the restart time (rounds stay in history).
    final first = rounds.isEmpty ? null : rounds.last;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('WORK TIME', style: AppTextStyles.labelCaps),
            const Spacer(),
            if (rounds.isNotEmpty)
              Text(
                'Total ${TaskWorkSession.formatDuration(total)}'
                '${rounds.length > 1 ? ' · ${rounds.length} rounds' : ''}',
                style: AppTextStyles.bodySm.copyWith(
                  color: AppColors.onSurfaceVariant,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: st.color.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: st.color.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (state == WorkClockState.working)
                    _PulseDot(color: st.color)
                  else
                    Icon(st.icon, size: 18, color: st.color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      st.label,
                      style: AppTextStyles.labelMd.copyWith(color: st.color),
                    ),
                  ),
                  if (current != null && rounds.length > 1)
                    Text(
                      'Round ${current.round}',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.onSurfaceVariant,
                      ),
                    ),
                  if (current != null && widget.onEditRound != null)
                    _editButton(current),
                ],
              ),
              if (current != null) ...[
                const SizedBox(height: 10),
                // Big stopwatch while working; final length otherwise. Counts
                // ALL rounds, so after a change request it continues from the
                // time already worked instead of restarting at 0.
                Text(
                  current.isOpen
                      ? TaskWorkSession.formatClock(total)
                      : TaskWorkSession.formatDuration(total),
                  style: AppTextStyles.dataLg.copyWith(
                    fontSize: current.isOpen ? 30 : 22,
                    color: current.isOpen ? st.color : AppColors.onSurface,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 10),
                _row(
                  Icons.play_circle_outline,
                  'Start',
                  '${first!.startIsEstimated ? '≈ ' : ''}'
                      '${TaskWorkSession.formatMoment(first.startedAt)}',
                  first.startedByName,
                ),
                const SizedBox(height: 4),
                _row(
                  current.endedOnHold
                      ? Icons.pause_circle_outline
                      : Icons.flag_outlined,
                  current.endedOnHold ? 'Held' : 'End',
                  current.isOpen
                      ? 'In progress…'
                      : TaskWorkSession.formatMoment(current.endedAt!),
                  current.isOpen ? null : current.endedByName,
                ),
                if (current.editedAt != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Times corrected by an admin '
                      '(${TaskWorkSession.formatMoment(current.editedAt!)})',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ),
                if (first.startIsEstimated)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '≈ start estimated from older task history',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppColors.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        if (history.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            'PREVIOUS ROUNDS',
            style: AppTextStyles.labelCaps.copyWith(fontSize: 10),
          ),
          const SizedBox(height: 6),
          for (final r in history)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              // Uniform border (Flutter cannot round a border whose sides
              // have different colours); the status colour is a stripe inside.
              decoration: BoxDecoration(
                color: AppColors.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.outlineVariant),
              ),
              child: Row(
                children: [
                  Container(
                    width: 3,
                    height: 18,
                    margin: const EdgeInsets.only(right: 8),
                    decoration: BoxDecoration(
                      color: _reasonColor(r),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  SizedBox(
                    width: 62,
                    child: Text(
                      'Round ${r.round}',
                      style: AppTextStyles.labelMd,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${r.startIsEstimated ? '≈ ' : ''}'
                      '${TaskWorkSession.formatMoment(r.startedAt)}  →  '
                      '${r.endedAt == null ? 'open' : TaskWorkSession.formatMoment(r.endedAt!)}',
                      style: AppTextStyles.bodySm,
                    ),
                  ),
                  _chip(r.endLabel, _reasonColor(r)),
                  const SizedBox(width: 8),
                  Text(
                    TaskWorkSession.formatDuration(r.durationAt(now)),
                    style: AppTextStyles.dataSm,
                  ),
                  if (widget.onEditRound != null) _editButton(r),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _editButton(TaskWorkSession r) => IconButton(
    tooltip: 'Edit start / end (admin)',
    visualDensity: VisualDensity.compact,
    iconSize: 18,
    icon: const Icon(Icons.edit_calendar_outlined),
    onPressed: r.id == null ? null : () => widget.onEditRound!(r),
  );

  Widget _chip(String text, Color c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: c.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: AppTextStyles.bodySm.copyWith(
        color: c,
        fontSize: 10,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _row(IconData icon, String label, String value, String? by) {
    return Row(
      children: [
        Icon(icon, size: 16, color: AppColors.gold),
        const SizedBox(width: 8),
        SizedBox(
          width: 40,
          child: Text(
            label,
            style: AppTextStyles.bodySm.copyWith(
              color: AppColors.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(text: value, style: AppTextStyles.bodyMd),
                if (by != null && by.isNotEmpty)
                  TextSpan(
                    text: '  · $by',
                    style: AppTextStyles.bodySm.copyWith(
                      color: AppColors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Softly pulsing dot = "the clock is running".
class _PulseDot extends StatefulWidget {
  const _PulseDot({required this.color});
  final Color color;

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
      child: Container(
        width: 12,
        height: 12,
        margin: const EdgeInsets.all(3),
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
    );
  }
}

/// ADMIN dialog: correct a round's start (and end, for a finished round).
/// Times are shown and entered in Egypt time. Returns (start, end) in UTC, or
/// null on cancel. The server re-validates everything (edit_work_session).
Future<(DateTime, DateTime?)?> showEditWorkRoundDialog(
  BuildContext context,
  TaskWorkSession round,
) {
  return showDialog<(DateTime, DateTime?)>(
    context: context,
    builder: (_) => _EditRoundDialog(round: round),
  );
}

class _EditRoundDialog extends StatefulWidget {
  const _EditRoundDialog({required this.round});
  final TaskWorkSession round;

  @override
  State<_EditRoundDialog> createState() => _EditRoundDialogState();
}

class _EditRoundDialogState extends State<_EditRoundDialog> {
  late DateTime _start = AppTime.cairo(widget.round.startedAt); // Cairo wall
  late DateTime? _end = widget.round.endedAt == null
      ? null
      : AppTime.cairo(widget.round.endedAt!);
  String? _error;

  Future<DateTime?> _pick(DateTime initial) async {
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(initial.year - 1),
      lastDate: AppTime.now(),
    );
    if (d == null || !mounted) return null;
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (t == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  DateTime _toUtc(DateTime cairo) => AppTime.fromCairoToUtc(
    cairo.year,
    cairo.month,
    cairo.day,
    cairo.hour,
    cairo.minute,
  );

  String _fmt(DateTime cairo) =>
      '${cairo.year}-${cairo.month.toString().padLeft(2, '0')}-'
      '${cairo.day.toString().padLeft(2, '0')}  ${AppTime.hm(cairo)}';

  void _save() {
    final now = AppTime.now();
    if (_start.isAfter(now)) {
      setState(() => _error = 'Start cannot be in the future.');
      return;
    }
    final end = _end;
    if (end != null && (end.isBefore(_start) || end.isAfter(now))) {
      setState(
        () => _error = 'End must be after the start and not in the future.',
      );
      return;
    }
    Navigator.pop(context, (_toUtc(_start), end == null ? null : _toUtc(end)));
  }

  Widget _field(String label, DateTime? value, VoidCallback? onTap) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.schedule, color: AppColors.gold),
    title: Text(label, style: AppTextStyles.bodySm),
    subtitle: Text(
      value == null ? 'Still running' : _fmt(value),
      style: AppTextStyles.bodyMd,
    ),
    trailing: onTap == null ? null : const Icon(Icons.edit_outlined, size: 18),
    onTap: onTap,
  );

  @override
  Widget build(BuildContext context) {
    final running = widget.round.endedAt == null;
    return AlertDialog(
      backgroundColor: AppColors.surfaceContainerLowest,
      title: Text('Edit round ${widget.round.round}'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _field('Start (Egypt time)', _start, () async {
              final v = await _pick(_start);
              if (v != null) setState(() => _start = v);
            }),
            _field(
              'End (Egypt time)',
              _end,
              running
                  ? null
                  : () async {
                      final v = await _pick(_end ?? _start);
                      if (v != null) setState(() => _end = v);
                    },
            ),
            if (running)
              Text(
                'This round is still running — it ends when the task is '
                'submitted or put on hold.',
                style: AppTextStyles.bodySm.copyWith(
                  color: AppColors.onSurfaceVariant,
                  fontSize: 11,
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: AppTextStyles.bodySm.copyWith(color: AppColors.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
