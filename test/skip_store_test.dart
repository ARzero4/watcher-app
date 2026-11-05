import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/player/skip_store.dart';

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
}
