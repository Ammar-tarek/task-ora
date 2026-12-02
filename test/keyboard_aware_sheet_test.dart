// Sheets must stay visible above the on-screen keyboard (they went all white).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/widgets/keyboard_aware_sheet.dart';

void main() {
  group('KeyboardAwareSheet.maxHeightFor', () {
    test('keyboard closed → 72% of the screen', () {
      expect(
        KeyboardAwareSheet.maxHeightFor(
          screenHeight: 800,
          keyboardInset: 0,
          topPadding: 24,
        ),
        800 * 0.72,
      );
    });

    test('keyboard open → capped to the space above the keyboard', () {
      // 800 - 360 keyboard - 24 status bar - 12 gap = 404 (< 576).
      expect(
        KeyboardAwareSheet.maxHeightFor(
          screenHeight: 800,
          keyboardInset: 360,
          topPadding: 24,
        ),
        404,
      );
    });

    test('never negative', () {
      expect(
        KeyboardAwareSheet.maxHeightFor(
          screenHeight: 300,
          keyboardInset: 400,
          topPadding: 24,
        ),
        0,
      );
    });
  });

  testWidgets(
    'with a phone keyboard open, the content still gets real visible height',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const fieldKey = Key('field');
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(400, 800),
              viewInsets: EdgeInsets.only(bottom: 360),
              viewPadding: EdgeInsets.only(top: 24),
            ),
            child: Material(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: KeyboardAwareSheet(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < 20; i++)
                          const SizedBox(height: 60, child: Text('row')),
                        const TextField(key: fieldKey),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scroll = tester.getRect(find.byType(SingleChildScrollView));
      // Visible content area is well above zero and sits above the keyboard.
      expect(scroll.height, greaterThan(300));
      expect(scroll.bottom, lessThanOrEqualTo(800 - 360 + 0.5));
    },
  );
}
