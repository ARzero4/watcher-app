import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/design/tap.dart';

void main() {
  testWidgets('keys typed in a box are typing, not the shortcuts around it', (tester) async {
    final pressed = <String>[];
    final box = FocusNode();
    final around = FocusNode();
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Focus(
            focusNode: around,
            onKeyEvent: (_, e) {
              if (e is KeyDownEvent && !typingInBox()) pressed.add(e.logicalKey.keyLabel);
              return KeyEventResult.ignored;
            },
            child: TextField(focusNode: box),
          ),
        ),
      ),
    );
    around.requestFocus();
    await tester.pump();
    expect(typingInBox(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    expect(pressed, ['K'], reason: 'with nothing being typed, keys are shortcuts');

    box.requestFocus();
    await tester.pump();
    expect(typingInBox(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(pressed, ['K'], reason: 'typed into the box, they reach no shortcut');
  });
}
