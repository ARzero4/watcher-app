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
                  single: true,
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
        hasCheckedState: true,
        hasSelectedState: true,
        hasTapAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.text('Drama').last),
      matchesSemantics(
        label: 'Drama',
        isButton: true,
        hasCheckedState: true,
        isChecked: true,
        hasSelectedState: true,
        isSelected: true,
        hasTapAction: true,
      ),
    );
    semantics.dispose();
  });
}
