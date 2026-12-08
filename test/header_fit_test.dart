// The computer's header on one row wherever its parts fit, measured with the real faces, so a
// small laptop's window (1280 wide, or 1229 at Windows' 125%) isn't given two rows it needn't.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show TextScaler;
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/design/tokens.dart';
import 'package:watcher/shell/header.dart';
import 'package:watcher/shell/window_bar.dart';

Future<void> load(String family, String file) async {
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(File(file).readAsBytesSync())));
  await loader.load();
}

void main() {
  setUpAll(() async {
    await load(Face.text, 'assets/fonts/LibreFranklin.ttf');
    await load(Face.display, 'assets/fonts/BigShouldersDisplay.ttf');
  });

  test('one row on a small laptop, two only in a narrow window', () {
    for (final w in [1920.0, 1600.0, 1366.0, 1280.0, 1229.0, 1152.0]) {
      expect(Header.fitsOneRow(w), isTrue, reason: 'at $w');
    }
    for (final w in [721.0, 850.0]) {
      expect(Header.fitsOneRow(w), isFalse, reason: 'at $w');
    }
    // Larger text needs more room, never less.
    final larger = TextScaler.linear(1.3);
    for (var w = 721.0; w <= 2560; w += 7) {
      if (Header.fitsOneRow(w, larger)) expect(Header.fitsOneRow(w), isTrue, reason: 'at $w');
      if (Header.fitsOneRow(w)) expect(Header.fitsOneRow(w + 7), isTrue, reason: 'at $w');
    }
  });

  test('two rows stay short: the links\' row adds one line under the first', () {
    if (buttonsWidth == 0) return;
    expect(Header.heightFor(const Size(1280, 720)), 88);
    expect(Header.heightFor(const Size(800, 600)), lessThanOrEqualTo(120));
    expect(Header.layoutFor(const Size(1280, 720)), 'one row');
    expect(Header.layoutFor(const Size(800, 600)), 'two rows');
  });
}
