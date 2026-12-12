// A dropdown picks with a TV remote's OK (Select), a controller's A, Enter and Space, not only
// with Enter, and a screen reader hears which option is chosen.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/browse/dropdown.dart';
import 'package:watcher/data/filters.dart' show Option;

void main() {
  for (final key in [
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
    LogicalKeyboardKey.space,
  ]) {
    testWidgets('${key.debugName} picks the option reached', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final picked = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: Dropdown(
                  label: 'Sort',
                  options: const [Option('a', 'First', -1), Option('b', 'Second', -1)],
                  chosen: const ['a'],
                  onToggle: picked.add,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('First'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      expect(picked, ['b']);
    });
  }

  testWidgets('the chosen option says so to a screen reader', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: Dropdown(
                label: 'Genre',
                options: const [Option('a', 'Drama', -1), Option('b', 'Comedy', -1)],
                chosen: const ['a'],
                onToggle: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(Dropdown));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('Comedy').last),
      matchesSemantics(
        label: 'Comedy',
        isButton: true,
        isInMutuallyExclusiveGroup: true,
        hasSelectedState: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.text('Drama').last),
      matchesSemantics(
        label: 'Drama',
        isButton: true,
        isInMutuallyExclusiveGroup: true,
        hasSelectedState: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });

  for (final floating in [false, true]) {
    testWidgets(
      'a choice made with the keys leaves the focus on the field${floating ? ' (floating)' : ''}',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final picked = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 300,
                  child: Dropdown(
                    label: 'Sort',
                    floating: floating,
                    options: const [Option('a', 'First', -1), Option('b', 'Second', -1)],
                    chosen: const ['a'],
                    onToggle: picked.add,
                  ),
                ),
              ),
            ),
          ),
        );
        // To the field with Tab, opened with Enter, the second picked with Down and Enter.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final field = FocusManager.instance.primaryFocus;
        expect(field, isNotNull);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(picked, ['b']);
        expect(FocusManager.instance.primaryFocus, same(field));
      },
    );
  }
}
