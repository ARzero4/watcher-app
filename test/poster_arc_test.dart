// Where a poster's option buttons float: a half circle beside the poster, on the side with room,
// never off the screen and never touching each other.

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/home/poster_options.dart';

void main() {
  void check(ArcLayout arc, Size screen, int count) {
    const b = ArcLayout.button;
    for (var i = 0; i < count; i++) {
      final p = arc.at(i);
      // The button, and its name on the outside.
      final left = arc.right ? p.dx - b / 2 : p.dx - b / 2 - ArcLayout.label;
      final right = arc.right ? p.dx + b / 2 + ArcLayout.label : p.dx + b / 2;
      expect(left, greaterThanOrEqualTo(0), reason: 'button $i off the left');
      expect(right, lessThanOrEqualTo(screen.width), reason: 'button $i off the right');
      expect(p.dy - b / 2, greaterThanOrEqualTo(0), reason: 'button $i off the top');
      expect(p.dy + b / 2, lessThanOrEqualTo(screen.height), reason: 'button $i off the bottom');
      if (i > 0) {
        expect((p - arc.at(i - 1)).distance, greaterThan(b), reason: 'buttons $i touch');
      }
    }
    // Top to bottom, in order.
    for (var i = 1; i < count; i++) {
      expect(arc.at(i).dy, greaterThan(arc.at(i - 1).dy));
    }
  }

  test('a poster with room on its right gets the half circle there', () {
    const screen = Size(1200, 650);
    final poster = const Rect.fromLTWH(456, 175, 184, 276);
    final arc = ArcLayout.around(poster, screen, EdgeInsets.zero, 6);
    expect(arc.right, isTrue);
    // It bulges out from the poster's edge, the middle button level with the poster's middle.
    expect(arc.at(0).dx, lessThan(arc.at(3).dx));
    expect((arc.centre.dy - poster.center.dy).abs(), lessThan(1));
    check(arc, screen, 6);
  });

  test('at the right of the screen it goes to the left', () {
    const screen = Size(1200, 650);
    final arc = ArcLayout.around(
      const Rect.fromLTWH(1000, 175, 184, 276),
      screen,
      EdgeInsets.zero,
      5,
    );
    expect(arc.right, isFalse);
    check(arc, screen, 5);
  });

  test('a phone with no room either side puts it over the poster, on screen', () {
    const screen = Size(412, 915);
    for (final left in [16.0, 140.0, 270.0]) {
      final arc = ArcLayout.around(
        Rect.fromLTWH(left, 300, 124, 186),
        screen,
        const EdgeInsets.only(top: 24, bottom: 16),
        7,
      );
      check(arc, screen, 7);
    }
  });

  test('a poster near the bottom pushes the half circle up', () {
    const screen = Size(1200, 650);
    final arc = ArcLayout.around(
      const Rect.fromLTWH(300, 520, 184, 276),
      screen,
      EdgeInsets.zero,
      6,
    );
    check(arc, screen, 6);
    expect(arc.centre.dy, lessThan(520 + 138));
  });
}
