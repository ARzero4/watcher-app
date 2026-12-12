// A TV remote, a keyboard's arrows or a game controller reach everything: buttons and links take
// focus and OK, and the arrows leave a text box instead of being stuck in it.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/design/tap.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/home/widgets.dart'
    show PlayButton, pageTakesFocus, refocusCard, takesFocusBack;

void main() {
  testWidgets('arrows move between buttons, OK and a controller\'s A press them', (tester) async {
    final pressed = <String>[];
    Widget button(String name) => Tap(
      label: name,
      onTap: () => pressed.add(name),
      builder: (_, _) => SizedBox(width: 120, height: 48, child: Text(name)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Column(
            children: [
              Row(children: [button('Play'), button('My list')]),
              button('Trailer'),
              KeyTap(
                onTap: () => pressed.add('Sign in'),
                child: const SizedBox(width: 120, height: 48, child: Text('Sign in')),
              ),
            ],
          ),
        ),
      ),
    );
    Future<void> key(LogicalKeyboardKey k) async {
      await tester.sendKeyEvent(k);
      await tester.pump();
    }

    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.select);
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.enter);
    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.gameButtonA);
    await key(LogicalKeyboardKey.arrowDown);
    await key(LogicalKeyboardKey.select);
    expect(pressed, ['Play', 'My list', 'Trailer', 'Sign in']);
  });

  testWidgets('Down leaves a one-line text box for what\'s under it', (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Column(
            children: [
              const ArrowsLeave(child: TextField()),
              Tap(
                onTap: () => pressed = true,
                builder: (_, _) => const SizedBox(width: 120, height: 48, child: Text('Search')),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'dark');
    // Switch to keys, as a remote does.
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() => FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(pressed, isTrue);
  });

  testWidgets('holding OK does the second thing; a short press still opens', (tester) async {
    final done = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Tap(
            onTap: () => done.add('open'),
            onHold: () => done.add('my list'),
            builder: (_, _) => const SizedBox(width: 120, height: 180, child: Text('Heat')),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(done, ['open']);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(done, ['open', 'my list']);
  });

  testWidgets('OK on a button inside a row that holds presses the button, not the row', (
    tester,
  ) async {
    final done = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: Tap(
            onTap: () => done.add('play'),
            onHold: () => done.add('options'),
            builder: (_, _) => Row(
              children: [
                const SizedBox(width: 120, height: 48, child: Text('Pilot')),
                Tap(
                  label: 'Download',
                  onTap: () => done.add('download'),
                  builder: (_, _) => const SizedBox(width: 48, height: 48),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonY);
    await tester.pump(const Duration(seconds: 1));
    expect(done, ['download']);
  });

  testWidgets('a TV\'s Back finds the card it left from, built after Play, holding the focus', (
    tester,
  ) async {
    onTv = true;
    addTearDown(() {
      onTv = false;
      refocusCard.value = null;
    });
    refocusCard.value = 'heat';
    var card = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: StatefulBuilder(
            builder: (context, set) {
              // The card comes a frame later, as a list builds it once the page is scrolled back.
              if (!card) {
                WidgetsBinding.instance.addPostFrameCallback((_) => set(() => card = true));
              }
              return Column(
                children: [
                  PlayButton(label: 'Play', autofocus: pageTakesFocus, onTap: () {}),
                  if (card)
                    Tap(
                      label: 'Heat',
                      autofocus: takesFocusBack('heat'),
                      onTap: () {},
                      builder: (_, _) => const SizedBox(width: 120, height: 180),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final at = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<Tap>();
    expect(at?.label, 'Heat');
    // Opened afresh, nothing to give back: Play has it.
    expect(refocusCard.value, isNull);
    expect(pageTakesFocus, isTrue);
  });
}
