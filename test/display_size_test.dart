// The display size: each phone's recommended size, the steps around it, what it hands the
// pages, and that a choice is kept on the device.
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/design/display_size.dart';

void main() {
  tearDown(() {
    displaySize.choose(0);
    displaySize.phone = false;
  });

  // The screen the pages are given when the real one is `screen`.
  Future<Size> pagesSee(WidgetTester tester, Size screen) async {
    late Size seen;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(size: screen, devicePixelRatio: 3),
        child: DisplayScaled(
          child: Builder(
            builder: (context) {
              seen = MediaQuery.sizeOf(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return seen;
  }

  testWidgets('a phone is drawn a step smaller, a small phone a step more', (tester) async {
    displaySize.phone = true;
    expect((await pagesSee(tester, const Size(360, 780))).width, closeTo(360 / 0.85, 0.01));
    expect(displaySize.recommended, 0.85);
    expect((await pagesSee(tester, const Size(412, 915))).width, closeTo(412 / 0.9, 0.01));
    expect(displaySize.recommended, 0.9);
    // A tablet, either way up, as designed.
    expect((await pagesSee(tester, const Size(1280, 800))).width, 1280);
    // The steps sit a tenth apart around it.
    await pagesSee(tester, const Size(412, 915));
    expect(displaySize.factorFor(-1), closeTo(0.8, 0.001));
    expect(displaySize.factorFor(1), closeTo(1.0, 0.001));
    displaySize.choose(1);
    await tester.pump();
    expect(displaySize.factor, closeTo(1.0, 0.001));
  });

  testWidgets('a computer keeps 100% unless asked', (tester) async {
    displaySize.phone = false;
    expect(await pagesSee(tester, const Size(700, 500)), const Size(700, 500));
    displaySize.choose(1);
    expect((await pagesSee(tester, const Size(700, 500))).width, closeTo(700 / 1.1, 0.01));
  });

  test('the choice is kept on this device', () async {
    final folder = Directory.systemTemp.createTempSync('watcher-display-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final file = File('${folder.path}/display.json');
    final first = DisplaySize();
    await first.load(file);
    expect(first.step, 0);
    first.choose(-1);
    final next = DisplaySize();
    await next.load(file);
    expect(next.step, -1);
    // A step that no longer exists is the recommended size.
    file.writeAsStringSync('{"step": 7}');
    final odd = DisplaySize();
    await odd.load(file);
    expect(odd.step, 0);
  });
}
