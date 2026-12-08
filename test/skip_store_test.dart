import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/access/access_client.dart';
import 'package:watcher/player/segments.dart';
import 'package:watcher/player/skip_store.dart';

// Keeps what's sent, and answers [answer], or fails to send when [down].
class _Api implements Api {
  _Api({this.answer = const {}, this.down = false, this.hold});

  final Map<String, dynamic> answer;
  final bool down;
  // Answers only once this completes, when given.
  final Future<void>? hold;
  final sent = <(String, Map<String, dynamic>?)>[];

  @override
  Future<Answer> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String> headers = const {},
  }) async {
    sent.add((path, body));
    await hold;
    if (down) throw const SocketException('no connection');
    return Answer(http: 200, data: answer);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-skips'));
  tearDown(() => dir.deleteSync(recursive: true));

  SkipStore withSaved(Map<String, Object?> saved) {
    final file = File('${dir.path}/skips.json')..writeAsStringSync(jsonEncode(saved));
    return SkipStore(file);
  }

  test('reads a series’ kept times, credits with no end running to the end', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    final store = withSaved({
      'tt0903747': {
        'at': now,
        'state': 'ready',
        'episodes': {
          '1:1': {
            'intro': [10, 70],
            'recap': null,
            'credits': [2500, null],
          },
          '1:2': {
            'intro': [80, 20],
            'recap': null,
            'credits': null,
          },
        },
      },
    });
    final times = store.timesFor('tt0903747', 1, 1)!;
    expect(times.intro, (start: 10.0, end: 70.0));
    expect(times.recap, isNull);
    expect(times.credits, (start: 2500.0, end: double.infinity));
    // An intro ending before it starts is no use, and then there's nothing for that episode.
    expect(store.timesFor('tt0903747', 1, 2), isNull);
    expect(store.timesFor('tt0903747', 9, 9), isNull);
    expect(store.timesFor('tt0000001', 1, 1), isNull);
  });

  test('asks again only when a series is new to it, being found, or old', () {
    final now = DateTime(2026, 11, 4);
    int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;
    final store = withSaved({
      'ready': {'at': ago(const Duration(days: 2)), 'state': 'ready'},
      'readyOld': {'at': ago(const Duration(days: 8)), 'state': 'ready'},
      'none': {'at': ago(const Duration(days: 20)), 'state': 'none'},
      'noneOld': {'at': ago(const Duration(days: 31)), 'state': 'none'},
      'finding': {'at': ago(const Duration(seconds: 10)), 'state': 'fetching'},
      'findingOld': {'at': ago(const Duration(seconds: 30)), 'state': 'fetching'},
    });
    expect(store.due('never', now: now), isTrue);
    expect(store.due('ready', now: now), isFalse);
    expect(store.due('readyOld', now: now), isTrue);
    expect(store.due('none', now: now), isFalse);
    expect(store.due('noneOld', now: now), isTrue);
    expect(store.due('finding', now: now), isFalse);
    expect(store.due('findingOld', now: now), isTrue);
  });

  test('one with none is asked again after two weeks while airing, else a month', () {
    final now = DateTime(2026, 11, 25);
    int ago(int days) => now.subtract(Duration(days: days)).millisecondsSinceEpoch;
    final store = withSaved({
      'airing': {'at': ago(15), 'state': 'none', 'airing': true},
      'airingNew': {'at': ago(10), 'state': 'none', 'airing': true},
      'ended': {'at': ago(15), 'state': 'none', 'airing': false},
    });
    expect(store.due('airing', now: now), isTrue);
    expect(store.due('airingNew', now: now), isFalse);
    expect(store.due('ended', now: now), isFalse);
    expect(airingOf('Returning Series'), isTrue);
    expect(airingOf('Ended'), isFalse);
    expect(airingOf(null), isNull);
  });

  test('sends whether a series is airing, and keeps it with the answer', () async {
    final store = withSaved({});
    final api = _Api(answer: {'state': 'none', 'episodes': {}});
    await store.ask(api, 'tt0000001', [(1, 1)], want: (1, 1), airing: true);
    expect(api.sent.single.$2!['airing'], isTrue);
    await store.ask(api, 'tt0000002', [(1, 1)]);
    expect(api.sent.last.$2!.containsKey('airing'), isFalse);
    final again = SkipStore(store.file);
    final at = DateTime.now();
    expect(again.due('tt0000001', now: at.add(const Duration(days: 15))), isTrue);
    expect(again.due('tt0000002', now: at.add(const Duration(days: 15))), isFalse);
  });

  test('asks for the same series and episode under way at once share one request', () async {
    final store = withSaved({});
    final held = Completer<void>();
    final api = _Api(answer: {'state': 'fetching', 'episodes': {}}, hold: held.future);
    final first = store.ask(api, 'tt0000003', [(1, 1), (1, 2)], want: (1, 1));
    // Another copy starting while the first ask is under way.
    final second = store.ask(api, 'tt0000003', [(1, 1), (1, 2)], want: (1, 1));
    // The next episode is its own ask.
    final other = store.ask(api, 'tt0000003', [(1, 1), (1, 2)], want: (1, 2));
    held.complete();
    expect(await Future.wait([first, second, other]), [true, true, true]);
    expect(api.sent, hasLength(2));
    // Once it's answered, a later ask is sent again.
    await store.ask(api, 'tt0000003', [(1, 1), (1, 2)], want: (1, 1));
    expect(api.sent, hasLength(3));
  });

  test(
    'times found here are used at once, sent to the service, and kept past its answers',
    () async {
      final store = withSaved({
        'tt0903747': {
          'at': DateTime.now().millisecondsSinceEpoch,
          'state': 'ready',
          'episodes': {
            '1:1': {
              'intro': [10, 70],
              'recap': null,
              'credits': null,
            },
          },
        },
      });
      final api = _Api(down: true);
      // Sending fails, which is let go: the times are kept here all the same.
      await store.report(
        api,
        imdb: 'tt0903747',
        season: 1,
        episode: 1,
        intro: (start: 12, end: 72),
        credits: (start: 2500, end: double.infinity),
        method: 'matched',
        confidence: 0.9,
        length: 2600,
      );
      expect(api.sent.single.$1, '/v1/segments/report');
      expect(api.sent.single.$2, {
        'imdb': 'tt0903747',
        'season': 1,
        'episode': 1,
        'method': 'matched',
        'confidence': 0.9,
        'length': 2600.0,
        'intro': {'start': 12.0, 'end': 72.0},
        'credits': {'start': 2500.0, 'end': null},
      });
      // The service's intro comes before one matched here; the credits it hadn't.
      var times = store.timesFor('tt0903747', 1, 1)!;
      expect(times.intro, (start: 10.0, end: 70.0));
      expect(times.credits, (start: 2500.0, end: double.infinity));
      // A hand mark comes before the service's.
      await store.report(
        _Api(),
        imdb: 'tt0903747',
        season: 1,
        episode: 1,
        intro: (start: 15, end: 75),
        method: 'hand',
      );
      times = store.timesFor('tt0903747', 1, 1)!;
      expect(times.intro, (start: 15.0, end: 75.0));
      expect(times.credits, (start: 2500.0, end: double.infinity));
      // A series never asked about gets them too, and is still due to be asked.
      final hand = _Api();
      await store.report(
        hand,
        imdb: 'tt1520211',
        season: 2,
        episode: 3,
        recap: (start: 0, end: 40),
        method: 'hand',
        confidence: 1,
      );
      expect(hand.sent.single.$2!.containsKey('confidence'), isFalse);
      expect(store.timesFor('tt1520211', 2, 3)!.recap, (start: 0.0, end: 40.0));
      expect(store.due('tt1520211'), isTrue);
      // The service's next answer doesn't lose them, and they're kept on disk.
      await store.ask(_Api(answer: {'state': 'none', 'episodes': {}}), 'tt1520211', [(2, 3)]);
      final again = SkipStore(store.file);
      expect(again.timesFor('tt1520211', 2, 3)!.recap, (start: 0.0, end: 40.0));
      expect(again.timesFor('tt0903747', 1, 1)!.intro, (start: 15.0, end: 75.0));
    },
  );

  test('hand marks come before the catalogue’s times, which come before the service’s', () async {
    final store = withSaved({
      'tt0903747': {
        'at': DateTime.now().millisecondsSinceEpoch,
        'state': 'ready',
        'episodes': {
          '1:1': {
            'intro': [10, 70],
            'recap': [0, 30],
            'credits': [2400, null],
          },
        },
      },
    });
    const catalogue = SkipTimes(intro: (start: 20, end: 80));
    // The catalogue's intro over the service's; the parts it hasn't from the service.
    var times = store.timesFor('tt0903747', 1, 1, catalogue: catalogue)!;
    expect(times.intro, (start: 20.0, end: 80.0));
    expect(times.recap, (start: 0.0, end: 30.0));
    expect(times.credits, (start: 2400.0, end: double.infinity));
    // Credits marked by hand count where the catalogue has only an intro.
    await store.report(
      _Api(),
      imdb: 'tt0903747',
      season: 1,
      episode: 1,
      credits: (start: 2450, end: double.infinity),
      method: 'hand',
    );
    times = store.timesFor('tt0903747', 1, 1, catalogue: catalogue)!;
    expect(times.intro, (start: 20.0, end: 80.0));
    expect(times.credits, (start: 2450.0, end: double.infinity));
    // A series this device knows nothing of: the catalogue's alone.
    expect(store.timesFor('tt0000001', 1, 1, catalogue: catalogue)!.intro, catalogue.intro);
    expect(store.timesFor('tt0000001', 1, 1), isNull);
  });
}
