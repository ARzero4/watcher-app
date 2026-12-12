// The player menu's parts with a remote or a controller (menu_parts.dart).
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/player/menu_parts.dart';

void main() {
  testWidgets('a slider takes Left and Right; Up and Down leave it for the rows around it', (
    tester,
  ) async {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    var value = 1.0;
    var above = 0, below = 0;
    late StateSetter redraw;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              redraw = setState;
              return Column(
                children: [
                  MenuRow(label: 'Above', onTap: () => above++),
                  MenuSlider(
                    label: 'Brightness',
                    value: value,
                    min: 0,
                    max: 2,
                    step: 0.1,
                    onChange: (v) => redraw(() => value = v),
                    show: (v) => v.toStringAsFixed(1),
                  ),
                  MenuRow(label: 'Below', onTap: () => below++),
                ],
              );
            },
          ),
        ),
      ),
    );
    // To the slider from the row above.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final slider = Focus.of(tester.element(find.byType(Slider)));
    expect(FocusManager.instance.primaryFocus?.context?.widget, isNotNull);
    final onSlider = FocusManager.instance.primaryFocus;
    expect(
      onSlider?.context != null &&
          (onSlider!.context!.findAncestorWidgetOfExactType<Slider>() != null ||
              onSlider.context!.widget is Slider),
      isTrue,
      reason: 'the slider has the keyboard',
    );
    // The focus ring shows round it.
    expect(
      find.descendant(
        of: find.byType(MenuSlider),
        matching: find.byWidgetPredicate((w) => w is CustomPaint && w.foregroundPainter != null),
      ),
      findsOneWidget,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(value, closeTo(1.1, 1e-9));
    // Down: on to the row below, the value as it was.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(value, closeTo(1.1, 1e-9));
    expect(slider.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(below, 1);
    // Up twice: back over the slider to the row above.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(above, 1);
    expect(value, closeTo(1.1, 1e-9));
  });

  group('subtitle timing: − and + by a step', () {
    test('the offset reads with its sign, as fine as it needs', () {
      expect(offsetText(0), '0.0 s');
      expect(offsetText(1.2), '+1.2 s');
      expect(offsetText(-0.5), '−0.5 s');
      expect(offsetText(0.35), '+0.35 s');
      expect(offsetText(12.5), '+12.5 s');
      expect(offsetText(1e-5), '0.0 s');
    });

    test('a step can be typed as people type it', () {
      expect(stepFrom('12.5'), 12.5);
      expect(stepFrom(' 0,5 '), 0.5);
      expect(stepFrom('2 s'), 2);
      expect(stepFrom('0'), isNull);
      expect(stepFrom('-1'), isNull);
      expect(stepFrom('abc'), isNull);
      expect(stepFrom('9999'), isNull);
      expect(stepText(0.1), '0.1');
      expect(stepText(5), '5');
      expect(stepText(12.5), '12.5');
    });

    // The control as the menu has it: its offset and step kept by the test, as prefs would.
    Future<({double Function() value, double Function() step})> timing(
      WidgetTester tester, {
      double value = 0,
    }) async {
      var step = 0.1;
      late StateSetter redraw;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                redraw = setState;
                return Column(
                  children: [
                    MenuRow(label: 'Above', onTap: () {}),
                    MenuOffset(
                      value: value,
                      step: step,
                      onMove: (by) => redraw(() => value = ((value + by) * 1000).round() / 1000),
                      onStep: (v) => redraw(() => step = v),
                      onReset: () => redraw(() => value = 0),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      return (value: () => value, step: () => step);
    }

    testWidgets('a tap moves it one step, a hold keeps moving it, Reset shows once moved', (
      tester,
    ) async {
      final t = await timing(tester);
      expect(find.text('Reset to 0'), findsNothing);
      await tester.tap(find.text('+'));
      await tester.pump();
      expect(t.value(), closeTo(0.1, 1e-9));
      expect(find.text('+0.1 s'), findsOneWidget);
      expect(find.text('Reset to 0'), findsOneWidget);
      await tester.tap(find.text('−'));
      await tester.tap(find.text('−'));
      await tester.pump();
      expect(t.value(), closeTo(-0.1, 1e-9));
      // Held: once at once, then again and again until let go.
      final hold = await tester.startGesture(tester.getCenter(find.text('+')));
      await tester.pump(MenuOffset.repeatAfter);
      await tester.pump(MenuOffset.repeatEvery * 5);
      await hold.up();
      await tester.pump(const Duration(seconds: 1));
      expect(t.value(), closeTo(0.5, 1e-9));
      await tester.tap(find.text('Reset to 0'));
      await tester.pump();
      expect(t.value(), 0);
      expect(find.text('Reset to 0'), findsNothing);
    });

    testWidgets('a bigger step from the quick ones or typed in, for a big gap', (tester) async {
      final t = await timing(tester);
      await tester.tap(find.text('5 s'));
      await tester.pump();
      expect(t.step(), 5);
      await tester.tap(find.text('+'));
      await tester.pump();
      expect(t.value(), 5);
      await tester.enterText(find.byKey(const Key('step')), '12.5');
      await tester.pump();
      expect(t.step(), 12.5);
      await tester.tap(find.text('−'));
      await tester.pump();
      expect(t.value(), -7.5);
      expect(find.text('−7.5 s'), findsOneWidget);
    });

    testWidgets('Left and Right, or − and +, move it with the keyboard or a remote', (
      tester,
    ) async {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
      final t = await timing(tester);
      // From the row above, Down reaches it, as a remote's arrow does.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(t.value(), closeTo(0.2, 1e-9));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.pump();
      expect(t.value(), closeTo(-0.1, 1e-9));
      await tester.sendKeyEvent(LogicalKeyboardKey.numpadAdd);
      await tester.pump();
      expect(t.value(), 0);
      // The focus ring shows round it.
      expect(
        find.descendant(
          of: find.byType(MenuOffset),
          matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && '${w.foregroundPainter.runtimeType}' == '_SliderRing',
          ),
        ),
        findsOneWidget,
      );
    });
  });
}
