// A short clip where a film should be (probe.dart's placeholder): how an add-on says a debrid link
// won't play (expired, not cached, wrong IP, too many requests) with a normal answer.
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/probe.dart';

void main() {
  const mb = 1000 * 1000, gb = 1000 * mb;
  test('a file far smaller than the film listed is a placeholder', () {
    expect(placeholder(8 * mb, 4 * gb), isTrue);
    expect(placeholder(390 * mb, 4 * gb), isTrue);
    // A tenth or more: a real, if smaller, copy.
    expect(placeholder(400 * mb, 4 * gb), isFalse);
    expect(placeholder(4 * gb, 4 * gb), isFalse);
    // Nothing listed, a small listing, or no size heard: nothing to go by.
    expect(placeholder(8 * mb, null), isFalse);
    expect(placeholder(8 * mb, 150 * mb), isFalse);
    expect(placeholder(null, 4 * gb), isFalse);
  });
}
