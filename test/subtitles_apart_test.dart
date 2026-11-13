import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/streams.dart';
import 'package:watcher/player/subtitles_apart.dart';

void main() {
  test('subtitles asked for apart join the list once each, and the rest of it stays', () {
    const a = Subtitle(id: 'a', url: '/api/subtitle?u=a', lang: 'eng');
    const b = Subtitle(id: 'b', url: '/api/subtitle?u=b', lang: 'fre');
    final found = StreamAnswer(
      streams: [
        Stream({'url': 'https://cdn.example/a.mp4', 'kind': 'file'}),
      ],
      subtitles: const [a],
      skipped: 2,
      failed: const ['Slow'],
    );
    final joined = withSubtitles(found, const [a, b]);
    expect(joined.subtitles.map((s) => s.id), ['a', 'b']);
    expect(joined.streams, same(found.streams));
    expect(joined.skipped, 2);
    expect(joined.failed, ['Slow']);
  });
}
