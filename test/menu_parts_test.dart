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
}
