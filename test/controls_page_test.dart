// The Controls page shows only what this device answers to, and a Mac's keys as a Mac's.
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/shell/controls_page.dart';

void main() {
  List<String> titles(ControlsFor here) => [for (final p in controlParts(here)) p.$1];

  test('each kind of device sees its own inputs only', () {
    // A controller only once one has been seen here (controller_test.dart).
    expect(titles(ControlsFor.tv), ['TV remote']);
    expect(titles(ControlsFor.phone), ['Touch, in the player', 'Headphones']);
    // A computer: the player's keyboard shortcuts are here, and no remote.
    expect(titles(ControlsFor.computer), [
      'Keyboard, while browsing',
      'Keyboard, in the player',
      'Headphones and media keys',
    ]);
    for (final here in ControlsFor.values) {
      expect(controlsSummary(here), isNotEmpty);
    }
  });

  test('a Mac shows ⌘ and ⌥', () {
    expect(macKeys('Ctrl + F'), '⌘ + F');
    expect(macKeys('Alt + Left, Right'), '⌘ + [, ]');
    expect(macKeys('Alt + Enter'), '⌥ + Enter');
    expect(macKeys('Space or K'), 'Space or K');
    final mac = controlParts(ControlsFor.computer, mac: true).first.$2;
    expect(mac.any((k) => k.$1.contains('Ctrl')), isFalse);
    expect(mac.any((k) => k.$1 == '⌘ + F'), isTrue);
  });
}
