// What mpv writes as an error that says nothing of whether a copy plays (watch_page.dart's
// harmlessError): until 1.0.29 two of these, at every copy opened, made the player leave nearly
// every web copy after 1.5 s.
import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/watch_page.dart' show harmlessError;

void main() {
  test('settings and extra files are harmless; a film that will not open is not', () {
    for (final m in [
      'The demuxer-lavf-probesize option must be >= 32: 0',
      "Cannot open file '': No such file or directory",
      'Failed to open .',
      'Can not open external file .',
      'Error parsing option http-header-fields',
    ]) {
      expect(harmlessError(m), isTrue, reason: m);
    }
    for (final m in [
      'Failed to open http://127.0.0.1:52811/abc/film.mkv.',
      'Failed to recognize file format.',
      'loading failed',
      'HTTP error 404 Not Found',
    ]) {
      expect(harmlessError(m), isFalse, reason: m);
    }
  });
}
