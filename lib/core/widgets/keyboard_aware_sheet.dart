// lib/core/widgets/keyboard_aware_sheet.dart
// Bottom-sheet body that stays visible while the on-screen keyboard is open.
//
// Bug it fixes (task details + create-task sheets went ALL WHITE on Android
// and phone browsers as soon as the keyboard opened): the sheets capped their
// height at 72% of the FULL screen and put the keyboard inset INSIDE that box.
// With a phone keyboard taking ~40-50% of the screen, the scrollable content
// was left with ~0 px → nothing visible.
//
// Here the keyboard inset is applied OUTSIDE (the sheet rises above the
// keyboard) and the height cap is computed from the space actually left above
// the keyboard, so the content always gets a real, visible height.

import 'dart:math' as math;
import 'package:flutter/material.dart';

class KeyboardAwareSheet extends StatelessWidget {
  const KeyboardAwareSheet({
    super.key,
    required this.child,
    this.maxHeightFactor = 0.72,
    this.decoration,
  });

  final Widget child;

  /// Height cap as a fraction of the screen while the keyboard is closed.
  final double maxHeightFactor;

  /// Optional sheet decoration (background, rounded top corners).
  final BoxDecoration? decoration;

  /// Gap kept between the top of the sheet and the status bar when the
  /// keyboard pushes the sheet up.
  static const double topGap = 12;

  /// Pure: the sheet's max height for a screen of [screenHeight] with a
  /// keyboard of [keyboardInset] and a status bar of [topPadding].
  static double maxHeightFor({
    required double screenHeight,
    required double keyboardInset,
    required double topPadding,
    double factor = 0.72,
  }) {
    final aboveKeyboard = screenHeight - keyboardInset - topPadding - topGap;
    final preferred = screenHeight * factor;
    return math.max(0, math.min(preferred, aboveKeyboard));
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final inset = mq.viewInsets.bottom;
    final maxH = maxHeightFor(
      screenHeight: mq.size.height,
      keyboardInset: inset,
      topPadding: mq.viewPadding.top,
      factor: maxHeightFactor,
    );
    return AnimatedPadding(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      padding: EdgeInsets.only(bottom: inset),
      child: Container(
        constraints: BoxConstraints(maxHeight: maxH),
        decoration: decoration,
        child: child,
      ),
    );
  }
}
