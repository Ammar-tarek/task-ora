// lib/features/tasks/moved_task_label.dart
// "Moved task" marker for tasks transferred to another department
// (handoff_task: team_id = receiving dept, handoff_from_team_id = sender).
//
//  • Sending department sees      → "Moved to Montage"  (read-only follow-up)
//  • Receiving department sees    → "From Marketing"
//  • Anyone else (admins)         → "Marketing → Montage"
// Pure + unit-tested; the widgets below only render it.

import 'package:flutter/material.dart';
import '../../core/models/task_model.dart';
import '../../core/theme/app_theme.dart';

class MovedTaskLabel {
  MovedTaskLabel._();

  /// True when [t] was transferred from another department.
  static bool isMoved(TaskModel t) => (t.handoffFromTeamId ?? '').isNotEmpty;

  /// True when [viewerTeamId]'s department sent [t] away (read-only for it).
  static bool movedAwayFrom(TaskModel t, String? viewerTeamId) =>
      isMoved(t) && viewerTeamId != null && t.handoffFromTeamId == viewerTeamId;

  /// Label for [t] from the point of view of [viewerTeamId], or null when the
  /// task was never moved. [teamName] maps a team id to its display name.
  static String? forViewer(
    TaskModel t,
    String? viewerTeamId,
    String Function(String? teamId) teamName,
  ) {
    if (!isMoved(t)) return null;
    final from = teamName(t.handoffFromTeamId);
    final to = teamName(t.teamId);
    if (viewerTeamId != null && viewerTeamId == t.handoffFromTeamId) {
      return 'Moved to $to';
    }
    if (viewerTeamId != null && viewerTeamId == t.teamId) {
      return 'From $from';
    }
    return '$from → $to';
  }
}

/// Small pill shown next to a moved task's title.
class MovedTaskBadge extends StatelessWidget {
  const MovedTaskBadge({super.key, required this.label, this.fontSize = 9});
  final String label;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    const c = AppColors.statusInProgress;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.swap_horiz, size: fontSize + 3, color: c),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySm.copyWith(
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
                color: c,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
