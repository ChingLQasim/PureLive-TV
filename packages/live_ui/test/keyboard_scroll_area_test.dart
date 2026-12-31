import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';

bool _isFocused(WidgetTester tester, Key key) {
  final target = tester.element(find.byKey(key));
  final current = FocusManager.instance.primaryFocus?.context;
  if (current == null) return false;
  var found = identical(current, target);
  current.visitAncestorElements((ancestor) {
    if (identical(ancestor, target)) found = true;
    return !found;
  });
  return found;
}

void main() {
  testWidgets('ArrowLeft walks sibling buttons in the same row before returning to KeyboardScrollArea', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: const LiveTheme().dark,
        home: Scaffold(
          body: KeyboardScrollArea(
            controller: controller,
            label: 'Notes',
            child: SingleChildScrollView(
              controller: controller,
              child: Row(
                children: [
                  TextButton(key: const ValueKey('btn-left'), onPressed: () {}, child: const Text('Left')),
                  TextButton(key: const ValueKey('btn-mid'), onPressed: () {}, child: const Text('Middle')),
                  TextButton(key: const ValueKey('btn-right'), onPressed: () {}, child: const Text('Right')),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Focus.of(tester.element(find.text('Right'))).requestFocus();
    await tester.pump();
    expect(_isFocused(tester, const ValueKey('btn-right')), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(_isFocused(tester, const ValueKey('btn-mid')), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(_isFocused(tester, const ValueKey('btn-left')), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'settings keyboard scroll');
  });

  testWidgets('ArrowLeft from a fixed header button never jumps into scrolled body controls', (tester) async {
    tester.view
      ..physicalSize = const Size(800, 400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: const LiveTheme().dark,
        home: Scaffold(
          body: KeyboardScrollArea(
            controller: controller,
            label: 'Releases',
            child: Column(
              children: [
                SizedBox(
                  height: 60,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(key: const ValueKey('header-action'), onPressed: () {}, child: const Text('Open')),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    controller: controller,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 120),
                        TextButton(key: const ValueKey('body-action'), onPressed: () {}, child: const Text('Download')),
                        const SizedBox(height: 800),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Scroll so the body button sits behind the fixed header at the same global Y.
    controller.jumpTo(150);
    await tester.pumpAndSettle();

    final headerRect = tester.getRect(find.byKey(const ValueKey('header-action')));
    final bodyRect = tester.getRect(find.byKey(const ValueKey('body-action')));
    expect(bodyRect.left, lessThan(headerRect.left));
    expect(bodyRect.bottom, greaterThan(headerRect.top));
    expect(bodyRect.top, lessThan(headerRect.bottom));

    Focus.of(tester.element(find.text('Open'))).requestFocus();
    await tester.pump();
    expect(_isFocused(tester, const ValueKey('header-action')), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(_isFocused(tester, const ValueKey('body-action')), isFalse);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'settings keyboard scroll');
  });
}
