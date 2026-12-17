import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart' as data;
import 'package:watcher/player/audio.dart' show Surround;
import 'package:watcher/player/engine.dart' show OutsidePlayer;
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:watcher/player/net_speed.dart';
import 'package:watcher/player/player_menu.dart' show addPicked;
import 'package:watcher/player/prefs.dart';
import 'package:watcher/player/stream_info.dart';
import 'package:watcher/player/streams.dart';
import 'package:watcher/player/watch_page.dart'
    show WatchPageState, nextCopyAfter, subtitleOutline, swipeChanges;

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
      ..writeAsStringSync('{"volume": 1.0, "speed": 1.5, "subSize": 100}');
    final prefs = PlayerPrefs(file);
    expect(prefs.number('speed'), 1.5);
    prefs.set({'subSize': 130});
    prefs.set({'speed': 1.0});
    // Old copies saved every default; those, and a setting put back, follow the default again.
    expect(file.readAsStringSync(), '{"subSize":130}');
    expect(PlayerPrefs(file).get<int>('subSize'), 130);
  });

  test('a damaged settings file: values of the wrong kind and bad ratios are left out', () {
    final dir = Directory.systemTemp.createTempSync('watcher-prefs');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/player.json')
      ..writeAsStringSync('{"speed": "fast", "muted": 1, "aspect": "16:0", "subSize": 120}');
    final prefs = PlayerPrefs(file);
    expect(prefs.number('speed'), 1.0);
    expect(prefs.get<bool>('muted'), isFalse);
    expect(prefs.get<String>('aspect'), '');
    expect(prefs.get<int>('subSize'), 120);
    file.writeAsStringSync('{"aspect": "x:y"}');
    expect(PlayerPrefs(file).get<String>('aspect'), '');
    file.writeAsStringSync('{"aspect": "21:9"}');
    expect(PlayerPrefs(file).get<String>('aspect'), '21:9');
    // A ratio that doesn't read is the film's own, never an error or a division by zero.
    expect(pictureScale(aspect: '4:0', width: 1920, height: 1080), (1.0, 1.0));
    expect(pictureScale(aspect: 'wide', width: 1920, height: 1080), (1.0, 1.0));
    expect(
      bestFit(aspect: '1:', width: 1920, height: 1080, screenWidth: 1920, screenHeight: 1080),
      'cover',
    );
  });

  test('settings no longer offered are dropped, and the sound and intro ones mapped', () {
    final dir = Directory.systemTemp.createTempSync('watcher-prefs');
    addTearDown(() => dir.deleteSync(recursive: true));
    PlayerPrefs open(Map<String, Object?> saved) {
      final file = File('${dir.path}/player.json')..writeAsStringSync(jsonEncode(saved));
      return PlayerPrefs(file);
    }

    final old = open({
      'rotate': 90,
      'flipX': true,
      'flipY': true,
      'contrast': 1.4,
      'saturate': 0.5,
      'gamma': 1.2,
      'skip': 30,
      'syncSubtitles': false,
      'subColor': 'ffe066',
      'loadPaused': false,
      'volume': 0.4,
      'boost': 2.0,
      'brightness': 1.3,
      'eq': [4, 1, -1, 2, 4],
      'autoSkip': true,
      'skipButtons': true,
    });
    // Rewritten at once without them; brightness kept.
    final saved = jsonDecode(old.file.readAsStringSync()) as Map;
    expect(saved.keys.toSet(), {'brightness', 'soundStyle', 'intros'});
    expect(old.number('brightness'), 1.3);
    expect(old.soundStyle, 'music');
    expect(old.intros, 'auto');
    expect(old.values.containsKey('loadPaused'), isFalse, reason: 'no longer read at all');
    // Night mode wins, then Clearer voices, then a preset's bands; custom bands are Normal.
    expect(open({'nightMode': true, 'voiceBoost': true}).soundStyle, 'night');
    expect(
      open({
        'voiceBoost': true,
        'eq': [4, 1, -1, 2, 4],
      }).soundStyle,
      'voices',
    );
    expect(
      open({
        'eq': [-6, -2, 2, 2, -2],
      }).soundStyle,
      'night',
    );
    expect(
      open({
        'eq': [1, 2, 3, 4, 5],
      }).soundStyle,
      'normal',
    );
    expect(
      open({
        'eq': [-3, -1, 4, 3, 0],
      }).soundStyle,
      'voices',
    );
    // The buttons turned off, intros off; only buttons on, a button.
    expect(open({'skipButtons': false}).intros, 'off');
    expect(open({'skipButtons': true, 'autoSkip': false}).intros, 'button');
    // Chosen the new way already: kept.
    expect(open({'soundStyle': 'normal', 'nightMode': true}).soundStyle, 'normal');
    expect(open({'intros': 'off', 'autoSkip': true}).intros, 'off');
    // Rubbish saved: the defaults.
    final rubbish = open({'soundStyle': 'loud', 'intros': 7});
    expect((rubbish.soundStyle, rubbish.intros), ('normal', 'button'));
  });

  test('the speakers are automatic on a phone, whatever was chosen', () {
    final dir = Directory.systemTemp.createTempSync('watcher-prefs');
    addTearDown(() {
      PlayerPrefs.phoneSpeakersFor = null;
      dir.deleteSync(recursive: true);
    });
    final file = File('${dir.path}/player.json')..writeAsStringSync('{"surround": "surround51"}');
    final prefs = PlayerPrefs(file);
    PlayerPrefs.phoneSpeakersFor = false;
    expect(prefs.surround, Surround.surround51);
    PlayerPrefs.phoneSpeakersFor = true;
    expect(prefs.surround, Surround.automatic);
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
          response.statusCode = 500;
        case '/busy':
          // Busy for a moment (a debrid account at its limit): can't tell, not dead.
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
      for (final path in ['/film.mkv', '/gone', '/broken', '/busy', '/refuses', '/page', '/hangs'])
        checkStream(stream(at(path)), limit: limit),
    ]);
    expect(results, [true, false, false, null, null, false, null]);
    // Seven hosts, one of them silent, in about the time of one.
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

  test('an episode not aired yet is never the next one', () {
    final now = DateTime(2026, 12, 9);
    final aired = data.Episode(1, 'A', null, null, null, DateTime(2026, 12, 1));
    final today = data.Episode(2, 'B', null, null, null, DateTime(2026, 12, 9));
    final coming = data.Episode(3, 'C', null, null, null, DateTime(2027, 1, 5));
    final seasons = [
      data.Season(1, [aired, today, coming]),
    ];
    // Aired today: out tomorrow, so not yet.
    expect(nextEpisode(seasons, '1:1', now: now), isNull);
    expect(nextEpisode(seasons, '1:1', now: DateTime(2026, 12, 10)), '1:2');
    expect(nextEpisode(seasons, '1:2', now: DateTime(2027, 2, 1)), '1:3');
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

  test('another player is handed only a web address or a file, never what reads as an option', () {
    expect(OutsidePlayer.takes('https://cdn.example/film.mkv'), isTrue);
    expect(OutsidePlayer.takes('http://127.0.0.1:4000/film/1/0'), isTrue);
    expect(OutsidePlayer.takes('file:///home/a/film.mkv'), isTrue);
    expect(OutsidePlayer.takes(Platform.isWindows ? r'C:\films\a.mkv' : '/films/a.mkv'), isTrue);
    for (final bad in [
      '',
      '--lua=evil.lua',
      '-I dummy',
      '--http-proxy=x https://a',
      'magnet:?xt=urn:btih:abc',
      'relative/film.mkv',
      'https://',
      'https://a.example/x\n--y',
    ]) {
      expect(OutsidePlayer.takes(bad), isFalse, reason: bad);
    }
  });

  test('a copy switched to mid-film that won\'t play goes back to the one that played', () {
    const order = ['a', 'b', 'c', 'd'];
    // Playing a, the last copy chosen: back to a, not past the end (which closed the film).
    expect(nextCopyAfter(order, at: 3, failed: 'd', played: 'a', broken: {'d'}), 0);
    // Playing c, a copy before it chosen: back to c, not on to those that failed already.
    expect(nextCopyAfter(order, at: 0, failed: 'a', played: 'c', broken: {'a', 'b'}), 2);
    // The copy that was playing is the one that failed: on down the list, past broken ones.
    expect(nextCopyAfter(order, at: 0, failed: 'a', played: 'a', broken: {'a', 'b'}), 2);
    // Nothing played yet: the next one not broken; none left is past the end.
    expect(nextCopyAfter(order, at: 1, failed: 'b', broken: {'b', 'c'}), 3);
    expect(nextCopyAfter(order, at: 2, failed: 'c', broken: {'c', 'd'}), 4);
    // The copy played failed before too: not gone back to.
    expect(nextCopyAfter(order, at: 3, failed: 'd', played: 'a', broken: {'a', 'd'}), 4);
  });

  test('brightness swipes only where brightness can be set', () {
    expect(swipeChanges(100, 1000, android: true), 'light');
    expect(swipeChanges(900, 1000, android: true), 'volume');
    expect(swipeChanges(100, 1000, android: false), 'volume');
  });

  test('picture and sound settings', () {
    expect(level(1), 0);
    expect(level(2), 100);
    expect(level(0.5), -50);
    final (x, y) = pictureScale(aspect: '4:3', width: 1920, height: 1080);
    expect(x, closeTo(0.75, 0.001));
    expect(y, 1);
    expect(soundFilters('normal'), isEmpty);
    expect(soundFilters('night').single, contains('acompressor'));
    expect(soundFilters('voices').single, contains('f=2500'));
    expect(soundFilters('music').single, startsWith('lavfi=[equalizer=f=60'));
    expect(soundStyles.values, ['Normal', 'Clearer voices', 'Night', 'Music']);
  });

  test('Clearer voices on 5.1 and 7.1 brings the centre channel forward', () {
    expect(
      centreMix('5.1'),
      'pan=stereo|FL=0.5*FL+1.0*FC+0.35*BL+0.2*LFE|FR=0.5*FR+1.0*FC+0.35*BR+0.2*LFE',
    );
    expect(centreMix('5.1(side)'), contains('0.35*SL'));
    expect(centreMix('7.1'), contains('0.35*SL+0.35*BL'));
    expect(centreMix('stereo'), isNull);
    expect(centreMix(null), isNull);
    final five = soundFilters('voices', centre: '5.1').single;
    expect(five, startsWith('lavfi=[pan=stereo|'));
    expect(five, endsWith('alimiter=limit=0.97]'));
    // Stereo, or speakers that keep every channel: the usual lift of speech's band.
    expect(soundFilters('voices', centre: 'stereo').single, contains('f=2500'));
    expect(soundFilters('night', centre: '5.1').single, contains('acompressor'));
  });

  test('subtitles outlined all round, thicker as they grow', () {
    final small = subtitleOutline(12);
    expect(small, hasLength(8));
    expect(small.map((s) => s.offset.dx.abs()).reduce((a, b) => a > b ? a : b), 1.5);
    expect(subtitleOutline(60).first.offset.dx, -4);
  });

  test('skip length: one of the choices, 10 s at first', () {
    final dir = Directory.systemTemp.createTempSync('skip');
    final p = PlayerPrefs(File('${dir.path}/player.json'));
    expect(p.skipSeconds, 10);
    p.set({'skipBy': 30});
    expect(p.skipSeconds, 30);
    p.set({'skipBy': 7});
    expect(p.skipSeconds, 10);
    p.flush();
    dir.deleteSync(recursive: true);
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

  test(
    'each subtitle fetched has a file of its own, written whole before it has its name',
    () async {
      final dir = Directory.systemTemp.createTempSync('watcher-sub-files');
      addTearDown(() => dir.deleteSync(recursive: true));
      final a = await writeSubtitleFile(dir.path, 'abc', 'WEBVTT\n\nfirst');
      final b = await writeSubtitleFile(dir.path, 'abc', 'WEBVTT\n\nsecond');
      // The same subtitle fetched twice (the mini player and a full one): two files, neither
      // written over the other.
      expect(a, isNot(b));
      expect(File(a).readAsStringSync(), contains('first'));
      expect(File(b).readAsStringSync(), contains('second'));
      // Nothing half written is left beside them.
      expect(dir.listSync().map((e) => e.path).where((p) => p.endsWith('.part')), isEmpty);
      // Each is one its player deletes as it closes; a subtitle of the viewer's own isn't.
      expect(fetchedSubtitle(a), isTrue);
      expect(fetchedSubtitle('/home/me/Films/film.vtt'), isFalse);
      expect(fetchedSubtitle('https://subs.example/watcher-sub-x.vtt'), isFalse);
    },
  );

  test('a subtitle file picked after the player closed is not added to it', () async {
    final added = <String>[];
    void add(String path, String name) => added.add(path);
    await addPicked(
      Future.value(XFile('/f/a.srt', name: 'a.srt')),
      still: () => true,
      add: add,
    );
    expect(added, ['/f/a.srt']);
    await addPicked(
      Future.value(XFile('/f/b.srt', name: 'b.srt')),
      still: () => false,
      add: add,
    );
    await addPicked(Future.value(null), still: () => true, add: add);
    expect(added, ['/f/a.srt']);
  });
}
