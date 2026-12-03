// Reproduces the real bug (admin on phone): a bottom sheet opened from a screen
// INSIDE the bottom-nav shell rendered grey/empty when the keyboard opened.
//
// Cause: BottomNavShell wrapped its body in MediaQuery.removePadding using the
// shell's OUTER context. The shell Scaffold already shrinks its body for the
// keyboard (and hides the inset from it), but the outer MediaQuery put the
// keyboard inset back → sheets subtracted the keyboard a second time.
// Fix: build the removePadding from a context INSIDE the Scaffold body.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/widgets/keyboard_aware_sheet.dart';

const _kKeyboard = 330.0;

/// Mirrors BottomNavShell: header + body whose top padding is removed.
/// [outerContextBug] = the old code (removePadding from the outer context).
Widget _app({required bool outerContextBug}) {
  final branch = Navigator(
    onGenerateRoute: (_) => MaterialPageRoute(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => showModalBottomSheet(
              context: ctx,
              isScrollControlled: true,
              builder: (_) => KeyboardAwareSheet(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < 12; i++)
                        const SizedBox(height: 50, child: Text('field')),
                    ],
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );

  return MaterialApp(
    home: Builder(
      builder: (root) => MediaQuery(
        data: MediaQuery.of(root).copyWith(
          size: const Size(400, 800),
          viewInsets: const EdgeInsets.only(bottom: _kKeyboard),
        ),
        child: Builder(
          builder: (shellContext) => Scaffold(
            body: Column(
              children: [
                const SizedBox(height: 60, child: Text('Workspace header')),
                Expanded(
                  child: outerContextBug
                      ? MediaQuery.removePadding(
                          context: shellContext, // OLD: outer context
                          removeTop: true,
                          child: branch,
                        )
                      : Builder(
                          builder: (bodyContext) => MediaQuery.removePadding(
                            context: bodyContext, // FIX: inside the body
                            removeTop: true,
                            child: branch,
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

Future<double> _visibleSheetHeight(WidgetTester tester, Widget app) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return tester.getRect(find.byType(SingleChildScrollView)).height;
}

void main() {
  testWidgets('OLD shell code → keyboard counted twice → ~empty sheet', (
    tester,
  ) async {
    final h = await _visibleSheetHeight(tester, _app(outerContextBug: true));
    expect(h, lessThan(150));
  });

  testWidgets('FIXED shell code → sheet content fully visible', (
    tester,
  ) async {
    final h = await _visibleSheetHeight(tester, _app(outerContextBug: false));
    // Branch area = 800 − 60 header − 330 keyboard = 410 px for the sheet.
    expect(h, greaterThan(380));
  });
}
