// Phone: the Send button must stay visible AND tappable with the keyboard open.
// Browsers close the keyboard on any touch outside the field. A test is not a
// browser, so a MOUSE press is used: it runs that same "unfocus" code.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:task_ora/core/widgets/keyboard_aware_sheet.dart';
import 'package:task_ora/features/tasks/comment_composer.dart';

Future<void> _open(WidgetTester t, Widget composer) async {
  t.view.physicalSize = const Size(375, 667);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () => showModalBottomSheet(
              context: ctx,
              isScrollControlled: true,
              builder: (_) => KeyboardAwareSheet(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 700),
                      composer,
                      const SizedBox(height: 500),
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
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  await t.ensureVisible(find.byType(TextField));
  await t.pumpAndSettle();
  await t.tap(find.byType(TextField));
  await t.pump();
  t.view.viewInsets = const FakeViewPadding(bottom: 330);
  await t.pump();
  await t.pump(const Duration(milliseconds: 200));
  await t.pumpAndSettle();
}

bool _focused(WidgetTester t) =>
    t.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus;

void main() {
  testWidgets('Send is fully visible above the keyboard and sends', (t) async {
    var sent = 0;
    final c = TextEditingController();
    addTearDown(c.dispose);
    await _open(
      t,
      CommentComposer(
        controller: c,
        sending: false,
        onSend: () => sent++,
        onInsertLink: () {},
        onToggleInternal: () {},
      ),
    );
    final send = find.byTooltip('Send comment');
    final view = t.getRect(find.byType(SingleChildScrollView));
    expect(view.bottom, lessThanOrEqualTo(667 - 330));
    expect(t.getRect(send).bottom, lessThanOrEqualTo(view.bottom));
    expect(t.getRect(send).top, greaterThanOrEqualTo(view.top));

    await t.tap(send, kind: PointerDeviceKind.mouse);
    await t.pump();
    expect(sent, 1);
    expect(_focused(t), isTrue, reason: 'keyboard must stay open');
  });

  testWidgets('OLD layout: touching Send closed the keyboard in browsers', (
    t,
  ) async {
    await _open(
      t,
      Row(
        children: [
          const Expanded(child: TextField()),
          IconButton(icon: const Icon(Icons.send_rounded), onPressed: () {}),
        ],
      ),
    );
    await t.tap(find.byIcon(Icons.send_rounded), kind: PointerDeviceKind.mouse);
    await t.pump();
    expect(_focused(t), isFalse);
  });

  testWidgets('visibility toggle only when allowed', (t) async {
    final c = TextEditingController();
    addTearDown(c.dispose);
    await _open(
      t,
      CommentComposer(
        controller: c,
        sending: false,
        onSend: () {},
        onInsertLink: () {},
      ),
    );
    expect(find.byIcon(Icons.lock_outline), findsNothing);
    expect(find.byIcon(Icons.link), findsOneWidget);
  });
}
