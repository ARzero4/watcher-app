import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/design/picture.dart';

void main() {
  test('pictures on screen go first, the newest asked first', () {
    int next(List<({bool shown, int stamp})> w) => NetPicture.nextInQueue(w);
    // The newest of those on screen.
    expect(next([(shown: true, stamp: 1), (shown: true, stamp: 5), (shown: true, stamp: 3)]), 1);
    // One scrolled past, however new, waits behind one on screen.
    expect(next([(shown: false, stamp: 9), (shown: true, stamp: 2)]), 1);
    // With none on screen, the newest still goes first.
    expect(next([(shown: false, stamp: 4), (shown: false, stamp: 7)]), 1);
    expect(next([(shown: true, stamp: 1)]), 0);
  });
}
