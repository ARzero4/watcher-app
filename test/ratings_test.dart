// Scores and the day a title arrived: the rating filter, Highest rated and Recently added.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watcher/data/catalogue.dart';
import 'package:watcher/data/filters.dart';
import 'package:watcher/data/store.dart';

Title t(String slug, {double? score, int? votes, int? added, int? year, int rank = 0}) => Title(
  slug: slug,
  title: slug,
  year: year,
  type: 'movie',
  genres: const [],
  runtime: 100,
  episodes: null,
  director: const [],
  cast: const [],
  poster: null,
  rank: rank,
  score: score,
  votes: votes,
  added: added,
);

void main() {
  test('a score counts only with enough votes, and an anime\'s own always counts', () {
    expect(t('a', score: 8.1, votes: 49).rated, isFalse);
    expect(t('b', score: 8.1, votes: 50).rated, isTrue);
    expect(t('c', score: 7.2, votes: -1).rated, isTrue);
    expect(t('d').rated, isFalse);
    expect(t('b', score: 8.1, votes: 50).scoreLabel, '8.1');
  });

  test('the rating filter is a floor', () {
    final folder = Directory.systemTemp.createTempSync('watcher-ratings-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final store = Store(File('${folder.path}/w.json'));
    final rating = groups.firstWhere((g) => g.key == 'rating');
    expect(rating.values(t('x', score: 7.4, votes: 900), store), ['7', '6']);
    expect(rating.values(t('y', score: 5.9, votes: 900), store), isEmpty);
    // A catalogue with no scores offers no rating filter.
    expect(rating.labels([t('z')]), isEmpty);
  });

  test('Highest rated and Recently added', () {
    Sort sort(String value) =>
        sortsFor('all', readFilters(const {})).firstWhere((s) => s.value == value);
    final list = [
      t('few votes', score: 9.5, votes: 3, rank: 0),
      t('good', score: 8.0, votes: 900, rank: 1),
      t('best', score: 8.6, votes: 400, rank: 2),
      t('none', rank: 3),
    ]..sort(sort('rated').compare);
    expect(list.map((m) => m.slug), ['best', 'good', 'few votes', 'none']);
    final arrived = [
      t('old', added: 20000, year: 2024),
      t('new film', added: 20400, year: 2026),
      t('new classic', added: 20400, year: 1972),
    ]..sort(sort('added').compare);
    expect(arrived.map((m) => m.slug), ['new film', 'new classic', 'old']);
  });
}
