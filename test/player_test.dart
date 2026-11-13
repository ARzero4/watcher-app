import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/player/net_speed.dart';
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';
import 'package:watcher/player/watch_page.dart' show WatchPageState;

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
    // Whether a browser could play it doesn't count (b): only seeking and the host's answer do.
    expect(playOrder(list, null, null).map((s) => s.url), ['b', 'c', 'd', 'a']);
    expect(playOrder(list, null, 'x').first.url, 'd');
    expect(playOrder(list, streamKey('a'), 'x').first.url, 'a');
  });

  test('odd add-on values are left out rather than breaking the stream', () async {
    final odd = Stream({
      'url': 'https://example.invalid/film.mkv',
      'fileIdx': 2.0,
      'headers': {'Referer': 'https://example.invalid', 'X-Count': 3, 'Bad\nName': 'x'},
    });
    expect(odd.fileIdx, 2);
    expect(Stream({'url': 'u', 'fileIdx': 1e30}).fileIdx, isNull);
    expect(Stream({'url': 'u', 'fileIdx': 'three'}).fileIdx, isNull);
    // A name a request would refuse is left out, so it's never sent and the check still answers.
    expect(odd.headers.keys, ['Referer']);
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((r) => r.response.close());
    final local = Stream({
      'url': 'http://127.0.0.1:${server.port}/film.mkv',
      'headers': {'Bad\nName': 'x'},
    });
    expect(await checkStream(local, limit: const Duration(seconds: 2)), isTrue);
  });

  test('a size the add-on left out comes from the host, or from a number it sent', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      request.response
        ..statusCode = 206
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-0/2500000000');
      await request.response.close();
    });
    final plain = Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'});
    expect(StreamInfo.of(plain).size, isNull);
    expect(await checkStream(plain), isTrue);
    expect(StreamInfo.of(plain).size, '2.5 GB');
    final hinted = Stream({
      'url': 'u',
      'title': '💾 9 GB',
      'behaviorHints': {'videoSize': 1400000000},
    });
    expect(StreamInfo.of(hinted).size, '1.4 GB');
    expect(bitrateOf(StreamInfo.of(hinted), 100), '1.9 Mbps');
  });

  test('the connection is timed against a host, and only a faster reading raises it', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final piece = List<int>.filled(64 * 1024, 7);
    server.listen((request) async {
      request.response.statusCode = 206;
      for (var i = 0; i < 48; i++) {
        request.response.add(piece);
        await request.response.flush();
      }
      await request.response.close();
    });
    final dir = Directory.systemTemp.createTempSync('watcher-speed');
    addTearDown(() => dir.deleteSync(recursive: true));
    final speed = NetSpeed(PlayerPrefs(File('${dir.path}/player.json')));
    expect(speed.label, isNull);
    await speed.test([
      Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
      Stream({'url': 'magnet:?xt=1', 'kind': 'torrent'}),
    ]);
    final measured = speed.value!;
    expect(measured, greaterThan(0));
    expect(speed.label, startsWith('Speed: '));
    expect(speed.label, endsWith(' Mbps'));
    speed.saw(measured / 2);
    expect(speed.value, measured);
    speed.saw(measured * 2);
    expect(speed.value, measured * 2);
    // Carried over to the next start.
    expect(NetSpeed(PlayerPrefs(File('${dir.path}/player.json'))).value, isNotNull);
  });

  test('a test alongside a film never lowers the speed, and a failed one waits too', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    var asked = 0;
    server.listen((request) async {
      asked++;
      request.response.statusCode = 206;
      for (var i = 0; i < 24; i++) {
        request.response.add(List<int>.filled(64 * 1024, 7));
        await request.response.flush();
      }
      await request.response.close();
    });
    final dir = Directory.systemTemp.createTempSync('watcher-speed');
    addTearDown(() => dir.deleteSync(recursive: true));
    final prefs = PlayerPrefs(File('${dir.path}/player.json'))..set({'netSpeed': 1e12});
    final speed = NetSpeed(prefs);
    final host = [
      Stream({'url': 'http://127.0.0.1:${server.port}/film.mkv'}),
    ];
    await speed.test(host, alongside: true);
    expect(asked, greaterThan(0));
    expect(speed.value, 1e12, reason: 'the film shared the line, so the reading was low');
    // Within the wait, nothing is asked again.
    final before = asked;
    await speed.test(host, alongside: true);
    expect(asked, before);
    // A host that doesn't answer: the test fails, and still waits before the next.
    final dead = NetSpeed(prefs);
    final silent = [
      Stream({'url': 'http://127.0.0.1:1/film.mkv'}),
    ];
    await dead.test(silent);
    await dead.test(host);
    expect(asked, before, reason: 'a failed test waits like a good one');
  });

  test('player settings keep only what was chosen', () {
    final dir = Directory.systemTemp.createTempSync('watcher-prefs');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/player.json')
      ..writeAsStringSync('{"volume": 1.0, "speed": 1.5, "skip": 10}');
    final prefs = PlayerPrefs(file);
    expect(prefs.number('speed'), 1.5);
    prefs.set({'skip': 30});
    prefs.set({'speed': 1.0});
    // Old copies saved every default; those, and a setting put back, follow the default again.
    expect(file.readAsStringSync(), '{"skip":30}');
    expect(PlayerPrefs(file).get<int>('skip'), 30);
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
    expect(groups.last.name, 'Your files');
    expect(groups.first.items.first.id, '2');
    expect(groups.first.matched, isTrue);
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

  test('the best fit fills a screen of nearly the same shape and shows the rest whole', () {
    String fit(double w, double h, double sw, double sh, [String aspect = '']) =>
        bestFit(aspect: aspect, width: w, height: h, screenWidth: sw, screenHeight: sh);
    // A 16:9 film on a 16:10 laptop, and on a 20:9 phone held sideways.
    expect(fit(1920, 1080, 1440, 900), 'cover');
    expect(fit(1920, 1080, 2400, 1080), 'contain');
    // A 2.39:1 film on a 16:9 screen, and anything on a phone held upright.
    expect(fit(1920, 804, 1920, 1080), 'contain');
    expect(fit(1920, 1080, 412, 880), 'contain');
    // A forced ratio counts, not the file's.
    expect(fit(1920, 1080, 1920, 1080, '4:3'), 'contain');
    expect(fit(0, 0, 1920, 1080), 'contain');
  });

  test('subtitles are English until another language is chosen, and off stays off', () {
    final dir = Directory.systemTemp.createTempSync('watcher-sub');
    final file = File('${dir.path}/player.json');
    expect(PlayerPrefs(file).get<String>('subLang'), 'eng');
    // The old default, no language, is read as English too.
    file.writeAsStringSync('{"subLang": ""}');
    expect(PlayerPrefs(file).get<String>('subLang'), 'eng');
    // Turned off, the language is kept for turning them on again.
    file.writeAsStringSync('{"subtitles": false, "subLang": "hin"}');
    expect(PlayerPrefs(file).get<bool>('subtitles'), isFalse);
    expect(PlayerPrefs(file).get<String>('subLang'), 'hin');
    file.writeAsStringSync('{"subLang": "hin"}');
    expect(PlayerPrefs(file).get<String>('subLang'), 'hin');
    expect(WatchPageState.sameLanguage('en', 'eng'), isTrue);
    expect(WatchPageState.sameLanguage('English', 'eng'), isTrue);
    expect(WatchPageState.sameLanguage('hin', 'eng'), isFalse);
    expect(WatchPageState.sameLanguage('file', 'eng'), isFalse);
    dir.deleteSync(recursive: true);
  });

  test('English subtitles first, your own files next, then by name, the film’s file last', () {
    const file = Subtitle(id: 'track:3', url: '', lang: 'file', label: 'English');
    const own = Subtitle(id: 'own-a', url: 'a.srt', lang: 'own', label: 'a.srt');
    const eng = Subtitle(id: 'e', url: '/x', lang: 'eng');
    const hin = Subtitle(id: 'h', url: '/y', lang: 'hin');
    const ara = Subtitle(id: 'a', url: '/z', lang: 'ara');
    final names = [
      for (final g in subtitleGroups([file, hin, eng, ara, own], null)) g.lang,
    ];
    expect(names, ['eng', 'own', 'ara', 'hin', 'file']);
  });

  test('C turns subtitles on in the last language, then English, then the first', () {
    Subtitle sub(String id, String lang, [String? label]) =>
        Subtitle(id: id, url: 'u$id', lang: lang, label: label);
    final mixed = subtitleGroups([
      sub('a', 'ara'),
      sub('h', 'hin'),
      sub('e', 'eng'),
      sub('f', 'file', 'English (SDH)'),
    ], null);
    expect(subtitlesToTurnOn(mixed, 'eng')?.id, 'e');
    expect(subtitlesToTurnOn(mixed, 'hin')?.id, 'h');
    // A language that isn't on offer: English instead, not Arabic, which sorts first.
    expect(subtitlesToTurnOn(mixed, 'fre')?.id, 'e');
    final inFile = subtitleGroups([sub('a', 'ara'), sub('f', 'file', 'English (SDH)')], null);
    expect(subtitlesToTurnOn(inFile, 'eng')?.id, 'f');
    expect(subtitlesToTurnOn(subtitleGroups([sub('a', 'ara')], null), 'eng')?.id, 'a');
    expect(subtitlesToTurnOn(const [], 'eng'), isNull);
  });
}
