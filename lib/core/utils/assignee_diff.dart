// lib/core/utils/assignee_diff.dart
// Pure diff between a task's current assignees and the list the manager just
// saved. Replaces the old "delete everyone, re-insert everyone" save, which
// reset every employee's accept (back to pending), wiped their submit, and
// re-sent "task assigned" to everybody on EVERY save of the task form.
//
// Rules:
//  • people no longer selected        → removed
//  • newly selected people            → added (pending, notified)
//  • people still selected            → untouched (keep accept / submit /
//                                        reject flag / inherited marker)
//  • lead = first selected person     → only flagged when it changes

class AssigneeDiff {
  final List<String> added; // in selection order
  final List<String> removed;
  final String? lead; // desired lead (first selected), null when none
  final bool leadChanged;

  const AssigneeDiff({
    required this.added,
    required this.removed,
    required this.lead,
    required this.leadChanged,
  });

  bool get isEmpty => added.isEmpty && removed.isEmpty && !leadChanged;

  /// [current]: profile id → is_lead for the rows on the task now.
  /// [desired]: the saved selection, in order (first = lead).
  static AssigneeDiff compute(Map<String, bool> current, List<String> desired) {
    final want = <String>[];
    for (final id in desired) {
      if (id.isNotEmpty && !want.contains(id)) want.add(id);
    }
    final lead = want.isEmpty ? null : want.first;
    final currentLead = current.entries
        .where((e) => e.value)
        .map((e) => e.key)
        .firstOrNull;
    return AssigneeDiff(
      added: [
        for (final id in want)
          if (!current.containsKey(id)) id,
      ],
      removed: [
        for (final id in current.keys)
          if (!want.contains(id)) id,
      ],
      lead: lead,
      leadChanged: lead != null && lead != currentLead,
    );
  }
}
