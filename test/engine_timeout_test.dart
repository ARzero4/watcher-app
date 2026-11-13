// How long the player waits on an address before giving up: a torrent's film from the helper
// on this device is told apart from the fast lane's addresses and the web's.
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/engine.dart';

void main() {
  test('a torrent helper’s film is known by its address', () {
    expect(fromTorrentHelper('http://127.0.0.1:43123/film/abc123/0?token=xyz'), isTrue);
    expect(fromTorrentHelper('http://localhost:43123/film/abc123/2'), isTrue);
    // The fast lane's, and a web host's with the same path.
    expect(fromTorrentHelper('http://127.0.0.1:40000/k3j2/m/main.m3u8'), isFalse);
    expect(fromTorrentHelper('http://127.0.0.1:40000/k3j2/film.mkv'), isFalse);
    expect(fromTorrentHelper('https://example.com/film/abc/0'), isFalse);
    expect(fromTorrentHelper('not an address'), isFalse);
  });
}
