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

  test('"In progress" follows changes to the store', () {
    final s = fresh();
    final rows = [title('a'), title('b')];
    List<String> inProgress() => browse('all', {'viewing': 'in-progress'}, s, rows, 1)
        .results
        .map((t) => t.slug)
        .toList();
    expect(inProgress(), isEmpty);
    s.saveProgress('b/1:2', 600, 6000);
    expect(inProgress(), ['b']);
  });
}
