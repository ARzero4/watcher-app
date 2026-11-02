import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/streams.dart';

Stream stream(
  String url, {
  String? binge,
  bool stuck = false,
  bool risky = false,
  String kind = 'file',
}) => Stream({
  'url': url,
  'kind': kind,
  'addon': 'A',
  'name': url,
  if (stuck) 'seeks': false,
  if (risky) 'uncertain': true,
  if (binge != null) 'behaviorHints': {'bingeGroup': binge},
});

void main() {
  test('streams are tried in the site\'s order', () {
    final list = [
      stream('a', stuck: true),
      stream('b', risky: true),
      stream('c'),
      stream('d', binge: 'x'),
      stream('e', kind: 'link'),
    ];
    expect(playOrder(list, null, null).map((s) => s.url), ['c', 'd', 'b', 'a']);
    expect(playOrder(list, null, 'x').first.url, 'd');
    expect(playOrder(list, streamKey('a'), 'x').first.url, 'a');
  });

  test('every stream is checked at once, and only a clear no rules one out', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/gone':
          response.statusCode = 404;
        case '/broken':
          response.statusCode = 503;
        case '/refuses':
          response.statusCode = 403;
        case '/page':
          response.headers.contentType = ContentType.html;
        case '/hangs':
          return; // never answers
        default:
          response.statusCode = 206;
      }
      await response.close();
    });
    String at(String path) => 'http://127.0.0.1:${server.port}$path';
    const limit = Duration(milliseconds: 500);
    final clock = Stopwatch()..start();
    final results = await Future.wait([
      for (final path in ['/film.mkv', '/gone', '/broken', '/refuses', '/page', '/hangs'])
        checkStream(stream(at(path)), limit: limit),
    ]);
    expect(results, [true, false, false, null, false, null]);
    // Six hosts, one of them silent, in about the time of one.
    expect(clock.elapsedMilliseconds, lessThan(1500));
    expect(await checkStream(stream('http://127.0.0.1:1/x')), isFalse);
    expect(await checkStream(stream('C:/no/such/file.mkv')), isFalse);
  });

  test('addresses and names', () {
    expect(watchHref('film', null), '/watch/film');
    expect(watchHref('show', '1:2', {'pick': 'k'}), '/watch/show?ep=1%3A2&pick=k');
    expect(episodeLabel('2:5'), 'Season 2, episode 5');
    expect(leftOut({'torrent': 2, 'insecure': 1}), '2 torrents and 1 on an insecure link');
    expect(languageName('hin'), 'Hindi');
    expect(parseTime('1:02:03'), 3723);
    expect(parseTime('90'), 90);
    expect(parseTime('1:x'), isNull);
  });

  test('the next episode runs on into the next season, past specials', () {
    const e = data.Episode(1, 'A', null, null, null);
    const f = data.Episode(2, 'B', null, null, null);
    final seasons = [
      data.Season(0, const [e]),
      data.Season(1, const [e, f]),
      data.Season(2, const [e]),
    ];
    expect(nextEpisode(seasons, '1:1'), '1:2');
    expect(nextEpisode(seasons, '1:2'), '2:1');
    expect(nextEpisode(seasons, '2:1'), isNull);
  });

  test('subtitles group by language, closest release first', () {
    const a = Subtitle(id: '1', url: 'u', lang: 'eng', release: 'Other.Cut');
    const b = Subtitle(id: '2', url: 'u', lang: 'eng', release: 'Film.2019.WEB-DL');
    const c = Subtitle(id: '3', url: 'u', lang: 'own', label: 'mine.srt');
    final groups = subtitleGroups([a, b, c], stream('Film 2019 WEB DL'));
    expect(groups.first.name, 'Your files');
    expect(groups.last.items.first.id, '2');
    expect(groups.last.matched, isTrue);
  });

  test('picture and sound settings', () {
    expect(level(1), 0);
    expect(level(2), 100);
    expect(level(0.5), -50);
    final (x, y) = pictureScale(
      zoom: 1,
      flipX: true,
      flipY: false,
      aspect: '4:3',
      width: 1920,
      height: 1080,
    );
    expect(x, closeTo(-0.75, 0.001));
    expect(y, 1);
    expect(equaliser(const [0, 0, 0, 0, 0]), '');
    expect(equaliser(const [3, 0, 0, 0, 0]), 'lavfi=[equalizer=f=60:t=o:w=1.5:g=3]');
    expect(presetName(const [-3, -1, 4, 3, 0]), 'Voices');
    expect(presetName(const [1, 1, 1, 1, 1]), 'Custom');
  });
}
