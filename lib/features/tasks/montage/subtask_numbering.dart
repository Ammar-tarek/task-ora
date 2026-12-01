// lib/features/tasks/montage/subtask_numbering.dart
// Montage subtask auto-numbering (`<Parent> R<n>`): the team names reels under
// a main task as "TK R1", "TK R2", … — typed by hand until now. These pure
// helpers find the next free number among the existing siblings so the create
// dialog can fill it in (and create several in one go).

class SubtaskNumbering {
  SubtaskNumbering._();

  /// Trailing `R<n>` (also `R <n>`, `r<n>`) at the end of a title.
  static final RegExp _trailing = RegExp(
    r'(?:^|\s)R\s*(\d+)\s*$',
    caseSensitive: false,
  );

  /// The reel number at the end of [title], or null when it has none.
  static int? numberOf(String title) {
    final m = _trailing.firstMatch(title.trim());
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// Next number after the highest one among [siblingTitles] (1 when none).
  /// Uses the highest — not the count — so gaps (a deleted R3) never cause a
  /// duplicate number.
  static int next(Iterable<String> siblingTitles) {
    var max = 0;
    for (final t in siblingTitles) {
      final n = numberOf(t);
      if (n != null && n > max) max = n;
    }
    return max + 1;
  }

  /// `<base> R<n>`, e.g. "TK R6". [base] is the parent task's title.
  static String title(String base, int n) => '${base.trim()} R$n';

  /// Titles for [count] consecutive subtasks starting at [start].
  static List<String> titles(String base, int start, int count) => [
    for (var i = 0; i < count; i++) title(base, start + i),
  ];
}
