import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/design/picture.dart';

void main() {
  test('a page’s main pictures go first, then those on screen, the first asked first', () {
    int next(List<({int rank, int stamp})> w) => NetPicture.nextInQueue(w);
    // Of those on screen, the one asked for first.
    expect(next([(rank: 1, stamp: 3), (rank: 1, stamp: 1), (rank: 1, stamp: 5)]), 1);
    // One built but out of sight, however early, waits behind one on screen.
    expect(next([(rank: 2, stamp: 1), (rank: 1, stamp: 9)]), 1);
    // The hero before everything.
    expect(next([(rank: 1, stamp: 1), (rank: 0, stamp: 40), (rank: 2, stamp: 2)]), 1);
    // Shown by nothing at all: last.
    expect(next([(rank: 3, stamp: 1), (rank: 2, stamp: 7)]), 1);
    expect(next([(rank: 1, stamp: 1)]), 0);
  });

  test('the session goes only to the service itself, not a host that starts the same', () {
    const service = 'https://api.abhiman.dev';
    bool own(String address) => NetPicture.fromService(address, service);
    expect(own('https://api.abhiman.dev/v1/picture/w342/abc.jpg'), isTrue);
    expect(own('https://api.abhiman.dev:443/x.webp'), isTrue);
    for (final other in [
      'https://api.abhiman.dev.other.host/v1/picture/w342/abc.jpg',
      'https://api.abhiman.devx/x',
      'http://api.abhiman.dev/x',
      'https://api.abhiman.dev:8443/x',
      'https://user@api.abhiman.dev/x',
      'https://image.tmdb.org/t/p/w342/abc.jpg',
      'not an address',
    ]) {
      expect(own(other), isFalse, reason: other);
    }
    // A test's local service, by its port.
    expect(NetPicture.fromService('http://127.0.0.1:8080/a', 'http://127.0.0.1:8080'), isTrue);
    expect(NetPicture.fromService('http://127.0.0.1:9090/a', 'http://127.0.0.1:8080'), isFalse);
  });
}
