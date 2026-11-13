// The list, progress and country kept on this device, and how they meet the account's copy.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/store.dart';

int code(String c) => c.codeUnitAt(0) * 256 + c.codeUnitAt(1);

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('watcher-store-'));
  tearDown(() => dir.deleteSync(recursive: true));

  Store fresh() => Store(File('${dir.path}/watcher.json'));
  final now = DateTime.now().millisecondsSinceEpoch;

  test('a country chosen on the other device later wins over one kept here unsent', () {
    final s = fresh()..setRegion('US');
    s.saveProgress('film', 600, 6000);
    expect(s.unsent, isTrue);
    s.merge({
      'region': 'GB',
      'progress': {
        '#region': {'time': code('GB'), 'duration': 0, 'updated': now + 60000},
      },
    });
    expect(s.region, 'GB');
  });

  test('a country chosen here later wins over the account’s older one', () {
    final s = fresh()..setRegion('US');
    s.merge({
      'region': 'GB',
      'progress': {
        '#region': {'time': code('GB'), 'duration': 0, 'updated': now - 60000},
      },
    });
    expect(s.region, 'US');
    expect(s.unsent, isTrue, reason: 'the account still has to hear of it');
    expect((s.toSync()['progress'] as Map)['#region'], containsPair('time', code('US')));
  });

  test('an account copy from an app before dated countries still sets it', () {
    final s = fresh()..setRegion('US');
    s.markSent();
    // An older app on the other device chose GB and dated nothing.
    s.merge({
      'region': 'GB',
      'progress': {
        '#region': {'time': code('US'), 'duration': 0, 'updated': now},
      },
    });
    expect(s.region, 'GB');
    // Dated now, so it isn't undone the next time this device has something to send.
    s.saveProgress('film', 600, 6000);
    s.merge({'region': 'GB', 'progress': const {}});
    expect(s.region, 'GB');
  });

  test('a damaged entry in watcher.json is skipped, and the rest kept', () {
    File('${dir.path}/watcher.json').writeAsStringSync(
      jsonEncode({
        'progress': {
          'film': {'time': 60, 'duration': 6000, 'updated': 1},
          'broken': 'nonsense',
        },
        'list': ['film', 7, null],
        'region': 5,
        'owner': 'ravi',
      }),
    );
    final s = fresh();
    expect(s.progress.keys, ['film']);
    expect(s.list, ['film']);
    expect(s.region, 'IN');
    expect(s.owner, 'ravi');
    expect(s.started('film'), isTrue);
  });

  Title title(String slug, {int? year}) => Title(
    slug: slug,
    title: slug,
    year: year,
    type: 'movie',
    genres: const [],
    runtime: null,
    episodes: null,
    director: const [],
    cast: const [],
    poster: null,
    fold: slug,
  );

  test('searching "null" doesn’t find every title with no year', () {
    final found = search('null', '', [title('a'), title('b', year: 1999), title('nullarbor')]);
    expect(found.map((t) => t.slug), ['nullarbor']);
    expect(search('1999', '', [title('a'), title('b', year: 1999)]).map((t) => t.slug), ['b']);
  });

  test('a film saving its place again changes no page, but still reaches the account', () async {
    final s = Store(File('${dir.path}/watcher.json'), away: true);
    var told = 0, ticks = 0;
    s.addListener(() => told++);
    s.progressTicks.addListener(() => ticks++);
    s.saveProgress('film', 600, 6000);
    final shape = s.shape;
    expect(told, 1, reason: 'a title just started changes what pages show');
    s.saveProgress('film', 605, 6000);
    s.saveProgress('film', 610, 6000);
    expect(told, 1);
    expect(ticks, 2);
    expect(s.shape, shape);
    expect(s.unsent, isTrue);
    expect(s.resumeOf('film')?['time'], 610);
    s.saveProgress('other', 600, 6000);
    expect(told, 2, reason: 'another title is now the one watched last');
    // Nothing new from the account leaves the pages alone too.
    s.merge({'progress': const {}, 'list': const [], 'region': 'IN'});
    expect(told, 2);
    await s.flush();
    final saved = jsonDecode(File('${dir.path}/watcher.json').readAsStringSync()) as Map;
    expect(
      (saved['progress'] as Map)['film']['time'],
      610,
      reason: 'written, off the screen’s thread',
    );
  });

  test(
    'switching accounts keeps what the first one never sent, for when it signs in again',
    () async {
      final s = fresh()..belongTo('ravi');
      s.toggleList('dune');
      s.saveProgress('heat', 600, 6000);
      expect(s.unsent, isTrue);
      s.belongTo('sita');
      expect(s.list, isEmpty);
      expect(s.progress, isEmpty);
      expect(s.unsent, isFalse);
      s.toggleList('alien');
      s.markSent();
      s.belongTo('ravi');
      expect(s.list, ['dune']);
      expect(s.resumeOf('heat'), isNotNull);
      expect(s.unsent, isTrue, reason: 'sent now');
      expect(s.onlyProgress, isFalse);
      await s.flush();
      final again = fresh();
      expect(again.parked.keys, isEmpty, reason: 'sita had nothing waiting');
      again.belongTo('sita');
      expect(again.list, isEmpty, reason: 'what sita sent is on her account, not kept here');
    },
  );

  test('"In progress" follows changes to the store', () {
    final s = fresh();
    final rows = [title('a'), title('b')];
    List<String> inProgress() =>
        browse('all', {'viewing': 'in-progress'}, s, rows, 1).results.map((t) => t.slug).toList();
    expect(inProgress(), isEmpty);
    s.saveProgress('b/1:2', 600, 6000);
    expect(inProgress(), ['b']);
  });
}
