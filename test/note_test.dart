// Notes along the bottom: small and in the middle on a computer or a TV, as wide as their words
// with margins on a phone and above its tabs, their action inside them; gone by themselves after
// about 4 s (7 with an action), not while pointed at; swiped away; and the next replaces the last.
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/shell/header.dart' show phoneNavHeight;
import 'package:watcher/shell/note.dart';

void main() {
  late ScaffoldMessengerState messenger;

  Future<void> page(WidgetTester tester, Size size, {double dpr = 1, double text = 1}) async {
    tester.view.physicalSize = size * dpr;
    tester.view.devicePixelRatio = dpr;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              messenger = ScaffoldMessenger.of(context);
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
  }

  // The note as drawn, without the margins around it.
  Rect noteRect(WidgetTester tester) => tester.getRect(
    find.descendant(of: find.byType(SnackBar), matching: find.byType(Material)).first,
  );

  tearDown(() {
    phoneNavShown = false;
    onTv = false;
  });

  testWidgets('a note goes by itself after about 4 s', (tester) async {
    await page(tester, const Size(1366, 768));
    showNoteWith(messenger, 'Added to my list.');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 3500));
    expect(find.text('Added to my list.'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(find.text('Added to my list.'), findsNothing);
  });

  testWidgets('one with Undo stays 6 to 8 s, its Undo inside it', (tester) async {
    await page(tester, const Size(1366, 768));
    var undone = 0;
    showNoteWith(messenger, 'Removed from my list.', action: 'Undo', onAction: () => undone++);
    await tester.pumpAndSettle();
    expect(noteRect(tester).contains(tester.getCenter(find.text('Undo'))), isTrue);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Undo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
    // Undo does its work and puts the note away.
    showNoteWith(messenger, 'Removed from my list.', action: 'Undo', onAction: () => undone++);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(undone, 1);
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('it waits while the pointer is on it', (tester) async {
    await page(tester, const Size(1366, 768));
    showNoteWith(messenger, 'Added to Downloads.');
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(noteRect(tester).center);
    await tester.pump(const Duration(seconds: 12));
    expect(find.text('Added to Downloads.'), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Added to Downloads.'), findsOneWidget, reason: 'a moment more');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Added to Downloads.'), findsNothing);
  });

  testWidgets('a swipe puts it away, and the next note takes its place at once', (tester) async {
    await page(tester, const Size(1366, 768));
    showNoteWith(messenger, 'First.');
    await tester.pumpAndSettle();
    // Shown straight to the messenger, as some pages do: it still replaces the first.
    messenger.showSnackBar(note('Second.'));
    await tester.pumpAndSettle();
    expect(find.text('First.'), findsNothing);
    expect(find.text('Second.'), findsOneWidget);
    await tester.drag(find.text('Second.'), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(find.text('Second.'), findsNothing);
  });

  for (final (size, dpr) in [(const Size(1366, 768), 1.0), (const Size(1920, 1080), 1.0)]) {
    for (final text in [1.0, 1.3]) {
      testWidgets('on a computer $size at text $text: no wider than 720, bottom centre', (
        tester,
      ) async {
        await page(tester, size, dpr: dpr, text: text);
        showNoteWith(
          messenger,
          'Removed The Lord of the Rings: The Return of the King from Continue watching.',
          action: 'Undo',
        );
        await tester.pumpAndSettle();
        final r = noteRect(tester);
        expect(r.width, lessThanOrEqualTo(noteMostWidth + 0.5));
        expect(r.center.dx, moreOrLessEquals(size.width / 2, epsilon: 1));
        expect(size.height - r.bottom, inInclusiveRange(noteBottom - 1, noteBottom + 24));
        // A short one is as wide as its words.
        showNoteWith(messenger, 'Added.');
        await tester.pumpAndSettle();
        expect(noteRect(tester).width, lessThan(200));
        expect(noteRect(tester).center.dx, moreOrLessEquals(size.width / 2, epsilon: 1));
      });
    }
  }

  testWidgets('on a TV: small, in the middle, above the part a TV may crop', (tester) async {
    onTv = true;
    await page(tester, const Size(960, 540), dpr: 2);
    showNoteWith(messenger, 'Added to my list.', action: 'Undo');
    await tester.pumpAndSettle();
    final r = noteRect(tester);
    expect(r.width, lessThanOrEqualTo(noteMostWidth));
    expect(r.center.dx, moreOrLessEquals(480, epsilon: 1));
    expect(540 - r.bottom, greaterThanOrEqualTo(27 + noteBottom - 1));
    // Undo a whole remote's target.
    final undo = find.ancestor(of: find.text('Undo'), matching: find.byType(Container)).first;
    expect(tester.getSize(undo).height, greaterThanOrEqualTo(48));
  });

  for (final text in [1.0, 1.3]) {
    testWidgets('on a phone at text $text: as wide as its words, margins, above the tabs', (
      tester,
    ) async {
      phoneNavShown = true;
      await page(tester, const Size(412, 915), dpr: 2.625, text: text);
      showNoteWith(messenger, 'Added.', action: 'Undo');
      await tester.pumpAndSettle();
      var r = noteRect(tester);
      expect(r.left, greaterThanOrEqualTo(noteSide - 0.5));
      expect(r.right, lessThanOrEqualTo(412 - noteSide + 0.5));
      // A short one with its action fits on one line: as wide as both, the action beside.
      expect(r.width, lessThan(300), reason: 'not the whole width');
      expect(r.center.dx, moreOrLessEquals(206, epsilon: 1));
      expect(
        tester.getCenter(find.text('Undo')).dy,
        moreOrLessEquals(tester.getCenter(find.text('Added.')).dy, epsilon: 1),
      );
      expect(915 - r.bottom, greaterThanOrEqualTo(phoneNavHeight + noteBottom - 1));
      // A longer one runs the width, the action on its own line under the words, at the right.
      showNoteWith(
        messenger,
        'Removed The Lord of the Rings: The Return of the King from Continue watching.',
        action: 'Undo',
      );
      await tester.pumpAndSettle();
      r = noteRect(tester);
      expect(r.width, moreOrLessEquals(412 - 2 * noteSide, epsilon: 1));
      final words = tester.getRect(find.textContaining('Removed The Lord'));
      final undo = tester.getRect(find.text('Undo'));
      expect(undo.top, greaterThan(words.bottom - 1));
      expect(r.right - undo.right, lessThan(Space.s6), reason: 'at the right, not centred');
      // A long one wraps inside the margins.
      showNoteWith(
        messenger,
        'Watcher can’t save to that folder. Allow it access to the phone’s storage, or choose '
        'another folder.',
      );
      await tester.pumpAndSettle();
      r = noteRect(tester);
      expect(r.left, greaterThanOrEqualTo(noteSide - 0.5));
      expect(r.right, lessThanOrEqualTo(412 - noteSide + 0.5));
      expect(tester.takeException(), isNull);
    });
  }
}
