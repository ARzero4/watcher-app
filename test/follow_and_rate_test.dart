// Not for me, finished episodes, and the episodes of followed series out lately.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/coming.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/home/for_you.dart';

Title title(String slug, {List<String> genres = const ['Drama'], String type = 'movie'}) => Title(
  slug: slug,
  title: slug,
  year: 2001,
  type: type,
  genres: genres,
  runtime: 100,
  episodes: null,
  director: const [],
  cast: const [],
  poster: 'p',
);

String day(DateTime d) => '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}';

// A catalogue in the first format with just series episodes: [number, name, year, runtime,
// still, aired].
Catalogue catalogueWith(String folder, Map<String, List<List<Object>>> seasons) {
  final path = '$folder/c-${DateTime.now().microsecondsSinceEpoch}.db';
  final db = sqlite3.open(path)
    ..execute('CREATE TABLE pages (key TEXT PRIMARY KEY, page TEXT)')
    ..execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)')
    ..execute('CREATE TABLE details (slug TEXT PRIMARY KEY, record TEXT)')
    ..execute('CREATE TABLE episodes (slug TEXT PRIMARY KEY, seasons TEXT)')
    ..execute("INSERT INTO pages VALUES ('genres', '[\"Drama\"]')");
  for (final MapEntry(:key, :value) in seasons.entries) {
    db.execute('INSERT INTO episodes VALUES (?, ?)', [
      key,
      jsonEncode([
        [1, value],
      ]),
    ]);
  }
  db.close();
  return Catalogue(path);
}

void main() {
  late Directory folder;
  setUp(() => folder = Directory.systemTemp.createTempSync('watcher-follow-'));
  tearDown(() => folder.deleteSync(recursive: true));
  Store store() => Store(File('${folder.path}/watcher.json'));

  test('Not for me is kept and synced, and taken back; an older copy\'s thumbs up is nothing', () {
    final s = store()..setRating('heat', -1);
    expect(s.rating('heat'), -1);
    expect(s.ratings, {'heat': -1});
    expect(s.unsent, isTrue);
    s.setRating('heat', 0);
    expect(s.ratings, isEmpty);
    // Not a place to resume from, and not a title watched.
    expect(s.continueWatching, isEmpty);
    final again = Store(File('${folder.path}/watcher.json'))..merge({'progress': s.progress});
    expect(again.rating('heat'), 0);
    // A thumbs up an older copy set (time 1) counts for nothing.
    final old = store()
      ..merge({
        'progress': {
          '#rate/up': {'time': 1, 'duration': 1, 'updated': 1},
          '#rate/down': {'time': 2, 'duration': 1, 'updated': 1},
        },
      });
    expect(old.rating('up'), 0);
    expect(old.ratings, {'down': -1});
  });

  test('a finished episode is told apart from one taken out of Continue watching', () {
    final s = store()
      ..saveProgress('show/1:1', 2390, 2400)
      ..saveProgress('show/1:2', 600, 2400)
      ..forgetResume('show');
    expect(s.finished('show/1:1'), isTrue);
    expect(s.finished('show/1:2'), isFalse);
  });

  test('Not for me never starts "Because you watched", and pushes alike titles back', () async {
    final rows = [
      title('seed', genres: ['Crime', 'Thriller']),
      title('a', genres: ['Crime', 'Thriller']),
      title('b', genres: ['Crime', 'Thriller', 'Horror']),
      title('disliked', genres: ['Horror', 'Thriller']),
      title('older', genres: ['Crime', 'Thriller']),
    ];
    final by = {for (final m in rows) m.slug: m};
    final s = store()..saveProgress('older', 600, 6000);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    s.saveProgress('seed', 600, 6000);
    expect(lastWatched(s, by)?.slug, 'seed');
    s.setRating('seed', -1);
    expect(lastWatched(s, by)?.slug, 'older');

    final seed = by['seed']!;
    expect(alike(seed, rows, s, unseenOnly: false).map((m) => m.slug), contains('b'));
    s.setRating('disliked', -1);
    final like = alike(seed, rows, s, unseenOnly: false).map((m) => m.slug).toList();
    expect(like, isNot(contains('disliked')));
    expect(like.indexOf('a'), lessThan(like.indexOf('b')), reason: 'b is like the one disliked');
  });

  test('episodes out lately, for followed series only', () {
    final now = DateTime(2026, 12, 7, 15);
    final catalogue = catalogueWith(folder.path, {
      'followed': [
        [1, 'Old', 2026, 0, 0, day(DateTime(2026, 11, 1))],
        [2, 'New', 2026, 0, 0, day(DateTime(2026, 12, 5))],
        [3, 'Today', 2026, 0, 0, day(DateTime(2026, 12, 7))],
        [4, 'Next week', 2026, 0, 0, day(DateTime(2026, 12, 14))],
        [5, 'No day', 2026, 0, 0],
      ],
      'other': [
        [1, 'Not followed', 2026, 0, 0, day(DateTime(2026, 12, 6))],
      ],
    });
    addTearDown(catalogue.close);
    final s = store()..toggleList('followed');
    final fresh = newEpisodesFor(s, catalogue, DateTime(2026, 12, 1), now: now);
    // One aired today counts as out from tomorrow: the broadcaster's day is behind India's.
    expect(fresh.map((e) => e.name), ['New']);
    expect(fresh.first.ep, '1:2');
    final tomorrow = DateTime(2026, 12, 8, 0, 5);
    expect(newEpisodesFor(s, catalogue, DateTime(2026, 12, 1), now: tomorrow).map((e) => e.name), [
      'New',
      'Today',
    ]);
    s.saveProgress('followed/1:2', 2390, 2400);
    expect(newEpisodesFor(s, catalogue, DateTime(2026, 12, 1), now: tomorrow).map((e) => e.name), [
      'Today',
    ], reason: 'one already watched isn\'t new');
    // Read once and handed over.
    final seasons = followedSeasons(s, catalogue);
    expect(
      newEpisodesFor(s, catalogue, DateTime(2026, 12, 1), now: tomorrow, seasons: seasons),
      hasLength(1),
    );
  });
}
