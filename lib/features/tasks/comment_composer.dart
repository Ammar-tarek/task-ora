// lib/features/tasks/comment_composer.dart
// Comment box of the task details sheet: tools row (link, visibility) on top,
// then the text field with the Send button right beside it.
//
// Why it is its own widget: in PHONE BROWSERS Flutter closes the keyboard on
// any touch outside the text field. Send used to count as "outside", so
// touching it closed the keyboard, the sheet moved and the button jumped away.
// TextFieldTapRegion makes the whole composer part of the field, and the
// composer scrolls itself fully into view whenever the keyboard opens.

import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';

class CommentComposer extends StatefulWidget {
  const CommentComposer({
    super.key,
    required this.controller,
    required this.sending,
    required this.onSend,
    required this.onInsertLink,
    this.isInternal = true,
    this.onToggleInternal,
  });

  final TextEditingController controller;
  final bool sending;
  final VoidCallback onSend;
  final VoidCallback onInsertLink;
  final bool isInternal;

  /// Null = the viewer may not choose the visibility (toggle hidden).
  final VoidCallback? onToggleInternal;

  @override
  State<CommentComposer> createState() => _CommentComposerState();
}

class _CommentComposerState extends State<CommentComposer>
    with WidgetsBindingObserver {
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focus.addListener(_revealSoon);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    super.dispose();
  }

  // Keyboard opened / resized.
  @override
  void didChangeMetrics() => _revealSoon();

  /// Scroll the whole composer (Send included) into view once the sheet has
  /// finished moving above the keyboard (KeyboardAwareSheet animates 120 ms).
  Future<void> _revealSoon() async {
    if (!_focus.hasFocus) return;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (!mounted || !_focus.hasFocus) return;
    await Scrollable.ensureVisible(
      context,
      duration: const Duration(milliseconds: 120),
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
  }

  @override
  Widget build(BuildContext context) {
    return TextFieldTapRegion(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                // Any commenter (including employees) can add a link.
                IconButton(
                  icon: const Icon(Icons.link, color: AppColors.gold, size: 20),
                  tooltip: 'Insert Link into Comment',
                  onPressed: widget.onInsertLink,
                ),
                if (widget.onToggleInternal != null)
                  IconButton(
                    icon: Icon(
                      widget.isInternal ? Icons.lock_outline : Icons.public,
                      color: widget.isInternal
                          ? AppColors.primary
                          : AppColors.onSurfaceVariant,
                      size: 18,
                    ),
                    tooltip: widget.isInternal
                        ? 'Internal comment'
                        : 'Visible to client',
                    onPressed: widget.onToggleInternal,
                  ),
              ],
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: widget.controller,
                    focusNode: _focus,
                    maxLines: 2,
                    minLines: 1,
                    decoration: InputDecoration(
                      hintText: 'Add a comment… use @name to mention',
                      hintStyle: AppTextStyles.bodySm,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: AppColors.outlineVariant),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 48,
                  height: 48,
                  child: widget.sending
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.gold,
                          ),
                        )
                      : IconButton.filled(
                          style: IconButton.styleFrom(
                            backgroundColor: AppColors.gold,
                            foregroundColor: Colors.black,
                          ),
                          icon: const Icon(Icons.send_rounded, size: 20),
                          tooltip: 'Send comment',
                          onPressed: widget.onSend,
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
