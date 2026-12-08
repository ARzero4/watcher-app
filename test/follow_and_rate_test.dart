// Thumbs up and down, finished episodes, the episodes of followed series (out lately, to come,
// and new since the last look), and the year in review.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/coming.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/data/year_review.dart';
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

  test('a thumb is kept and synced, and the same one again takes it off', () {
    final s = store()..setRating('heat', 1);
    expect(s.rating('heat'), 1);
    expect(s.ratings, {'heat': 1});
    expect(s.unsent, isTrue);
    s.setRating('heat', -1);
    expect(s.rating('heat'), -1);
    s.setRating('heat', 0);
    expect(s.ratings, isEmpty);
    // Not a place to resume from, and not a title watched.
    expect(s.continueWatching, isEmpty);
    final again = Store(File('${folder.path}/watcher.json'))..merge({'progress': s.progress});
    expect(again.rating('heat'), 0);
  });

  test('a finished episode is told apart from one taken out of Continue watching', () {
    final s = store()
      ..saveProgress('show/1:1', 2390, 2400)
      ..saveProgress('show/1:2', 600, 2400)
      ..forgetResume('show');
    expect(s.finished('show/1:1'), isTrue);
    expect(s.finished('show/1:2'), isFalse);
  });

  test('a thumbs down never starts "Because you watched", and pushes alike titles back', () async {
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

  test('episodes out lately and to come, for followed series only', () {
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
    expect(upcomingFor(s, catalogue, now: now).map((e) => e.name), ['Today', 'Next week']);
    expect(upcomingFor(s, catalogue, now: now).last.out, DateTime(2026, 12, 15));
    // Read once and handed to each.
    final seasons = followedSeasons(s, catalogue);
    expect(episodeCounts(s, catalogue, seasons: seasons), {'followed': 5});
    expect(upcomingFor(s, catalogue, now: now, seasons: seasons), hasLength(2));
    expect(episodeCounts(s, catalogue), {'followed': 5});
  });

  test('a series with more episodes than at the last look has something new', () {
    final s = store()..toggleList('show');
    final before = catalogueWith(folder.path, {
      'show': [
        [1, 'One', 2026, 0, 0],
      ],
    });
    addTearDown(before.close);
    final following = Following(File('${folder.path}/coming.json'));
    addTearDown(following.dispose);
    following.check(s, before);
    expect(following.any, isFalse, reason: 'the first look only notes what\'s there');
    final after = catalogueWith(folder.path, {
      'show': [
        [1, 'One', 2026, 0, 0],
        [2, 'Two', 2026, 0, 0],
      ],
    });
    addTearDown(after.close);
    following.check(s, after);
    expect(following.fresh, {'show'});
    following.looked(s, after);
    expect(following.any, isFalse);
    // Kept on the device: a new start knows what was seen.
    final again = Following(File('${folder.path}/coming.json'));
    addTearDown(again.dispose);
    again.check(s, after);
    expect(again.any, isFalse);
  });

  test('the year in review counts time, titles, genres and the longest binge', () {
    final s = store()
      ..saveProgress('film', 5990, 6000)
      ..saveProgress('show/1:1', 2390, 2400)
      ..saveProgress('show/1:2', 2390, 2400)
      ..saveProgress('show/1:3', 1200, 2400);
    final titles = {
      'film': title('film', genres: ['Action']),
      'show': title('show', genres: ['Drama'], type: 'series'),
    };
    final r = yearInReview(s, DateTime.now().year, (slug) => titles[slug]);
    expect(r.films, 1);
    expect(r.series, 1);
    expect(r.episodes, 3);
    expect(r.hours, closeTo((5990 + 2390 * 2 + 1200) / 3600, 0.01));
    expect(r.genres, ['Action', 'Drama']);
    expect(r.binge?.slug, 'show');
    expect(r.binge?.episodes, 3);
    expect(yearInReview(s, DateTime.now().year - 1, (slug) => titles[slug]).empty, isTrue);
  });
}
