// Home's shelves made from your own viewing: "Because you watched" and "New on Watcher".
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/store.dart';
import 'package:watcher/home/for_you.dart';

Title t(
  String slug, {
  List<String> genres = const ['Drama'],
  String type = 'movie',
  String? language,
  int rank = 0,
  int? added,
  String? released,
}) => Title(
  slug: slug,
  title: slug,
  year: 2000,
  type: type,
  genres: genres,
  runtime: 100,
  episodes: type == 'movie' ? null : 10,
  director: const [],
  cast: const [],
  poster: 'p',
  language: language,
  rank: rank,
  added: added,
  record: released == null ? null : {'released': released},
);

void main() {
  test('titles like the last one watched, of its kind, not started, popular first', () {
    final folder = Directory.systemTemp.createTempSync('watcher-foryou-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final store = Store(File('${folder.path}/w.json'));
    final heat = t('heat', genres: ['Crime', 'Thriller'], language: 'en');
    final rows = [
      heat,
      t('ronin', genres: ['Crime', 'Thriller'], language: 'en', rank: 5),
      t('collateral', genres: ['Crime', 'Thriller', 'Drama'], language: 'en', rank: 2),
      t('seen', genres: ['Crime', 'Thriller'], rank: 1),
      t('one genre', genres: ['Crime'], rank: 0),
      t('a series', genres: ['Crime', 'Thriller'], type: 'series', rank: 0),
    ];
    store.saveProgress('seen', 1200, 6000);
    store.saveProgress('heat', 1200, 6000);
    final by = {for (final m in rows) m.slug: m};
    expect(lastWatched(store, by)?.slug, 'heat');
    expect(alike(heat, rows, store).map((m) => m.slug), ['collateral', 'ronin']);
  });

  test('the best few are the same as from sorting every match', () {
    final folder = Directory.systemTemp.createTempSync('watcher-foryou-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final store = Store(File('${folder.path}/w.json'));
    final random = Random(7);
    const genres = ['Crime', 'Thriller', 'Drama', 'Comedy'];
    final seed = t('seed', genres: ['Crime', 'Thriller', 'Drama'], language: 'en');
    final ranks = List.generate(3000, (i) => i)..shuffle(random);
    final rows = [
      seed,
      for (var i = 0; i < 3000; i++)
        t(
          'm$i',
          genres: [
            for (final g in genres)
              if (random.nextBool()) g,
          ],
          language: random.nextBool() ? 'en' : 'fr',
          rank: ranks[i],
        ),
    ];
    // As it was worked out before: every match scored, all sorted, the best 21 by popularity.
    List<String> sorted(int most) {
      final scored = <(int, Title)>[
        for (final m in rows)
          if (m != seed && m.genres.where(seed.genres.contains).length >= 2)
            (m.genres.where(seed.genres.contains).length * 2 + (m.language == 'en' ? 3 : 0), m),
      ]..sort((a, b) => a.$1 != b.$1 ? b.$1 - a.$1 : a.$2.rank.compareTo(b.$2.rank));
      final top = scored.take(most * 3).map((e) => e.$2).toList()
        ..sort((a, b) => a.rank.compareTo(b.rank));
      return [for (final m in top.take(most)) m.slug];
    }

    for (final most in [1, 7, 20]) {
      expect(alike(seed, rows, store, most: most).map((m) => m.slug), sorted(most));
    }
  });

  test('New on Watcher is the newest day, once there is more than one', () {
    final rows = [t('old', added: 100), t('new', added: 101, rank: 3), t('newer', added: 101)];
    expect(newest(rows).map((m) => m.slug), ['newer', 'new']);
    expect(newest([t('a', added: 100), t('b', added: 100)]), isEmpty);
  });

  test('New on Watcher leaves out a title not released yet', () {
    final now = DateTime(2026, 12, 16);
    final rows = [
      t('old', added: 100),
      t('out', added: 101, released: '2026-12-10'),
      t('coming', added: 101, released: '2027-03-01'),
      t('today', added: 101, released: '2026-12-16'),
    ];
    expect(newest(rows, now: now).map((m) => m.slug).toSet(), {'out', 'today'});
  });
}
